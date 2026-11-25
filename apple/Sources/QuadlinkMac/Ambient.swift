import AppKit
import AVFoundation

/// TV-backlight colours in the bars around the layout: each stream edge that faces a bar lends
/// the bar its colours along that edge, dimmed, falling off to black away from the video.
///
/// Colours only, never the picture. Each bar is one strip of colour samples, stretched smoothly
/// along the bar, so neighbouring samples and neighbouring streams flow into each other; a mask
/// fades it away from the video, and new colours cross-fade over a second.
final class Ambient {
    let layer = CALayer()

    /// Frames are pulled this small: an edge's colours need no detail, and the decoder scales.
    static let sampleSize = (width: 64, height: 36)
    // brightness is squeezed into this band, so hue and saturation carry the glow and dark and
    // bright pictures glow alike
    private static let brightness = (floor: 0.28, range: 0.32)
    // averaging pulls colours toward grey; this much saturation puts some back
    private static let saturation = 1.5
    private static let blend = 1.0
    // each sample moves the glow this share of the way to the new colours, so flashes fade out
    private static let follow = 0.3
    // smoothing along a bar, as a share of its length: wide, so the glow tracks the picture's
    // broad colours rather than its detail
    private static let spread = 0.12
    // one colour sample per this many points along a bar
    private static let spacing = 24.0
    // the share of the picture, inward from an edge, whose colours light that edge's bar
    private static let depth = 0.2
    // the fall-off away from the video: opacity at each stop across the bar
    private static let falloff: [(at: Double, alpha: Double)] = [(0, 1), (0.15, 0.8), (0.4, 0.42), (0.7, 0.14), (1, 0)]

    enum Edge { case top, bottom, left, right }

    /// One bar beside the layout and the stream edges that face it.
    private struct Bar {
        let edge: Edge
        let layer: CALayer
        // each stream's span along the bar, in points from the bar's start (left or top)
        let spans: [(slot: Int, from: Double, length: Double)]
        let length: Double
    }

    private var bars: [Bar] = []
    // the last colours sampled from each stream's edges, kept when a stream has no new frame
    private var cache: [String: [RGB]] = [:]
    // each bar's glow as last drawn, which new samples move toward
    private var shown: [Int: [RGB]] = [:]

    struct RGB { var r, g, b: Double }

    init() {
        layer.masksToBounds = true
    }

