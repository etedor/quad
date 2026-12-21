import AVFoundation
import Foundation
import Observation
import os

/// One of Quad's four slots: a player kept playing by TileWatchdog's one rule, which replaces its
/// item and then rebuilds it when its playback stops moving.
@Observable
public final class TileModel {
    @ObservationIgnored public let slot: Int
    /// Replaced when the watchdog rebuilds the tile; views read it in their own bodies, so they
    /// follow.
    public private(set) var player = AVPlayer()
    /// The server's base URL; `setBase` changes it.
    @ObservationIgnored public private(set) var base: URL
    /// Whether the tile's player may keep the display awake while it plays; kept across rebuilds.
    @ObservationIgnored public var preventsDisplaySleep = true {
        didSet { player.preventsDisplaySleepDuringVideoPlayback = preventsDisplaySleep }
    }

    @ObservationIgnored private var watchdog = TileWatchdog()
    // the stream's timing for the watchdog's limit, read once per server
    @ObservationIgnored private var timing: URLSessionDataTask?
    @ObservationIgnored private var timingTried = Date.distantPast

    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    // `log show --predicate 'subsystem == "net.et42.quad"'` reads a tile's history; notice level
    // keeps it on disk, where info would live only in memory
    @ObservationIgnored private static let log = Logger(subsystem: "net.et42.quad", category: "tile")
    @ObservationIgnored private var waiting: NSKeyValueObservation?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var tracks: NSKeyValueObservation?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private let diag: TileDiagnostics
    @ObservationIgnored private var audible = false
    // the relay keeps every playlist live, so a fresh item resumes at its live edge; a tile
    // starts stopped, and the wall's first layout shows the placed ones
    @ObservationIgnored private var shown = false
    // frames for the glow
    @ObservationIgnored private var glowOut: AVPlayerItemVideoOutput?
    /// The newest frame that `newFrame()` returned, kept for ticks when this tile has none.
    @ObservationIgnored public var lastFrame: CVPixelBuffer?
    /// How many frames the video output has handed over: a frame read again without it moving is
    /// no new evidence of what the picture shows.
    @ObservationIgnored public private(set) var framesTaken = 0

    /// Whether the client wants the tile playing: shown, and not paused on purpose. The app never
    /// pauses a shown tile, so a pause it didn't ask for counts as stopped.
    private var wantsPlaying: Bool { shown }

    var url: URL { ServerURL.stream(base, tile: slot) }

    public init(slot: Int, base: URL) {
        self.slot = slot
        self.base = base
        diag = TileDiagnostics(slot: slot)
        configure(player)
    }

    /// Sets a new player up as the tile's: muted unless heard, the display kept awake as asked,
    /// its state logged and diagnosed.
    private func configure(_ p: AVPlayer) {
        p.isMuted = !audible
        // off by default on macOS; AVFoundation holds the display awake only while it plays, so
        // a stopped or paused tile releases it
        p.preventsDisplaySleepDuringVideoPlayback = preventsDisplaySleep
        waiting = p.observe(\.timeControlStatus) { [slot] player, _ in
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            Self.log.notice("slot \(slot) player \(state, privacy: .public) reason \(reason, privacy: .public)")
        }
        diag.watch(p)
    }

