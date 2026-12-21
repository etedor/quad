import CoreGraphics
import CoreVideo
import Foundation

/// The active picture inside any letterbox or pillarbox bars in a tile's stream, read from a small
/// copy of its frame about once a second.
public final class GlowProbe {
    /// The active picture in texture coordinates (0–1, y down); the whole frame until bars are seen.
    public private(set) var active = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// The frame's width over its height, in pixels; the streams' pixels are square.
    public private(set) var aspect = 16.0 / 9
    /// The standard shape whose bars the frame shows (ActiveArea.snap), in texture coordinates,
    /// held steady by its own tracker: dark picture beside the bars moves `active` but not this.
    public private(set) var standard = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var tracker = ActiveAreaTracker()
    private var standardTracker = ActiveAreaTracker()
    private var last: Date?

    public init() {}

    /// Reads `frame` unless the last read was under `every` seconds ago.
    public func update(_ frame: CVPixelBuffer, now: Date = Date(), every: TimeInterval = 1) {
        if let last, now.timeIntervalSince(last) < every { return }
        last = now
        if let m = Self.measure(frame) { update(found: m.found, aspect: m.aspect) }
    }

    /// The area `frame` shows and its aspect, before the trackers: the costly part, which any
    /// thread may run.
    public static func measure(_ frame: CVPixelBuffer) -> (found: CGRect, aspect: Double)? {
        guard let grid = LumaGrid(frame) else { return nil }
        return (ActiveArea.detect(grid), Double(CVPixelBufferGetWidth(frame)) / Double(max(1, CVPixelBufferGetHeight(frame))))
    }

    /// Takes a measured area.
    public func update(found: CGRect, aspect: Double) {
        self.aspect = aspect
        active = tracker.update(found)
        standard = standardTracker.update(ActiveArea.snap(found, aspect: aspect))
    }
}

/// A frame's luma on a grid, full range 0–1, rows from the top. 320 cells across a 1280-pixel
/// frame are 4 pixels each, fine enough to tell a 4:3 picture from its neighbours in aspect.
public struct LumaGrid {
    public let width: Int, height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    /// Samples the luma plane of an 8- or 10-bit, video- or full-range 4:2:0 frame, within its clean
    /// aperture; each cell averages four points.
    public init?(_ frame: CVPixelBuffer, width: Int = 320) {
        // 8- or 10-bit 4:2:0, video or full range: a 10-bit sample's high byte is its top 8 bits
        let format = CVPixelBufferGetPixelFormatType(frame)
        let bytes: Int, full: Bool
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (bytes, full) = (1, false)
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: (bytes, full) = (1, true)
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: (bytes, full) = (2, false)
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: (bytes, full) = (2, true)
        default: return nil
        }
        // the picture alone: a decoder's buffer can hold padding rows past its clean aperture
        let clean = CVImageBufferGetCleanRect(frame).integral
        let planeW = CVPixelBufferGetWidthOfPlane(frame, 0), planeH = CVPixelBufferGetHeightOfPlane(frame, 0)
        let x0 = max(0, Int(clean.minX)), y0 = max(0, Int(clean.minY))
        let w = min(planeW - x0, Int(clean.width) > 0 ? Int(clean.width) : planeW), h = min(planeH - y0, Int(clean.height) > 0 ? Int(clean.height) : planeH)
        let width = min(width, w)
        guard width >= 2, h >= 2 else { return nil }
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
                    let x = x0 + min(w - 1, Int((Double(c) + fx) * Double(w) / Double(width)))
                    let y = y0 + min(h - 1, Int((Double(r) + fy) * Double(h) / Double(rows)))
                    // little-endian: a 10-bit sample's high byte comes second
                    sum += Int(base[y * stride + x * bytes + bytes - 1])
                }
                let mean = Float(sum) / 4
                values[r * width + c] = max(0, min(1, full ? mean / 255 : (mean - 16) / 219))
            }
        }
        self.init(width: width, height: rows, values: values)
    }

    subscript(x x: Int, y y: Int) -> Float { values[y * width + x] }
}

public enum ActiveArea {
    /// A bar's rows or columns are near black and nearly uniform.
    static let dark: Float = 0.06, flat: Float = 0.01
    /// How far a bar's rows or columns may differ in mean from the one at the frame's edge.
    static let sameBlack: Float = 0.02
    /// Bars may take at most this share of either axis; more reads as a dark scene, not bars.
    static let maxBars = 0.5

    /// The active picture inside the bars at the frame's edges, in texture coordinates; the whole
    /// frame when the bars found would leave less than half of either axis.
    public static func detect(_ g: LumaGrid) -> CGRect {
        func stats(_ cells: [Float]) -> (mean: Float, sd: Float) {
            let mean = cells.reduce(0, +) / Float(cells.count)
            return (mean, sqrt(cells.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(cells.count)))
        }
        func row(_ y: Int) -> [Float] { (0..<g.width).map { g[x: $0, y: y] } }
        func column(_ x: Int) -> [Float] { (0..<g.height).map { g[x: x, y: $0] } }
        // a bar is one black from the frame's edge inward: dark picture beside it, a studio's
        // backdrop or a night sky, is noisier and seldom the same black
        func count(_ n: Int, _ line: (Int) -> [Float], from: Int, step: Int) -> Int {
            let edge = stats(line(from))
            guard edge.mean < dark, edge.sd < flat else { return 0 }
            var k = 0
            while k < n {
                let s = stats(line(from + k * step))
                guard s.mean < dark, s.sd < flat, abs(s.mean - edge.mean) < sameBlack else { break }
                k += 1
            }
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

extension ActiveArea {
    /// The standard picture shapes, width over height.
    public static let standard = [4.0 / 3, 16.0 / 9, 1.85, 2.39, 1]
    /// The share of a standard shape's bar, at its inner edge, that may hold picture. An SD
    /// stream scaled with all 720 of its samples is about 1.37:1, not 4:3, so its picture reaches
    /// about 10% into a 4:3 shape's bars.
    static let barSlack = 0.2

    /// The standard shape whose bars the detected area leaves dark, centred in the frame: of the
    /// shapes whose bars, less `barSlack` at their inner edge, lie inside the bars found on both
    /// sides, the one that crops most. Dark picture beside the bars widens the bars found but
    /// rarely enough to pass the next shape; an overlay in a bar narrows them, and leaves the
    /// whole frame when no shape's bars fit. `aspect` is the frame's width over its height.
    public static func snap(_ r: CGRect, aspect: Double) -> CGRect {
        var best = CGRect(x: 0, y: 0, width: 1, height: 1), cut = 0.0
        for ratio in standard {
            if ratio < aspect / 1.001 {
                // a pillarbox: bars left and right
                let w = ratio / aspect, bar = (1 - w) / 2
                if min(r.minX, 1 - r.maxX) >= bar * (1 - barSlack), bar > cut {
                    best = CGRect(x: bar, y: 0, width: w, height: 1)
                    cut = bar
                }
            } else if ratio > aspect * 1.001 {
                let h = aspect / ratio, bar = (1 - h) / 2
                if min(r.minY, 1 - r.maxY) >= bar * (1 - barSlack), bar > cut {
                    best = CGRect(x: 0, y: bar, width: 1, height: h)
                    cut = bar
                }
            }
        }
        return best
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
