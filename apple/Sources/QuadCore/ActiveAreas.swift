import CoreGraphics
import CoreVideo
import Foundation
import Observation
import os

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
    /// How long an area holds without a new frame to confirm it: a tile whose video output stops
    /// handing over frames would otherwise keep a crop read from its last frame for good.
    public static let staleAfter: TimeInterval = 5
    // each slot's frame count last measured, and when it last moved
    @ObservationIgnored private var measured: [Int: Int] = [:]
    @ObservationIgnored private var freshAt: [Int: Date] = [:]
    @ObservationIgnored private static let log = Logger(subsystem: "net.et42.quad", category: "tile")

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
    /// second. A read still running skips the next. `count` is the tile's frames handed over so
    /// far: a frame already measured is read no more, and an area no new frame has confirmed for
    /// `staleAfter` gives way to the whole frame.
    public func readInBackground(_ frames: [(slot: Int, frame: CVPixelBuffer, count: Int)], now: Date = Date()) {
        guard !reading else { return }
        let fresh = frames.filter { measured[$0.slot] != $0.count }
        for f in fresh {
            measured[f.slot] = f.count
            freshAt[f.slot] = now
        }
        release(at: now)
        guard !fresh.isEmpty else { return }
        reading = true
        measuring.async { [weak self] in
            let found = fresh.compactMap { f in GlowProbe.measure(f.frame).map { (f.slot, $0, Self.describe(f.frame)) } }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                for (slot, m, frame) in found {
                    let probe = self.probes[slot] ?? GlowProbe()
                    self.probes[slot] = probe
                    probe.update(found: m.found, aspect: m.aspect)
                    let before = self.rects[slot] ?? Self.whole
                    self.settle(slot, probe, at: now)
                    if let after = self.rects[slot], after != before, after != Self.whole {
                        Self.log.notice("slot \(slot) bars cropped to \(Self.describe(after), privacy: .public), found \(Self.describe(m.found), privacy: .public); \(frame, privacy: .public)")
                    }
                }
            }
        }
    }

    /// A frame's facts for the crop log: its size and format, its luma plane's geometry, and the
    /// probe grid's top and bottom four rows, mean and spread.
    static func describe(_ f: CVPixelBuffer) -> String {
        let format = CVPixelBufferGetPixelFormatType(f)
        let fourCC = String(bytes: [24, 16, 8, 0].map { UInt8((format >> $0) & 0xff) }, encoding: .ascii) ?? "?"
        var text = "buffer \(CVPixelBufferGetWidth(f))×\(CVPixelBufferGetHeight(f)) \(fourCC), plane 0 \(CVPixelBufferGetWidthOfPlane(f, 0))×\(CVPixelBufferGetHeightOfPlane(f, 0)) at \(CVPixelBufferGetBytesPerRowOfPlane(f, 0)) bytes a row"
        if let g = LumaGrid(f) {
            func row(_ y: Int) -> String {
                let cells = (0..<g.width).map { g[x: $0, y: y] }
                let mean = cells.reduce(0, +) / Float(cells.count)
                let sd = (cells.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(cells.count)).squareRoot()
                return String(format: "%.3f±%.3f", mean, sd)
            }
            text += "; grid rows top \((0..<4).map(row).joined(separator: " ")), bottom \((1...4).map { row(g.height - $0) }.joined(separator: " "))"
        }
        return text
    }

    static func describe(_ r: CGRect) -> String {
        String(format: "x %.3f y %.3f w %.3f h %.3f", r.minX, r.minY, r.width, r.height)
    }

    /// Gives the whole frame back to each slot whose area no new frame has confirmed for
    /// `staleAfter`, and starts its probe afresh.
    private func release(at now: Date) {
        for (slot, rect) in rects where rect != Self.whole {
            let since = now.timeIntervalSince(freshAt[slot] ?? .distantPast)
            guard since >= Self.staleAfter else { continue }
            Self.log.notice("slot \(slot) bars released: no new frame for \(min(since, 9999), format: .fixed(precision: 0)) s")
            probes[slot] = GlowProbe()
            moves[slot] = (current(slot, at: now), now)
            rects[slot] = Self.whole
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