    /// The newest frame due on screen by `hostTime`, if one arrived since the last call.
    public func newFrame(at hostTime: CFTimeInterval = CACurrentMediaTime()) -> CVPixelBuffer? {
        guard let out = glowOut else { return nil }
        let t = out.itemTime(forHostTime: hostTime)
        guard out.hasNewPixelBuffer(forItemTime: t), let frame = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return nil }
        diag.frameArrived()
        framesTaken += 1
        return frame
    }

    /// Plays this tile's sound or not. A tile that isn't heard has its audio track switched off,
    /// so it isn't decoded at all; muting alone still decodes and resamples it.
    public func setAudible(_ on: Bool) {
        audible = on
        player.isMuted = !on
        enableAudio()
    }

    private func enableAudio() {
        for t in player.currentItem?.tracks ?? [] where t.assetTrack?.mediaType == .audio {
            if t.isEnabled != audible { t.isEnabled = audible }
        }
    }

    /// Plays the tile or stops it entirely: a tile off screen neither downloads nor decodes. It
    /// comes back with a fresh item, which the relay starts at its live edge.
    public func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if on {
            restart("shown")
        } else {
            Self.log.notice("slot \(self.slot) stopped: off screen")
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            player.replaceCurrentItem(with: nil)
            diag.watch(nil)
        }
    }

    /// Plays from another server; a tile on screen starts again from it at once.
    public func setBase(_ url: URL) {
        guard url != base else { return }
        base = url
        watchdog.limit = nil
        timing?.cancel()
        timing = nil
        if shown { restart("server changed") }
    }

    public func restart(_ why: String) {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let old = player.currentItem, let a = old.accessLog()?.events.last {
            Self.log.notice(
                "slot \(self.slot) replacing item: \(why, privacy: .public); last access: \(a.numberOfStalls) stalls, \(a.numberOfBytesTransferred) bytes, \(a.numberOfMediaRequests) requests, \(a.segmentsDownloadedDuration, format: .fixed(precision: 1)) s downloaded"
            )
        } else {
            Self.log.notice("slot \(self.slot) new item: \(why, privacy: .public)")
        }
        let item = AVPlayerItem(url: url)
        // the decoder's own buffers, which Metal reads in place: asking for small frames scales
        // each one in copyPixelBuffer, on the main thread, about 3 ms a frame on an A10X; the
        // GPU reading full frames costs more, but frames in flight absorb that
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(out)
        glowOut = out
        lastFrame = nil
        // spatial audio processing costs a few percent of a core on the audio thread
        item.allowedAudioSpatializationFormats = []
        // AVFoundation's initial-likely-to-keep-up metric waits for the buffer to fill during
        // startup and keeps every request's URLSessionTaskMetrics until then: about 30 MB a
        // minute per tile. An LL-HLS item starts PART-HOLD-BACK (1.62 s at the relay) behind the
        // live edge, so only a target below that fills; the default never does, and 2 s fills
        // on about four starts in five
        item.preferredForwardBufferDuration = 1.5
        // AVFoundation's signals that the tile stopped go to the watchdog, which acts on them
        observers = [
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
            ) { [weak self] _ in self?.report("stalled") },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                self?.report("failed to play to end: \(error.map { "\($0.domain) \($0.code)" } ?? "no error")")
            },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main
            ) { [slot] _ in
                guard let e = item.errorLog()?.events.last else { return }
                Self.log.notice("slot \(slot) error log: \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "", privacy: .public)")
            },
        ]
        status = item.observe(\.status) { [weak self, slot] item, _ in
            let state = ["unknown", "ready", "failed"][item.status.rawValue]
            Self.log.notice("slot \(slot) item \(state, privacy: .public) \(item.error.map { "\($0)" } ?? "", privacy: .public)")
            guard item.status == .failed else { return }
            // KVO may call from another thread; a newer item in the meantime makes it stale
            DispatchQueue.main.async { [weak item] in
                guard let self, let item, self.player.currentItem === item else { return }
                self.report("item failed: \(item.error.map { "\($0.localizedDescription)" } ?? "no error")")
            }
        }
        // HLS lists its tracks only once the stream loads, and again after a discontinuity
        tracks = item.observe(\.tracks) { [weak self] _, _ in self?.enableAudio() }
        // until the startup metric fires, AVFoundation keeps every request's metrics; see
        // preferredForwardBufferDuration above
        startup?.cancel()
        let made = Date()
        startup = Task { [slot] in
            do {
                for try await _ in item.metrics(forType: AVMetricPlayerItemInitialLikelyToKeepUpEvent.self) {
                    Self.log.notice("slot \(slot) startup metric after \(Date().timeIntervalSince(made), format: .fixed(precision: 1)) s")
                    break
                }
            } catch {}
        }
        player.replaceCurrentItem(with: item)
        diag.watch(item)
        player.play()
        readTiming()
    }

    /// Reads the stream's hold-back and target duration from its playlist once per server, for the
    /// watchdog's limit; until it succeeds the watchdog uses its floor, and the check tries again
    /// once per floor.
    private func readTiming() {
        guard watchdog.limit == nil, timing == nil else { return }
        timingTried = Date()
        let task = URLSession.shared.dataTask(with: url) { [weak self, slot] data, _, _ in
            let t = data.flatMap { TileWatchdog.timing(playlist: String(decoding: $0, as: UTF8.self)) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.timing = nil
                guard let t else { return }
                let limit = TileWatchdog.limit(holdBack: t.holdBack, targetDuration: t.targetDuration)
                Self.log.notice("slot \(slot) watchdog limit \(limit, format: .fixed(precision: 2)) s: hold-back \(t.holdBack, format: .fixed(precision: 2)) s, target duration \(t.targetDuration, format: .fixed(precision: 0)) s")
                self.watchdog.limit = limit
            }
        }
        timing = task
        task.resume()
    }

    /// An AVFoundation signal that the tile stopped: the watchdog decides at once.
    private func report(_ trigger: String) {
        watchdog.report(trigger)
        checkProgress()
    }

    /// Replaces the player itself, as QuadStream does when a new item alone doesn't recover.
    private func rebuild() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        player.replaceCurrentItem(with: nil)
        let p = AVPlayer()
        configure(p)
        player = p
        restart("rebuilt player")
    }

    /// Checks the tile against the watchdog's rule and carries out what it decides; the wall
    /// calls it once a second. Also drives the tile's diagnostics.
    public func checkProgress() {
        if shown { diag.tick() }
        if wantsPlaying, Date().timeIntervalSince(timingTried) >= TileWatchdog.floor { readTiming() }
        let t = player.currentItem?.currentTime().seconds
        guard let d = watchdog.tick(now: Date(), playing: wantsPlaying, time: t) else { return }
        let facts = "trigger \(d.trigger); frozen \(String(format: "%.1f", d.frozen)) s; round \(d.round)"
        switch d.action {
        case .replace:
            Self.log.notice("slot \(self.slot) recovery: replace; \(facts, privacy: .public)")
            restart("recovery")
        case .rebuild:
            Self.log.notice("slot \(self.slot) recovery: rebuild; \(facts, privacy: .public)")
            rebuild()
        case let .backOff(wait):
            Self.log.notice("slot \(self.slot) recovery: back-off \(wait, format: .fixed(precision: 1)) s; \(facts, privacy: .public)")
        case .recovered:
            Self.log.notice("slot \(self.slot) recovered after \(d.frozen, format: .fixed(precision: 1)) s frozen; round \(d.round)")
        }
    }
}
