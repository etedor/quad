import AVFoundation
import Foundation
import os

/// One of Quad's four slots: a player that rebuilds itself on a stall, as QuadStream does.
public final class TileModel {
    public let slot: Int
    public let player = AVPlayer()
    /// The server's base URL; `setBase` changes it.
    public private(set) var base: URL

    private var observers: [NSObjectProtocol] = []
    // `log show --predicate 'subsystem == "net.et42.quad"'` reads a tile's history; notice level
    // keeps it on disk, where info would live only in memory
    private static let log = Logger(subsystem: "net.et42.quad", category: "tile")
    private var waiting: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var tracks: NSKeyValueObservation?
    private var startup: Task<Void, Never>?
    // the playback time last seen advancing, and when; for the still-video check
    private var progress: (time: Double, at: Date) = (0, Date())
    private var reportedStill = false
    private var lastStillLog = Date.distantPast
    private let diag: TileDiagnostics
    private var audible = false
    // the relay keeps every playlist live, so a fresh item resumes at its live edge; a tile
    // starts stopped, and the wall's first layout shows the placed ones
    private var shown = false
    // frames for the glow
    private var glowOut: AVPlayerItemVideoOutput?
    /// The newest frame the glow took, kept for ticks when this tile has none.
    public var lastFrame: CVPixelBuffer?
    /// The size of the frames the glow and the bar probe read, in pixels.
    static let glowFrame = (width: 320, height: 180)

    var url: URL { ServerURL.stream(base, tile: slot) }

    public init(slot: Int, base: URL) {
        self.slot = slot
        self.base = base
        diag = TileDiagnostics(slot: slot)
        player.isMuted = true
        // off by default on macOS; AVFoundation holds the display awake only while it plays, so
        // a stopped or paused tile releases it
        player.preventsDisplaySleepDuringVideoPlayback = true
        waiting = player.observe(\.timeControlStatus) { [slot] player, _ in
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            Self.log.notice("slot \(slot) player \(state, privacy: .public) reason \(reason, privacy: .public)")
        }
        diag.watch(player)
    }

    /// The tile's glow frames, for taking off the main thread.
    var glowOutput: AVPlayerItemVideoOutput? { glowOut }

    /// The newest frame due on screen by `hostTime` from a glow output, if one arrived since the
    /// last take; any thread may call it. The output scales each frame here, about 3 ms on an
    /// A10X: on the main thread four of them cost the display link ticks.
    static func take(from out: AVPlayerItemVideoOutput, at hostTime: CFTimeInterval) -> CVPixelBuffer? {
        let t = out.itemTime(forHostTime: hostTime)
        guard out.hasNewPixelBuffer(forItemTime: t) else { return nil }
        return out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
    }

    /// Keeps a frame the glow took.
    func took(_ frame: CVPixelBuffer) {
        lastFrame = frame
        diag.frameArrived()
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
        // small frames, scaled by VideoToolbox: the glow's canvas is 10 pt a pixel and blurred,
        // and the bar probe reads 320 cells across, so 320 × 180 looks the same; reading full
        // 1080p frames took most of 10 ms of an A10X's GPU a glow frame
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: TileModel.glowFrame.width, kCVPixelBufferHeightKey as String: TileModel.glowFrame.height,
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
        observers = [
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
            ) { [weak self] _ in self?.restart("stalled") },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                self?.restart("failed to play to end: \(error.map { "\($0.domain) \($0.code)" } ?? "no error")")
            },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main
            ) { [slot] _ in
                guard let e = item.errorLog()?.events.last else { return }
                Self.log.notice("slot \(slot) error log: \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "", privacy: .public)")
            },
        ]
        // a failed item (relay restarting, HTTP error) is retried after a pause
        status = item.observe(\.status) { [weak self, slot] item, _ in
            let state = ["unknown", "ready", "failed"][item.status.rawValue]
            Self.log.notice("slot \(slot) item \(state, privacy: .public) \(item.error.map { "\($0)" } ?? "", privacy: .public)")
            guard item.status == .failed else { return }
            // a hide or a newer item in the meantime makes this retry stale
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak item] in
                guard let self, self.shown, let item, self.player.currentItem === item else { return }
                self.restart("failed, retrying")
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
        progress = (0, Date())
        reportedStill = false
    }

    /// Logs when a playing tile's time has stood still for `limit` seconds, again each minute it
    /// stays still, so a freeze older than the log's retention still shows, and when it moves;
    /// it changes nothing. Also drives the tile's diagnostics.
    public func checkProgress(limit: TimeInterval = 10) {
        guard shown, let item = player.currentItem else { return }
        diag.tick()
        let t = item.currentTime().seconds
        if t.isFinite, t != progress.time {
            if reportedStill { Self.log.notice("slot \(self.slot) video moving again at \(t, format: .fixed(precision: 1)) s") }
            progress = (t, Date())
            reportedStill = false
        } else if Date().timeIntervalSince(progress.at) >= limit, Date().timeIntervalSince(lastStillLog) >= 60 || !reportedStill {
            reportedStill = true
            lastStillLog = Date()
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            Self.log.error(
                "slot \(self.slot) video still for \(Date().timeIntervalSince(self.progress.at), format: .fixed(precision: 0)) s: player \(state, privacy: .public), reason \(self.player.reasonForWaitingToPlay?.rawValue ?? "-", privacy: .public), item \(["unknown", "ready", "failed"][item.status.rawValue], privacy: .public), buffer empty \(item.isPlaybackBufferEmpty), likely to keep up \(item.isPlaybackLikelyToKeepUp)"
            )
        }
    }
}
