import AppKit
import AVFoundation

/// TV-backlight colours in the bars around the layout: each stream edge that faces a bar lends
/// that bar its average colours, dimmed, fading to black away from the video.
///
/// Colours only, never the picture: each edge is reduced to a few segment averages, blended over
/// a second and blurred together, so a cut or a flash drifts in rather than flickers.
final class Ambient {
    let layer = CALayer()

    /// Frames are pulled this small: an edge average needs no detail, and the scaling is the
    /// decoder's work, not ours.
    static let sampleSize = (width: 64, height: 36)
    private static let brightness = 0.85
    // averaging pulls colours toward grey; this much saturation puts some back
    private static let saturation = 1.6
    private static let blend = 1.0
    private static let segments = 6
    // the share of the picture, inward from an edge, whose average colours that edge's band
    private static let depth = 0.2
    // the band holds its colour this far out from the video before fading to black
    private static let hold = 0.3

    enum Edge { case top, bottom, left, right }

    private struct Band {
        let slot: Int
        let edge: Edge
        let layers: [CAGradientLayer]
    }

    private var bands: [Band] = []

    init() {
        layer.masksToBounds = true
        // a blur across the segments hides the steps between them
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(18, forKey: kCIInputRadiusKey)
            layer.filters = [blur]
        }
    }

    /// Lays out one band per stream edge that faces a bar. Frames are in the host view's
    /// coordinates, y up.
    func layout(placed: [Int: NSRect], in bounds: NSRect) {
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        bands = []
        layer.frame = bounds
        guard !placed.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let box = placed.values.reduce(placed.values.first!) { $0.union($1) }
        for (slot, f) in placed {
            if abs(f.maxY - box.maxY) < 1, bounds.maxY - box.maxY > 1 {
                add(slot, .top, NSRect(x: f.minX, y: box.maxY, width: f.width, height: bounds.maxY - box.maxY))
            }
            if abs(f.minY - box.minY) < 1, box.minY - bounds.minY > 1 {
                add(slot, .bottom, NSRect(x: f.minX, y: bounds.minY, width: f.width, height: box.minY - bounds.minY))
            }
            if abs(f.minX - box.minX) < 1, box.minX - bounds.minX > 1 {
                add(slot, .left, NSRect(x: bounds.minX, y: f.minY, width: box.minX - bounds.minX, height: f.height))
            }
            if abs(f.maxX - box.maxX) < 1, bounds.maxX - box.maxX > 1 {
                add(slot, .right, NSRect(x: box.maxX, y: f.minY, width: bounds.maxX - box.maxX, height: f.height))
            }
        }
    }

    private func add(_ slot: Int, _ edge: Edge, _ region: NSRect) {
        let n = Self.segments
        var layers: [CAGradientLayer] = []
        for i in 0..<n {
            let g = CAGradientLayer()
            g.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
            g.locations = [0, NSNumber(value: Self.hold), 1]
            switch edge {
            case .top, .bottom:
                let w = region.width / Double(n)
                g.frame = NSRect(x: region.minX + Double(i) * w, y: region.minY, width: w, height: region.height)
            case .left, .right:
                // segment 0 is the top of the picture; this layer's y grows upward
                let h = region.height / Double(n)
                g.frame = NSRect(x: region.minX, y: region.maxY - Double(i + 1) * h, width: region.width, height: h)
            }
            // the colour sits against the video and fades to black toward the window's edge
            switch edge {
            case .top: (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1))
            case .bottom: (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0))
            case .left: (g.startPoint, g.endPoint) = (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5))
            case .right: (g.startPoint, g.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
            }
            layer.addSublayer(g)
            layers.append(g)
        }
        bands.append(Band(slot: slot, edge: edge, layers: layers))
    }

    /// Recolours every band from its stream's newest frame; streams with no new frame keep theirs.
    func sample(_ outputs: [Int: AVPlayerItemVideoOutput]) {
        guard !bands.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(Self.blend)
        var frames: [Int: CVPixelBuffer] = [:]
        for band in bands {
            if frames[band.slot] == nil, let out = outputs[band.slot] {
                let t = out.itemTime(forHostTime: CACurrentMediaTime())
                if out.hasNewPixelBuffer(forItemTime: t), let buf = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                    frames[band.slot] = buf
                }
            }
            guard let buf = frames[band.slot] else { continue }
            for (i, color) in Self.edgeColors(buf, band.edge, count: Self.segments).enumerated() {
                band.layers[i].colors = [color, color, NSColor.black.cgColor]
            }
        }
        CATransaction.commit()
    }

    /// Average colours of `count` segments along one edge of a BGRA frame, dimmed.
    static func edgeColors(_ buffer: CVPixelBuffer, _ edge: Edge, count: Int) -> [CGColor] {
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
            let avg = NSColor(srgbRed: Double(r) * k, green: Double(g) * k, blue: Double(b) * k, alpha: 1)
            return NSColor(
                hue: avg.hueComponent, saturation: min(1, avg.saturationComponent * saturation),
                brightness: avg.brightnessComponent * brightness, alpha: 1
            ).cgColor
        }
    }
}
