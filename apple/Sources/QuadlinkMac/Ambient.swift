import AppKit
import AVFoundation

/// TV-backlight colours behind the layout, as light on a wall: every stream is a light source in
/// its edge colours, and the light spreads across a coarse field the size of the window, fading
/// with distance, wrapping corners and pooling where bars meet, over a dim ground of the overall
/// colour on screen.
///
/// Colours only, never the picture: the field is about 48 cells wide and is stretched smoothly
/// over the window behind the tiles, which cover the sources themselves.
final class Ambient {
    let layer = CALayer()

    /// Frames are pulled this small: an edge's colours need no detail, and the decoder scales.
    static let sampleSize = (width: 64, height: 36)
    private static let columns = 48
    // brightness is squeezed into this band, so hue and saturation carry the light and dark and
    // bright pictures light the wall alike
    private static let brightness = (floor: 0.28, range: 0.32)
    // averaging pulls colours toward grey; this much saturation puts some back
    private static let saturation = 1.5
    private static let blend = 1.0
    // each sample moves the light this share of the way to the new colours, so flashes fade out
    private static let follow = 0.3
    // the share of the picture, inward from an edge, whose colours light that edge
    private static let depth = 0.2
    // light spreads one cell per pass and keeps this much of itself each pass
    private static let passes = 28
    private static let decay = 0.9
    // the ground is the average light on screen at this strength
    private static let ground = 0.22

    enum Edge { case top, bottom, left, right }

    struct RGB {
        var r, g, b: Double
        static let black = RGB(r: 0, g: 0, b: 0)
    }

    // window size in points, the field's size in cells, and each stream's cells, y down
    private var size = CGSize.zero
    private var grid = (w: 0, h: 0)
    private var streams: [(slot: Int, x0: Int, y0: Int, x1: Int, y1: Int)] = []
    // the last colours sampled from each stream edge, kept when a stream has no new frame
    private var cache: [String: [RGB]] = [:]
    // the field as last drawn, which new samples move toward
    private var shown: [RGB] = []

    init() {
        layer.magnificationFilter = .linear
        layer.backgroundColor = NSColor.black.cgColor
    }

    /// Fits the field to the window and notes which cells each stream covers. Frames are in the
    /// host view's coordinates, y up.
    func layout(placed: [Int: NSRect], in bounds: NSRect) {
        layer.frame = bounds
        size = bounds.size
        shown = []
        streams = []
        guard !placed.isEmpty, bounds.width > 1, bounds.height > 1,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else {
            layer.contents = nil
            return
        }
        let w = Self.columns, h = max(6, min(80, Int((Double(w) * bounds.height / bounds.width).rounded())))
        grid = (w, h)
        let cw = bounds.width / Double(w), ch = bounds.height / Double(h)
        for (slot, f) in placed {
            let top = bounds.maxY - f.maxY
            streams.append((
                slot,
                Int((f.minX - bounds.minX) / cw), Int(top / ch),
                max(Int((f.minX - bounds.minX) / cw) + 1, Int(((f.maxX - bounds.minX) / cw).rounded())),
                max(Int(top / ch) + 1, Int(((top + f.height) / ch).rounded()))
            ))
        }
    }

