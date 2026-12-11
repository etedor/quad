import Foundation

/// The one rule a live tile's recovery follows: while the client wants it playing, its playback
/// time must advance. Frozen for `limit` seconds, or reported stalled or failed by AVFoundation
/// sooner, the tile is replaced, then rebuilt, then left alone for a growing back-off before the
/// next round. AVFoundation's signals only report "frozen now"; they act through the same rule,
/// and wait out a back-off like everything else. Pure: the caller supplies the clock.
public struct TileWatchdog {
    /// What the tile does, and the log line's facts.
    public enum Action: Equatable {
        case replace, rebuild
        case backOff(TimeInterval)
        /// Playback moved again after a recovery.
        case recovered
    }

    public struct Decision: Equatable {
        public let action: Action
        /// "still", or the AVFoundation signal that reported the tile frozen.
        public let trigger: String
        /// How long the tile had been frozen.
        public let frozen: TimeInterval
        /// Back-off rounds behind it.
        public let round: Int
    }

    /// The longest back-off: a relay restart or deploy is back well within a minute.
    public static let maxBackOff: TimeInterval = 60

    /// The time the tile may stand still before it counts as frozen (`limit(holdBack:targetDuration:)`);
    /// nil until the stream's timing is known, when `floor` stands in.
    public var limit: TimeInterval?
    /// The limit before the stream's timing is known: three target durations of the relay's 3 s,
    /// the spec's default hold-back, so a tile whose first playlist read failed still recovers.
    public static let floor: TimeInterval = 9
    private var effectiveLimit: TimeInterval { limit ?? Self.floor }
    /// A factor for each back-off, so tiles frozen by the same outage don't retry in step.
    private let jitter: () -> Double

    private var lastTime: Double?
    /// When the playback time last moved, or the client last started wanting the tile playing.
    private var movedAt: Date?
    /// When the last replace or rebuild ran: the next one waits `limit` from then.
    private var actedAt: Date?
    /// 0 healthy, 1 replaced, 2 rebuilt.
    private var level = 0
    private var round = 0
    private var waitUntil: Date?
    private var reported: String?

    public init(jitter: @escaping () -> Double = { Double.random(in: 0.8...1.2) }) {
        self.jitter = jitter
    }

    /// N for a stream: the media the player holds behind the live edge, plus the longest a
    /// conforming live server may go without a new segment (RFC 8216bis-17 §6.2.2, §6.3.4: 1.5
    /// target durations).
    public static func limit(holdBack: TimeInterval, targetDuration: TimeInterval) -> TimeInterval {
        holdBack + 1.5 * targetDuration
    }

    /// The hold-back and target duration in a media playlist's text: PART-HOLD-BACK, else
    /// HOLD-BACK, else the spec's default of three target durations.
    public static func timing(playlist: String) -> (holdBack: TimeInterval, targetDuration: TimeInterval)? {
        func value(_ key: String) -> TimeInterval? {
            guard let r = playlist.range(of: key) else { return nil }
            let tail = playlist[r.upperBound...]
            return TimeInterval(tail.prefix { "0123456789.".contains($0) })
        }
        guard let target = value("#EXT-X-TARGETDURATION:") else { return nil }
        return (value("PART-HOLD-BACK=") ?? value(",HOLD-BACK=") ?? value(":HOLD-BACK=") ?? 3 * target, target)
    }

    /// An AVFoundation signal that the tile has stopped: the next `tick` acts on it at once,
    /// unless a back-off is running.
    public mutating func report(_ trigger: String) {
        reported = trigger
    }

    /// Checks the tile once; the caller calls it about once a second, and right after `report`.
    public mutating func tick(now: Date, playing wanted: Bool, time: Double?) -> Decision? {
        guard wanted else {
            // a tile the client doesn't want playing is never frozen; it starts fresh when wanted
            lastTime = nil
            movedAt = nil
            actedAt = nil
            level = 0
            round = 0
            waitUntil = nil
            reported = nil
            return nil
        }
        let since = movedAt ?? now
        if movedAt == nil { movedAt = now }
        if let t = time, t.isFinite, let last = lastTime, t != last {
            // moving again
            let recovered = level > 0 || round > 0
            let decision = recovered ? Decision(action: .recovered, trigger: "progress", frozen: now.timeIntervalSince(since), round: round) : nil
            lastTime = t
            movedAt = now
            actedAt = nil
            level = 0
            round = 0
            waitUntil = nil
            reported = nil
            return decision
        }
        if lastTime == nil, let t = time, t.isFinite { lastTime = t }
        let frozen = now.timeIntervalSince(since)
        if let until = waitUntil {
            // a back-off holds every trigger until it ends; then a new round starts at once
            reported = nil
            guard now >= until else { return nil }
            waitUntil = nil
            return act(trigger: "back-off over", frozen: frozen, now: now)
        }
        let still = now.timeIntervalSince(max(since, actedAt ?? since)) >= effectiveLimit
        guard still || reported != nil else { return nil }
        let trigger = reported ?? "still"
        reported = nil
        return act(trigger: trigger, frozen: frozen, now: now)
    }

    private mutating func act(trigger: String, frozen: TimeInterval, now: Date) -> Decision {
        actedAt = now
        switch level {
        case 0:
            level = 1
            return Decision(action: .replace, trigger: trigger, frozen: frozen, round: round)
        case 1:
            level = 2
            return Decision(action: .rebuild, trigger: trigger, frozen: frozen, round: round)
        default:
            // twice the limit, doubling each round
            let wait = min(Self.maxBackOff, 2 * effectiveLimit * pow(2, Double(round))) * jitter()
            round += 1
            level = 0
            waitUntil = now.addingTimeInterval(wait)
            return Decision(action: .backOff(wait), trigger: trigger, frozen: frozen, round: round)
        }
    }
}
