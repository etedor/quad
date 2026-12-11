import Foundation
import Testing
@testable import QuadCore

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

/// A watchdog with the relay's timing and no jitter.
private func relayWatchdog() -> TileWatchdog {
    var w = TileWatchdog(jitter: { 1 })
    w.limit = TileWatchdog.limit(holdBack: 1.62, targetDuration: 3)
    return w
}

/// Ticks once a second from `from` to `to` with the playback time standing at `time`, collecting
/// what the watchdog decides.
private func still(_ w: inout TileWatchdog, from: Int, to: Int, time: Double = 5, playing: Bool = true) -> [(Int, TileWatchdog.Action)] {
    (from...to).compactMap { s in w.tick(now: at(Double(s)), playing: playing, time: time).map { (s, $0.action) } }
}

@Test func theLimitComesFromTheStream() throws {
    let relay = """
    #EXTM3U
    #EXT-X-VERSION:9
    #EXT-X-TARGETDURATION:3
    #EXT-X-SERVER-CONTROL:CAN-BLOCK-RELOAD=YES,PART-HOLD-BACK=1.62
    #EXT-X-PART-INF:PART-TARGET=0.54
    """
    let t = try #require(TileWatchdog.timing(playlist: relay))
    #expect(t.holdBack == 1.62 && t.targetDuration == 3)
    #expect(abs(TileWatchdog.limit(holdBack: t.holdBack, targetDuration: t.targetDuration) - 6.12) < 1e-9)
    // HOLD-BACK alone, then neither: the spec's default of three target durations
    #expect(TileWatchdog.timing(playlist: "#EXT-X-TARGETDURATION:6\n#EXT-X-SERVER-CONTROL:HOLD-BACK=12.5")?.holdBack == 12.5)
    #expect(TileWatchdog.timing(playlist: "#EXT-X-TARGETDURATION:4\n")?.holdBack == 12)
    #expect(TileWatchdog.timing(playlist: "#EXTM3U\n") == nil)
}

@Test func aStillTileIsReplacedThenRebuiltThenBacksOff() {
    var w = relayWatchdog()
    // the limit is 6.12 s: replace at 7 s, rebuild 6.12 s after that, then back off 2 × 6.12 s
    let acts = still(&w, from: 0, to: 40)
    #expect(acts.map(\.1) == [.replace, .rebuild, .backOff(12.24), .replace], "\(acts)")
    #expect(acts.map(\.0) == [7, 14, 21, 34], "\(acts)")
}

@Test func backOffsDoubleUpToTheCap() {
    var w = relayWatchdog()
    let waits = still(&w, from: 0, to: 600).compactMap { if case let .backOff(s) = $0.1 { s } else { nil } }
    #expect(waits.prefix(4).map { ($0 * 100).rounded() / 100 } == [12.24, 24.48, 48.96, 60], "\(waits)")
    #expect(waits.dropFirst(3).allSatisfy { $0 == TileWatchdog.maxBackOff })
}

@Test func progressAtAnyLevelEndsTheRecovery() {
    var w = relayWatchdog()
    _ = still(&w, from: 0, to: 15)
    // rebuilt at 14 s; it plays again at 16 s
    let d = w.tick(now: at(16), playing: true, time: 6)
    #expect(d?.action == .recovered && d?.frozen == 16, "\(String(describing: d))")
    // healthy again: the next freeze starts at replace, a full limit later
    let acts = still(&w, from: 17, to: 30, time: 6)
    #expect(acts.first.map { $0.0 } == 23 && acts.first?.1 == .replace, "\(acts)")
}

@Test func aTileNotWantedPlayingNeverActs() {
    var w = relayWatchdog()
    #expect(still(&w, from: 0, to: 120, playing: false).isEmpty)
    w.report("stalled")
    #expect(w.tick(now: at(121), playing: false, time: 5) == nil)
    // wanted again, it starts fresh: a full limit before it counts as frozen
    let acts = still(&w, from: 200, to: 210)
    #expect(acts.first.map { $0.0 } == 207, "\(acts)")
}

@Test func aDeliberatelyPausedTileNeverActs() {
    // a tile the client or the owner paused isn't wanted playing; time stands still and nothing acts
    var w = relayWatchdog()
    _ = still(&w, from: 0, to: 3, time: 1)
    _ = w.tick(now: at(4), playing: true, time: 2)
    #expect(still(&w, from: 5, to: 300, time: 2, playing: false).isEmpty)
}

@Test func anUnintendedPauseCounts() {
    // paused at launch: wanted playing, time never moves from zero
    var w = relayWatchdog()
    #expect(still(&w, from: 0, to: 8, time: 0).first?.1 == .replace)
}

@Test func aSignalActsAtOnceButWaitsOutABackOff() {
    var w = relayWatchdog()
    _ = w.tick(now: at(0), playing: true, time: 5)
    w.report("stalled")
    let d = w.tick(now: at(1), playing: true, time: 5)
    #expect(d?.action == .replace && d?.trigger == "stalled", "\(String(describing: d))")
    // the next signal goes straight on to a rebuild, the one after to a back-off
    w.report("failed to play to end")
    #expect(w.tick(now: at(2), playing: true, time: 5)?.action == .rebuild)
    w.report("item failed")
    #expect(w.tick(now: at(3), playing: true, time: 5)?.action == .backOff(12.24))
    // during the back-off a signal changes nothing
    w.report("item failed")
    #expect(w.tick(now: at(4), playing: true, time: 5) == nil)
    let after = still(&w, from: 5, to: 16)
    #expect(after.map(\.0) == [16] && after.first?.1 == .replace, "\(after)")
}

@Test func withoutTheStreamsTimingASilentFreezeIsReplacedAtTheFloor() {
    // the playlist read failed, then the loader wedged with no signal at all
    var w = TileWatchdog(jitter: { 1 })
    let acts = still(&w, from: 0, to: 30)
    #expect(acts.map(\.0) == [9, 18, 27] && acts.map(\.1) == [.replace, .rebuild, .backOff(18)], "\(acts)")
}
