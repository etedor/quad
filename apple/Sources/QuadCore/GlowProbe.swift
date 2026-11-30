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
    private var tracker = ActiveAreaTracker()
    private var last: Date?

    public init() {}

    /// Reads `frame` unless the last read was under `every` seconds ago.
    public func update(_ frame: CVPixelBuffer, now: Date = Date(), every: TimeInterval = 1) {
        if let last, now.timeIntervalSince(last) < every { return }
        last = now
        guard let grid = LumaGrid(frame) else { return }
        aspect = Double(CVPixelBufferGetWidth(frame)) / Double(max(1, CVPixelBufferGetHeight(frame)))
        active = tracker.update(ActiveArea.detect(grid))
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

    /// Samples the luma plane of a video-range 4:2:0 frame; each cell averages four points.
    public init?(_ frame: CVPixelBuffer, width: Int = 320) {
        guard CVPixelBufferGetPlaneCount(frame) == 2 else { return nil }
        let w = CVPixelBufferGetWidthOfPlane(frame, 0), h = CVPixelBufferGetHeightOfPlane(frame, 0)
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

extension ActiveArea {
    /// The standard picture shapes, width over height.
    public static let standard = [4.0 / 3, 16.0 / 9, 1.85, 2.39, 1]
    /// How far a detected shape may be from a standard one, as a share of it.
    static let shapeTolerance = 0.02
    /// How far from the frame's centre a picture may sit and still count as centred, as a share
    /// of the frame along that axis.
    static let centreTolerance = 0.01

    /// The detected area snapped to the nearest standard shape within tolerance, or the whole
    /// frame when none is: an overlay in a bar can widen the area to an odd shape, and an odd crop
    /// looks worse than none. The snapped area keeps the detected extent across the bars, sits on
    /// the detected centre, or the frame's when that is near, and stays inside the frame.
    /// `aspect` is the frame's width over its height.
    public static func snap(_ r: CGRect, aspect: Double) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard r.width < 1 || r.height < 1, r.width > 0, r.height > 0 else { return whole }
        let shape = r.width / r.height * aspect
        guard let ratio = standard.min(by: { abs(shape / $0 - 1) < abs(shape / $1 - 1) }),
              abs(shape / ratio - 1) <= shapeTolerance else { return whole }
        func centred(_ c: Double) -> Double { abs(c - 0.5) <= centreTolerance ? 0.5 : c }
        // a letterbox keeps its width and takes its height from the shape; a pillarbox, or bars on
        // all sides, the other way
        var w = r.width, h = r.height
        if r.width >= 1 {
            h = min(1, w * aspect / ratio)
        } else {
            w = min(1, h * ratio / aspect)
        }
        let x = min(max(centred(r.midX) - w / 2, 0), 1 - w), y = min(max(centred(r.midY) - h / 2, 0), 1 - h)
        return CGRect(x: x, y: y, width: w, height: h)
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