    /// Lays out one strip per bar around the layout. Frames are in the host view's coordinates,
    /// y up.
    func layout(placed: [Int: NSRect], in bounds: NSRect) {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        bars = []
        shown = [:]
        layer.frame = bounds
        guard !placed.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let box = placed.values.reduce(placed.values.first!) { $0.union($1) }
        let regions: [(Edge, NSRect)] = [
            (.top, NSRect(x: bounds.minX, y: box.maxY, width: bounds.width, height: bounds.maxY - box.maxY)),
            (.bottom, NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: box.minY - bounds.minY)),
            (.left, NSRect(x: bounds.minX, y: bounds.minY, width: box.minX - bounds.minX, height: bounds.height)),
            (.right, NSRect(x: box.maxX, y: bounds.minY, width: bounds.maxX - box.maxX, height: bounds.height)),
        ]
        for (edge, region) in regions where region.width > 1 && region.height > 1 {
            var spans: [(slot: Int, from: Double, length: Double)] = []
            for (slot, f) in placed {
                switch edge {
                case .top where abs(f.maxY - box.maxY) < 1: spans.append((slot, f.minX - region.minX, f.width))
                case .bottom where abs(f.minY - box.minY) < 1: spans.append((slot, f.minX - region.minX, f.width))
                case .left where abs(f.minX - box.minX) < 1: spans.append((slot, region.maxY - f.maxY, f.height))
                case .right where abs(f.maxX - box.maxX) < 1: spans.append((slot, region.maxY - f.maxY, f.height))
                default: break
                }
            }
            guard !spans.isEmpty else { continue }
            let strip = CALayer()
            strip.frame = region
            strip.magnificationFilter = .linear
            strip.backgroundColor = NSColor.black.cgColor
            let mask = CAGradientLayer()
            mask.frame = strip.bounds
            mask.colors = Self.falloff.map { NSColor(white: 1, alpha: $0.alpha).cgColor }
            mask.locations = Self.falloff.map { NSNumber(value: $0.at) }
            // opaque against the video, clear toward the window's edge
            switch edge {
            case .top: (mask.startPoint, mask.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
            case .bottom: (mask.startPoint, mask.endPoint) = (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0))
            case .left: (mask.startPoint, mask.endPoint) = (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5))
            case .right: (mask.startPoint, mask.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
            }
            strip.mask = mask
            layer.addSublayer(strip)
            let length = edge == .top || edge == .bottom ? region.width : region.height
            bars.append(Bar(edge: edge, layer: strip, spans: spans, length: length))
        }
    }

    /// Recolours every bar from its streams' newest frames.
    func sample(_ outputs: [Int: AVPlayerItemVideoOutput]) {
        guard !bars.isEmpty else { return }
        var frames: [Int: CVPixelBuffer] = [:]
        for (slot, out) in outputs {
            let t = out.itemTime(forHostTime: CACurrentMediaTime())
            if out.hasNewPixelBuffer(forItemTime: t), let buf = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                frames[slot] = buf
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.blend)
        for (b, bar) in bars.enumerated() {
            let n = max(2, Int(bar.length / Self.spacing))
            var raw = [RGB?](repeating: nil, count: n)
            for span in bar.spans {
                let count = max(2, Int(span.length / Self.spacing))
                let key = "\(span.slot)-\(bar.edge)"
                if let buf = frames[span.slot] { cache[key] = Self.edgeColors(buf, bar.edge, count: count) }
                guard let colors = cache[key], colors.count == count else { continue }
                for i in 0..<n {
                    let at = (Double(i) + 0.5) * bar.length / Double(n)
                    guard at >= span.from, at < span.from + span.length else { continue }
                    raw[i] = colors[min(count - 1, Int((at - span.from) / span.length * Double(count)))]
                }
            }
            let target = Self.smooth(raw, sigma: max(1.5, Double(n) * Self.spread))
            let prev = shown[b] ?? target
            let next = zip(prev, target).map { p, t in
                RGB(r: p.r + (t.r - p.r) * Self.follow, g: p.g + (t.g - p.g) * Self.follow, b: p.b + (t.b - p.b) * Self.follow)
            }
            shown[b] = next
            bar.layer.contents = Self.image(next.map(Self.glow), vertical: bar.edge == .left || bar.edge == .right)
        }
        CATransaction.commit()
    }

    /// A gaussian blur along the strip; positions with no stream beside them borrow from their
    /// neighbours instead of pulling the glow toward black.
    private static func smooth(_ raw: [RGB?], sigma: Double) -> [RGB] {
        let reach = Int(sigma * 3)
        return raw.indices.map { i in
            var acc = RGB(r: 0, g: 0, b: 0), total = 0.0
            for j in max(0, i - reach)...min(raw.count - 1, i + reach) {
                guard let c = raw[j] else { continue }
                let w = exp(-Double((j - i) * (j - i)) / (2 * sigma * sigma))
                acc.r += c.r * w; acc.g += c.g * w; acc.b += c.b * w; total += w
            }
            return total > 0 ? RGB(r: acc.r / total, g: acc.g / total, b: acc.b / total) : RGB(r: 0, g: 0, b: 0)
        }
    }

    /// The glow for an averaged picture colour: its hue, more saturated, at an even brightness.
    private static func glow(_ c: RGB) -> UInt32 {
        let avg = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        let out = NSColor(
            hue: avg.hueComponent, saturation: min(1, avg.saturationComponent * saturation),
            brightness: brightness.floor + brightness.range * avg.brightnessComponent, alpha: 1
        ).usingColorSpace(.sRGB)!
        let r = UInt32(out.redComponent * 255), g = UInt32(out.greenComponent * 255), b = UInt32(out.blueComponent * 255)
        return 0xFF00_0000 | r << 16 | g << 8 | b
    }

    /// A one-pixel strip of colours, along x for top and bottom bars and down y for side bars.
    private static func image(_ pixels: [UInt32], vertical: Bool) -> CGImage? {
        let w = vertical ? 1 : pixels.count, h = vertical ? pixels.count : 1
        var data = pixels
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
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return [] }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let px = base.assumingMemoryBound(to: UInt8.self)
        let along = edge == .top || edge == .bottom ? w : h
        let across = edge == .top || edge == .bottom ? h : w
        let rows = max(1, Int(Double(across) * depth))
        return (0..<count).map { i in
            let a0 = along * i / count, a1 = max(a0 + 1, along * (i + 1) / count)
            var r = 0, g = 0, b = 0, n = 0
            for a in a0..<a1 {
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
