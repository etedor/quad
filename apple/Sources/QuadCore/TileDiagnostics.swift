import AVFoundation
import Foundation
import os

/// A tile's playback history for diagnosing freezes, on change only: the player's and item's
/// states, the access and error logs' newest entries, when video frames last arrived, and a
/// summary every 30 s while the player waits. It changes nothing.
///
/// `log show --predicate 'subsystem == "net.et42.quad" AND category == "diag"' --info` reads it;
/// notice level keeps it on disk.
final class TileDiagnostics {
    private static let log = Logger(subsystem: "net.et42.quad", category: "diag")
    /// Frames this long apart count as stopped.
    static let framesGap: TimeInterval = 3
    static let summaryEvery: TimeInterval = 30

    private let slot: Int
    private var playerWatch: [NSKeyValueObservation] = []
    private var itemWatch: [NSKeyValueObservation] = []
    private var notes: [NSObjectProtocol] = []
    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    // the last lines logged, so a repeat of the same state logs nothing
    private var lastPlayer = "", lastItem = ""
    private var lastFrame: Date?
    private var framesStopped = false
    private var lastSummary = Date.distantPast

    init(slot: Int) {
        self.slot = slot
    }

    func watch(_ player: AVPlayer) {
        self.player = player
        playerWatch = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in self?.playerChanged(p) },
            player.observe(\.reasonForWaitingToPlay, options: [.new]) { [weak self] p, _ in self?.playerChanged(p) },
        ]
    }

    /// Watches a new item, or none when the tile stops.
    func watch(_ item: AVPlayerItem?) {
        notes.forEach(NotificationCenter.default.removeObserver)
        notes = []
        itemWatch = []
        self.item = item
        lastItem = ""
        lastFrame = nil
        framesStopped = false
        guard let item else {
            Self.log.notice("slot \(self.slot) item none")
            return
        }
        let changed: (AVPlayerItem, Any) -> Void = { [weak self] i, _ in self?.itemChanged(i) }
        itemWatch = [
            item.observe(\.status, options: [.initial, .new], changeHandler: changed),
            item.observe(\.isPlaybackLikelyToKeepUp, options: [.new], changeHandler: changed),
            item.observe(\.isPlaybackBufferEmpty, options: [.new], changeHandler: changed),
        ]
        notes = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.newAccessLogEntryNotification, object: item, queue: nil) { [weak self] _ in
                self?.accessEntry(item)
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item, queue: nil) { [weak self] _ in
                self?.errorEntry(item)
            },
        ]
    }

    /// A new video frame came out of the item's video output.
    func frameArrived(at now: Date = Date()) {
        if framesStopped, let last = lastFrame {
            Self.log.notice("slot \(self.slot) frames again after \(now.timeIntervalSince(last), format: .fixed(precision: 1)) s")
        }
        framesStopped = false
        lastFrame = now
    }

    /// Once a second: notes frames stopping, and while the player waits, a summary every 30 s.
    func tick(at now: Date = Date()) {
        guard let player, item != nil else { return }
        if let last = lastFrame, !framesStopped, now.timeIntervalSince(last) >= Self.framesGap {
            framesStopped = true
            Self.log.notice("slot \(self.slot) frames stopped: none for \(now.timeIntervalSince(last), format: .fixed(precision: 1)) s; \(self.state(), privacy: .public)")
        }
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate, now.timeIntervalSince(lastSummary) >= Self.summaryEvery {
            lastSummary = now
            Self.log.notice("slot \(self.slot) waiting summary: \(self.state(), privacy: .public); last frame \(self.lastFrame.map { String(format: "%.1f s ago", now.timeIntervalSince($0)) } ?? "never", privacy: .public); \(self.lastAccess(), privacy: .public)")
        }
    }

    private func playerChanged(_ p: AVPlayer) {
        let line = "player \(["paused", "waiting", "playing"][p.timeControlStatus.rawValue]) reason \(p.reasonForWaitingToPlay?.rawValue ?? "-")"
        guard line != lastPlayer else { return }
        lastPlayer = line
        Self.log.notice("slot \(self.slot) \(line, privacy: .public); \(self.itemState(), privacy: .public)")
    }

    // logged when status, keep-up or buffer-empty change: buffer-full flips with each LL-HLS
    // part, and the buffer's figures change all the time
    private func itemChanged(_ i: AVPlayerItem) {
        let key = "\(i.status.rawValue) \(i.isPlaybackLikelyToKeepUp) \(i.isPlaybackBufferEmpty)"
        guard key != lastItem else { return }
        lastItem = key
        Self.log.notice("slot \(self.slot) \(self.itemState(), privacy: .public)")
    }

    private func accessEntry(_ item: AVPlayerItem) {
        Self.log.notice("slot \(self.slot) access log: \(self.lastAccess(), privacy: .public)")
    }

    private func errorEntry(_ item: AVPlayerItem) {
        guard let e = item.errorLog()?.events.last else { return }
        Self.log.notice("slot \(self.slot) error log: status \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "-", privacy: .public); uri \(e.uri ?? "-", privacy: .public)")
    }

    /// The item's state: status, buffer flags, the buffer ahead of the play head, and the play
    /// head's distance behind the live edge.
    private func itemState() -> String {
        guard let i = item else { return "item none" }
        let now = i.currentTime().seconds
        let loaded = i.loadedTimeRanges.map(\.timeRangeValue).map { ($0.start + $0.duration).seconds }.max()
        let live = i.seekableTimeRanges.map(\.timeRangeValue).map { ($0.start + $0.duration).seconds }.max()
        func s(_ v: Double?) -> String { v.map { String(format: "%.2f s", $0) } ?? "-" }
        return "item \(["unknown", "ready", "failed"][i.status.rawValue]), keep up \(i.isPlaybackLikelyToKeepUp), "
            + "empty \(i.isPlaybackBufferEmpty), full \(i.isPlaybackBufferFull), "
            + "ahead \(s(loaded.map { $0 - now })), behind live \(s(live.map { $0 - now }))"
    }

    private func state() -> String {
        guard let p = player else { return "no player" }
        return "player \(["paused", "waiting", "playing"][p.timeControlStatus.rawValue]) reason \(p.reasonForWaitingToPlay?.rawValue ?? "-"); \(itemState())"
    }

    /// The access log's newest entry: what it fetched, at what bitrates, and its stalls.
    private func lastAccess() -> String {
        guard let e = item?.accessLog()?.events.last else { return "access log empty" }
        return String(format: "uri %@, indicated %.0f kb/s, observed %.0f kb/s, stalls %d, transfer %.1f s, requests %d, server %@",
                      e.uri ?? "-", e.indicatedBitrate / 1000, e.observedBitrate / 1000, e.numberOfStalls,
                      e.transferDuration, e.numberOfMediaRequests, e.serverAddress ?? "-")
    }
}