    /// Relights the field from the streams' newest frames.
    func sample(_ outputs: [Int: AVPlayerItemVideoOutput]) {
        guard !streams.isEmpty else { return }
        let (w, h) = grid
        // sources: each stream's cells hold the colour of its nearest edge at that point
        var field = [RGB](repeating: .black, count: w * h)
        var source = [Bool](repeating: false, count: w * h)
        var sum = RGB.black, lit = 0.0
        for s in streams {
            let out = outputs[s.slot]
            var buf: CVPixelBuffer?
            if let out {
                let t = out.itemTime(forHostTime: CACurrentMediaTime())
                if out.hasNewPixelBuffer(forItemTime: t) { buf = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) }
            }
            let cols = s.x1 - s.x0, rows = s.y1 - s.y0
            var edges: [Edge: [RGB]] = [:]
            for (edge, count) in [(Edge.top, cols), (.bottom, cols), (.left, rows), (.right, rows)] {
                let key = "\(s.slot)-\(edge)-\(count)"
                if let buf { cache[key] = Self.edgeColors(buf, edge, count: count).map(Self.glow) }
                edges[edge] = cache[key]
            }
            guard let top = edges[.top], let bottom = edges[.bottom], let left = edges[.left], let right = edges[.right]
            else { continue }
            for y in s.y0..<min(h, s.y1) {
                for x in s.x0..<min(w, s.x1) {
                    let i = x - s.x0, j = y - s.y0
                    let near = min(j, rows - 1 - j, i, cols - 1 - i)
                    let c = near == j ? top[i] : near == rows - 1 - j ? bottom[i] : near == i ? left[j] : right[j]
                    field[y * w + x] = c
                    source[y * w + x] = true
                    sum.r += c.r; sum.g += c.g; sum.b += c.b; lit += 1
                }
            }
        }
        guard lit > 0 else { return }
        // spread: each pass, every cell outside the streams takes the dimmed mean of its neighbours
        for _ in 0..<Self.passes {
            var next = field
            for y in 0..<h {
                for x in 0..<w where !source[y * w + x] {
                    var acc = RGB.black, n = 0.0
                    for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, nx < w, ny >= 0, ny < h else { continue }
                        let c = field[ny * w + nx]
                        acc.r += c.r; acc.g += c.g; acc.b += c.b; n += 1
                    }
                    let k = Self.decay / n
                    next[y * w + x] = RGB(r: acc.r * k, g: acc.g * k, b: acc.b * k)
                }
            }
            field = next
        }
        // the ground: the average light, dim, wherever the spread light is weaker
        let g = RGB(r: sum.r / lit * Self.ground, g: sum.g / lit * Self.ground, b: sum.b / lit * Self.ground)
        field = field.map { RGB(r: max($0.r, g.r), g: max($0.g, g.g), b: max($0.b, g.b)) }
        let target = field
        let prev = shown.count == target.count ? shown : target
        shown = zip(prev, target).map { p, t in
            RGB(r: p.r + (t.r - p.r) * Self.follow, g: p.g + (t.g - p.g) * Self.follow, b: p.b + (t.b - p.b) * Self.follow)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.blend)
        layer.contents = Self.image(shown, width: w, height: h)
        CATransaction.commit()
    }

    /// The light for an averaged picture colour: its hue, more saturated, at an even brightness.
    private static func glow(_ c: RGB) -> RGB {
        let avg = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        let out = NSColor(
            hue: avg.hueComponent, saturation: min(1, avg.saturationComponent * saturation),
            brightness: brightness.floor + brightness.range * avg.brightnessComponent, alpha: 1
        ).usingColorSpace(.sRGB)!
        return RGB(r: out.redComponent, g: out.greenComponent, b: out.blueComponent)
    }

    private static func image(_ cells: [RGB], width w: Int, height h: Int) -> CGImage? {
        var data = cells.map { c -> UInt32 in
            let r = UInt32(max(0, min(1, c.r)) * 255), g = UInt32(max(0, min(1, c.g)) * 255)
            let b = UInt32(max(0, min(1, c.b)) * 255)
            return 0xFF00_0000 | r << 16 | g << 8 | b
        }
        return data.withUnsafeMutableBytes { raw in
            CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )?.makeImage()
        }
    }

    /// Average colours of `count` segments along one edge of a BGRA frame, in reading order: left
    /// to right, or top to bottom.
    static func edgeColors(_ buffer: CVPixelBuffer, _ edge: Edge, count: Int) -> [RGB] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard count > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let px = base.assumingMemoryBound(to: UInt8.self)
        let along = edge == .top || edge == .bottom ? w : h
        let across = edge == .top || edge == .bottom ? h : w
        let rows = max(1, Int(Double(across) * depth))
        return (0..<count).map { i in
            let a0 = along * i / count, a1 = max(a0 + 1, along * (i + 1) / count)
            var r = 0, g = 0, b = 0, n = 0
            for a in a0..<min(a1, along) {
                for d in 0..<rows {
                    let (x, y): (Int, Int)
                    switch edge {
                    case .top: (x, y) = (a, d)
                    case .bottom: (x, y) = (a, h - 1 - d)
                    case .left: (x, y) = (d, a)
                    case .right: (x, y) = (w - 1 - d, a)
                    }
                    let p = px + y * row + x * 4
                    b += Int(p[0]); g += Int(p[1]); r += Int(p[2]); n += 1
                }
            }
            let k = 1 / 255 / Double(max(n, 1))
            return RGB(r: Double(r) * k, g: Double(g) * k, b: Double(b) * k)
        }
    }
}
