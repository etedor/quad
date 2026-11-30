import CoreGraphics
import CoreVideo
import Foundation

/// A tile's picture as the glow sees it, read from a small copy of its frame about once a second:
/// the active picture inside any letterbox or pillarbox bars, and the mean lightness.
public final class GlowProbe {
    /// The active picture in texture coordinates (0–1, y down); the whole frame until bars are seen.
    public private(set) var active = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The frame's mean Oklab lightness, 0–1; nil before the first read.
    public private(set) var meanL: Float?
    private var tracker = ActiveAreaTracker()
    private var last: Date?

    public init() {}

    /// Reads `frame` unless the last read was under `every` seconds ago.
    public func update(_ frame: CVPixelBuffer, now: Date = Date(), every: TimeInterval = 1) {
        if let last, now.timeIntervalSince(last) < every { return }
        last = now
        guard let grid = LumaGrid(frame) else { return }
        meanL = grid.meanL
        active = tracker.update(ActiveArea.detect(grid))
    }
}

/// A frame's luma on a grid 64 cells wide, full range 0–1, rows from the top.
public struct LumaGrid {
    public let width: Int, height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    /// Samples the luma plane of a video-range 4:2:0 frame; each cell averages four points.
    public init?(_ frame: CVPixelBuffer, width: Int = 64) {
        guard CVPixelBufferGetPlaneCount(frame) == 2 else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(frame, 0), h = CVPixelBufferGetHeightOfPlane(frame, 0)
        guard w >= width, h >= 2 else { return nil }
        let rows = max(2, Int((Double(width) * Double(h) / Double(w)).rounded()))
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(frame, 0)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        var values = [Float](repeating: 0, count: width * rows)
        for r in 0..<rows {
            for c in 0..<width {
                var sum = 0
                for (fx, fy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    let x = min(w - 1, Int((Double(c) + fx) * Double(w) / Double(width)))
                    let y = min(h - 1, Int((Double(r) + fy) * Double(h) / Double(rows)))
                    sum += Int(base[y * stride + x])
                }
                values[r * width + c] = max(0, min(1, (Float(sum) / 4 - 16) / 219))
            }
        }
        self.init(width: width, height: rows, values: values)
    }

    subscript(x x: Int, y y: Int) -> Float { values[y * width + x] }

    /// The mean Oklab lightness: for a grey, L is the cube root of linear luminance.
    var meanL: Float {
        let total = values.reduce(Float(0)) { s, v in
            let lin = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            return s + cbrt(lin)
        }
        return total / Float(values.count)
    }
}

public enum ActiveArea {
    /// A bar's rows or columns are near black and nearly uniform.
    static let dark: Float = 0.06, flat: Float = 0.015
    /// Bars may take at most this share of either axis; more reads as a dark scene, not bars.
    static let maxBars = 0.5

    /// The active picture inside the bars at the frame's edges, in texture coordinates; the whole
    /// frame when the bars found would leave less than half of either axis.
    public static func detect(_ g: LumaGrid) -> CGRect {
        func isBar(_ cells: [Float]) -> Bool {
            let mean = cells.reduce(0, +) / Float(cells.count)
            let sd = sqrt(cells.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(cells.count))
            return mean < dark && sd < flat
        }
        func row(_ y: Int) -> [Float] { (0..<g.width).map { g[x: $0, y: y] } }
        func column(_ x: Int) -> [Float] { (0..<g.height).map { g[x: x, y: $0] } }
        func count(_ n: Int, _ line: (Int) -> [Float], from: Int, step: Int) -> Int {
            var k = 0
            while k < n, isBar(line(from + k * step)) { k += 1 }
            return k
        }
        let top = count(g.height, row, from: 0, step: 1)
        let bottom = count(g.height, row, from: g.height - 1, step: -1)
        let left = count(g.width, column, from: 0, step: 1)
        let right = count(g.width, column, from: g.width - 1, step: -1)
        let w = 1 - Double(left + right) / Double(g.width), h = 1 - Double(top + bottom) / Double(g.height)
        guard w >= 1 - maxBars, h >= 1 - maxBars else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: Double(left) / Double(g.width), y: Double(top) / Double(g.height), width: w, height: h)
    }
}

/// Holds the active area steady: a new one takes over only after three agreeing detections in a
/// row, so a dark moment or a caption doesn't make the glow jump.
public struct ActiveAreaTracker {
    public private(set) var current = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var candidate: CGRect?
    private var agreeing = 0
    static let needed = 3
    /// Detections closer than this, in texture coordinates, agree: about two grid cells.
    static let tolerance = 0.035

    public init() {}

    public mutating func update(_ detected: CGRect) -> CGRect {
        func near(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < Self.tolerance && abs(a.minY - b.minY) < Self.tolerance
                && abs(a.maxX - b.maxX) < Self.tolerance && abs(a.maxY - b.maxY) < Self.tolerance
        }
        if let c = candidate, near(c, detected) {
            agreeing += 1
        } else {
            candidate = detected
            agreeing = 1
        }
        if agreeing >= Self.needed, let c = candidate { current = c }
        return current
    }
}
