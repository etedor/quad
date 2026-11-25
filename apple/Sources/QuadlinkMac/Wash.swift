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
        // a normalised blur, done as rows then columns: the colours and a mask of which cells are
        // lit are blurred alike, and each cell's colour is the ratio, so empty cells borrow from
        // their lit neighbours without darkening
        let reach = Int(Self.sigma * 3)
        let kernel = (-reach...reach).map { exp(-Double($0 * $0) / (2 * Self.sigma * Self.sigma)) }
        var color = lit.map { $0 ?? SIMD3(0, 0, 0) }
        var mask = lit.map { $0 == nil ? 0.0 : 1.0 }
        for horizontal in [true, false] {
            var c2 = color, m2 = mask
            for y in 0..<h {
                for x in 0..<w {
                    var acc = SIMD3<Double>(0, 0, 0), total = 0.0
                    for (o, k) in zip(-reach...reach, kernel) {
                        let (i, j) = horizontal ? (x + o, y) : (x, y + o)
                        guard i >= 0, i < w, j >= 0, j < h else { continue }
                        acc += color[j * w + i] * k
                        total += mask[j * w + i] * k
                    }
                    c2[y * w + x] = acc
                    m2[y * w + x] = total
                }
            }
            color = c2
            mask = m2
        }
        var cells = [UInt32](repeating: 0xFF00_0000, count: w * h)
        for i in 0..<(w * h) where mask[i] > 1e-6 {
            let c = color[i] / mask[i]
            cells[i] = 0xFF00_0000 | UInt32(min(255, c.x)) << 16 | UInt32(min(255, c.y)) << 8 | UInt32(min(255, c.z))
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(1)
        layer.contents = Tile.image(cells, width: w, height: h)
        CATransaction.commit()
    }
}
