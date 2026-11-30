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
        return (onCanvas(grown(washScale), in: size), onCanvas(grown(spillScale), in: size))
    }

    /// A rect in top-left view points, on the canvas in pixels with y up.
    public static func onCanvas(_ r: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: (r.minX + margin) * pxPerPt, y: (size.height - r.maxY + margin) * pxPerPt,
               width: r.width * pxPerPt, height: r.height * pxPerPt)
    }

    /// A side of a tile, in top-left view points.
    public enum Side: CaseIterable, Hashable {
        case top, bottom, left, right
    }

    /// The part of a slot's frame that a stream's active picture covers, in the slot's points;
    /// `active` is in texture coordinates.
    public static func cropped(_ frame: CGRect, active: CGRect) -> CGRect {
        CGRect(x: frame.minX + active.minX * frame.width, y: frame.minY + active.minY * frame.height,
               width: active.width * frame.width, height: active.height * frame.height)
    }

    /// For the glow with each stream's bars cropped: every tile whose picture gives light, its
    /// picture's frame, and the sides it lights. A picture lights a side with a cropped bar, into
    /// its own slot, and a side whose slot faces a strip (`edges`), on into the strip. `slotSides`
    /// are the slot's sides that face a strip: past the others, the light stops at the slot, so
    /// none of it falls into a neighbour's slot.
    public static func emitters(
        _ placed: [(slot: Int, frame: CGRect, active: CGRect)], in size: CGSize
    ) -> [(slot: Int, frame: CGRect, picture: CGRect, sides: Set<Side>, slotSides: Set<Side>)] {
        let outer = Dictionary(uniqueKeysWithValues: edges(placed.map { ($0.slot, $0.frame) }, in: size).map { ($0.slot, $0.sides) })
        return placed.compactMap { p in
            let f = p.frame, pic = cropped(f, active: p.active), slotSides = outer[p.slot] ?? []
            var sides = slotSides
            if pic.minY - f.minY > 1 { sides.insert(.top) }
            if f.maxY - pic.maxY > 1 { sides.insert(.bottom) }
            if pic.minX - f.minX > 1 { sides.insert(.left) }
            if f.maxX - pic.maxX > 1 { sides.insert(.right) }
            return sides.isEmpty ? nil : (p.slot, f, pic, sides, slotSides)
        }
    }

    /// A cropped tile's own glow, for its bars alone: its slot taken as the whole view, with the
    /// usual margin, so no other tile's light reaches it. `slot` and `picture` are in view points;
    /// the rects are on a canvas of `canvas` pixels, as GlowRenderer takes them. The picture
    /// lights each side where a bar is cut away; nil when it has none. `slotOnCanvas` is the slot
    /// on that canvas, and `offset` where the canvas's origin lies on the wall's canvas for a
    /// view of `size` (GlowRenderer.Bars).
    public static func barGlow(slot: CGRect, picture: CGRect, in size: CGSize)
        -> (canvas: CGSize, wash: CGRect, spill: CGRect, tile: CGRect, sides: Set<Side>, slotOnCanvas: CGRect, offset: CGPoint)? {
        let local = picture.offsetBy(dx: -slot.minX, dy: -slot.minY)
        var sides: Set<Side> = []
        if local.minY > 1 { sides.insert(.top) }
        if slot.height - local.maxY > 1 { sides.insert(.bottom) }
        if local.minX > 1 { sides.insert(.left) }
        if slot.width - local.maxX > 1 { sides.insert(.right) }
        guard !sides.isEmpty else { return nil }
        let r = rects(for: local, in: slot.size)
        let mine = onCanvas(CGRect(origin: .zero, size: slot.size), in: slot.size), wall = onCanvas(slot, in: size)
        return (canvas(for: slot.size), r.wash, r.spill, onCanvas(local, in: slot.size), sides, mine,
                CGPoint(x: wall.minX - mine.minX, y: wall.minY - mine.minY))
    }

    /// For the edge glow: the sides of each tile that face an empty strip, and only the tiles with
    /// one. A side faces a strip when the band from it out to the view's edge, along the side's
    /// length, is deeper than a point and holds no other tile; a side against another tile, or
    /// against the view's edge, gives no light, so no glow passes through or behind a tile.
    public static func edges(_ placed: [(slot: Int, frame: CGRect)], in size: CGSize) -> [(slot: Int, frame: CGRect, sides: Set<Side>)] {
        placed.compactMap { p in
            let f = p.frame
            let bands: [(Side, CGRect)] = [
                (.top, CGRect(x: f.minX, y: 0, width: f.width, height: f.minY)),
                (.bottom, CGRect(x: f.minX, y: f.maxY, width: f.width, height: size.height - f.maxY)),
                (.left, CGRect(x: 0, y: f.minY, width: f.minX, height: f.height)),
                (.right, CGRect(x: f.maxX, y: f.minY, width: size.width - f.maxX, height: f.height)),
            ]
            let sides = Set(bands.filter { _, band in
                min(band.width, band.height) > 1
                    // a tile that only touches the band's border doesn't block it
                    && !placed.contains { $0.slot != p.slot && $0.frame.insetBy(dx: 0.5, dy: 0.5).intersects(band) }
            }.map(\.0))
            return sides.isEmpty ? nil : (p.slot, f, sides)
        }
    }
}
