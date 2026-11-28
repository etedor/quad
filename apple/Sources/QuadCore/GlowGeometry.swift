import CoreGraphics

/// Where the ambient glow comes from: the tiles beside a bar, each tile's picture enlarged into
/// a spill and a wider wash, on a small canvas that the blurs leave no detail on.
public enum GlowGeometry {
    /// The spill: the tile's own picture, enlarged by this much and blurred.
    public static let spillScale = 1.3
    public static let spillBlur = 80.0
    // the wash reaches this far beyond the tile, so the bars fill with colour instead of fading out
    public static let washScale = 2.2
    public static let washBlur = 160.0
    // the canvas resolution: the blurs leave no detail finer than this
    public static let pxPerPt = 0.1

    /// Room around the view for the wash's blur, which would otherwise stop at the view's edge.
    public static var margin: Double { washBlur * 2 }

    /// The tiles that touch a bar, in top-left points; none when the tiles fill the view.
    ///
    /// Glow hidden behind tiles still makes macOS composite the window on the GPU every frame;
    /// with none, the videos go to the display hardware at almost no cost.
    public static func lit(_ placed: [(slot: Int, frame: CGRect)], in size: CGSize) -> [(slot: Int, frame: CGRect)] {
        guard let first = placed.first?.frame else { return [] }
        let box = placed.dropFirst().reduce(first) { $0.union($1.frame) }
        let top = box.minY > 1, bottom = size.height - box.maxY > 1
        let left = box.minX > 1, right = size.width - box.maxX > 1
        return placed.filter { p in
            let f = p.frame
            return (top && f.minY <= box.minY + 1) || (bottom && f.maxY >= box.maxY - 1)
                || (left && f.minX <= box.minX + 1) || (right && f.maxX >= box.maxX - 1)
        }
    }

    /// The canvas for a view of `size`, in pixels.
    public static func canvas(for size: CGSize) -> CGSize {
        CGSize(width: ((size.width + 2 * margin) * pxPerPt).rounded(), height: ((size.height + 2 * margin) * pxPerPt).rounded())
    }

    /// A tile's wash and spill on the canvas, in pixels with y up, as GlowRenderer takes them.
    public static func rects(for frame: CGRect, in size: CGSize) -> (wash: CGRect, spill: CGRect) {
        func grown(_ s: Double) -> CGRect {
            frame.insetBy(dx: -frame.width * (s - 1) / 2, dy: -frame.height * (s - 1) / 2)
        }
        func canvas(_ r: CGRect) -> CGRect {
            CGRect(x: (r.minX + margin) * pxPerPt, y: (size.height - r.maxY + margin) * pxPerPt,
                   width: r.width * pxPerPt, height: r.height * pxPerPt)
        }
        return (canvas(grown(washScale)), canvas(grown(spillScale)))
    }
}
