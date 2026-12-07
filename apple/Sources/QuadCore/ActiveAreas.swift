import CoreGraphics
import CoreVideo
import Foundation
import Observation

/// Each shown tile's active picture inside its stream's bars (GlowProbe), and its move to a new
/// area, which the glow follows over `transition` seconds as the cropped view animates.
@Observable
public final class ActiveAreas {
    /// The settled areas, in texture coordinates; a slot without one shows its whole frame.
    public private(set) var rects: [Int: CGRect] = [:]
    public static let transition = 0.3
    public static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Gives each slot its standard shape (GlowProbe.standard) rather than the area found, for
    /// cropping.
    @ObservationIgnored public var snaps = false
    @ObservationIgnored private var probes: [Int: GlowProbe] = [:]
    @ObservationIgnored private var moves: [Int: (from: CGRect, start: Date)] = [:]
    @ObservationIgnored private let measuring = DispatchQueue(label: "net.et42.quad.active-areas", qos: .utility)
    /// A read off the main thread is running.
    @ObservationIgnored public private(set) var reading = false

    public init() {}

    /// Reads a slot's frame; the probe itself reads at most about once a second.
    public func read(_ slot: Int, frame: CVPixelBuffer, now: Date = Date()) {
        let probe = probes[slot] ?? GlowProbe()
        probes[slot] = probe
        // a caller's one-second timer drifts against the probe's own interval
        probe.update(frame, now: now, every: 0.9)
        settle(slot, probe, at: now)
    }

    /// Reads the slots' frames off the main thread, and takes the areas found on it: reading
    /// four frames took 12–33 ms on Office's A10X, costing the glow a display tick or two each
    /// second. A read still running skips the next.
    /// Each `frame` runs on that queue too, so a frame can be taken there.
    public func readInBackground(_ frames: [(slot: Int, frame: () -> CVPixelBuffer?)]) {
        guard !reading, !frames.isEmpty else { return }
        reading = true
        measuring.async { [weak self] in
            let found = frames.compactMap { f in f.frame().flatMap(GlowProbe.measure).map { (f.slot, $0) } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                let now = Date()
                for (slot, m) in found {
                    let probe = self.probes[slot] ?? GlowProbe()
                    self.probes[slot] = probe
                    probe.update(found: m.found, aspect: m.aspect)
                    self.settle(slot, probe, at: now)
                }
            }
        }
    }

    private func settle(_ slot: Int, _ probe: GlowProbe, at now: Date) {
        let new = snaps ? probe.standard : probe.active
        guard new != rects[slot] ?? Self.whole else { return }
        moves[slot] = (current(slot, at: now), now)
        rects[slot] = new
    }

    /// The slot's area at `now`, eased from the last area to the settled one.
    public func current(_ slot: Int, at now: Date = Date()) -> CGRect {
        let to = rects[slot] ?? Self.whole
        guard let m = moves[slot] else { return to }
        let t = min(1, max(0, now.timeIntervalSince(m.start) / Self.transition))
        let e = t * t * (3 - 2 * t)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
        return CGRect(x: mix(m.from.minX, to.minX), y: mix(m.from.minY, to.minY),
                      width: mix(m.from.width, to.width), height: mix(m.from.height, to.height))
    }
}
