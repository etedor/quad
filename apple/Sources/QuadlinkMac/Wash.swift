import AppKit

/// A soft wash of the colours on screen across the whole window, under the tiles' spills, so the
/// bars settle on the streams' light instead of black.
///
/// Every tile's light grid is laid onto a coarse window-sized field where the tile sits; each
/// empty cell takes a gaussian-weighted mean of the lit cells around it, so the bars fill with the
/// nearest streams' colours without darkening, and new colours cross-fade over a second.
final class Wash {
    let layer = CALayer()

    private static let columns = 32
    // the spread of the wash, in cells: wide, so it carries broad colour and no detail
    private static let sigma = 3.0
    private static let strength: Float = 0.35

    init() {
        layer.magnificationFilter = .linear
        layer.opacity = Self.strength
    }

    /// Repaints the wash from each shown tile's frame (host view coordinates, y up) and light grid.
    func update(_ tiles: [(frame: NSRect, light: [UInt32])], in bounds: NSRect) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let w = Self.columns, h = max(4, Int((Double(w) * bounds.height / bounds.width).rounded()))
        let (lw, lh) = Tile.lightGrid
        var lit = [SIMD3<Double>?](repeating: nil, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                // the cell's centre in host coordinates; y is measured from the top for the grid
                let px = bounds.minX + (Double(x) + 0.5) * bounds.width / Double(w)
                let py = bounds.maxY - (Double(y) + 0.5) * bounds.height / Double(h)
                for t in tiles where t.light.count == lw * lh && t.frame.contains(CGPoint(x: px, y: py)) {
                    let gx = min(lw - 1, Int((px - t.frame.minX) / t.frame.width * Double(lw)))
                    let gy = min(lh - 1, Int((t.frame.maxY - py) / t.frame.height * Double(lh)))
                    let c = t.light[gy * lw + gx]
                    lit[y * w + x] = SIMD3(Double(c >> 16 & 0xFF), Double(c >> 8 & 0xFF), Double(c & 0xFF))
                }
            }
        }
        let reach = Int(Self.sigma * 3)
        var cells = [UInt32](repeating: 0xFF00_0000, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var acc = SIMD3<Double>(0, 0, 0), total = 0.0
                for j in max(0, y - reach)...min(h - 1, y + reach) {
                    for i in max(0, x - reach)...min(w - 1, x + reach) {
                        guard let c = lit[j * w + i] else { continue }
                        let d2 = Double((i - x) * (i - x) + (j - y) * (j - y))
                        let k = exp(-d2 / (2 * Self.sigma * Self.sigma))
                        acc += c * k
                        total += k
                    }
                }
                guard total > 1e-6 else { continue }
                let c = acc / total
                cells[y * w + x] = 0xFF00_0000 | UInt32(c.x) << 16 | UInt32(c.y) << 8 | UInt32(c.z)
            }
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(1)
        layer.contents = Tile.image(cells, width: w, height: h)
        CATransaction.commit()
    }
}
