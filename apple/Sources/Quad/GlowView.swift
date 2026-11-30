import QuadCore
import SwiftUI

/// The defaults key for View > Crop Black Bars: each stream's own bars cut out of its tile, so
/// the glow fills them. On unless turned off.
let cropBarsKey = "cropBars"

/// What the glow draws from: the lit tiles and the view's size, kept current by WallView.
final class GlowFeed {
    /// Each lit tile, and its sides that face a strip.
    var lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
    /// With bars cropped, every shown tile and its slot; which of them give light follows their
    /// active areas, so the glow works it out each frame.
    var shown: [(tile: TileModel, frame: CGRect)] = []
    var cropBars = false
    let areas = ActiveAreas()
    /// Each cropped tile's own glow for its bars, by slot; CroppedVideo shows it.
    var barGlows: [Int: BarGlowNSView] = [:]
    var size: CGSize = .zero
    // SwiftUI doesn't observe the feed, so a change reaches the glow through its view directly
    weak var view: GlowNSView?
}

/// The ambient glow behind the tiles, redrawn whenever a lit tile has a new frame.
struct GlowView: NSViewRepresentable {
    let feed: GlowFeed

    func makeNSView(context _: Context) -> GlowNSView {
        let view = GlowNSView(feed: feed)
        feed.view = view
        return view
    }
    func updateNSView(_ view: GlowNSView, context _: Context) { view.relayout() }
}

final class GlowNSView: NSView {
    private let feed: GlowFeed
    private let glowLayer = CALayer()
    private lazy var renderer: GlowRenderer? = GlowRenderer(
        washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
        spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
    )
    private var link: CADisplayLink?
    // one per cropped tile: a renderer skips a frame while its last one is on the GPU
    private var barRenderers: [Int: GlowRenderer] = [:]

    init(feed: GlowFeed) {
        self.feed = feed
        super.init(frame: .zero)
        wantsLayer = true
        glowLayer.contentsGravity = .resize
        layer?.addSublayer(glowLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    // a view's display link follows the screen its window is on, so it starts once there is one
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func layout() {
        super.layout()
        relayout()
    }

    func relayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let m = GlowGeometry.margin
        glowLayer.frame = bounds.insetBy(dx: -m, dy: -m)
        glowLayer.isHidden = feed.lit.isEmpty && !feed.cropBars
        CATransaction.commit()
    }

    /// What gives light this frame: each tile with its picture's frame, the sides it lights, and,
    /// with bars cropped, its slot and the slot's sides that face a strip.
    private func emitters() -> [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>, slot: (CGRect, Set<GlowGeometry.Side>)?)] {
        guard feed.cropBars else { return feed.lit.map { ($0.tile, $0.frame, $0.sides, nil) } }
        let now = Date()
        let tiles = Dictionary(uniqueKeysWithValues: feed.shown.map { ($0.tile.slot, $0.tile) })
        let placed = feed.shown.map { (slot: $0.tile.slot, frame: $0.frame, active: feed.areas.current($0.tile.slot, at: now)) }
        return GlowGeometry.emitters(placed, in: feed.size).compactMap { e in
            tiles[e.slot].map { ($0, e.picture, e.sides, (e.frame, e.slotSides)) }
        }
    }

    /// Redraws the glow when any lit tile has a new frame.
    @objc private func tick() {
        let lit = emitters()
        glowLayer.isHidden = lit.isEmpty
        guard !lit.isEmpty, let renderer else { return }
        var fresh = false
        for (t, _, _, _) in lit {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        let size = feed.size
        let now = Date()
        let items = lit.compactMap { t, f, sides, slot -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let r = GlowGeometry.rects(for: f, in: size)
            return GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill,
                                     tile: GlowGeometry.onCanvas(f, in: size), sides: sides,
                                     active: feed.areas.current(t.slot, at: now),
                                     slot: slot.map { (GlowGeometry.onCanvas($0.0, in: size), $0.1) })
        }
        let crop = feed.cropBars
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
            // the bars fade into the wall's glow at the strips, so they draw from this frame's
            if crop { self?.renderBarGlows(lit, wall: surface, size: size, at: now) }
        }
    }

    /// Each cropped tile's bars glow with its own picture alone, so no neighbour's light shows
    /// there; the shared canvas behind lights only the strips outside the tiles.
    private func renderBarGlows(
        _ lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>, slot: (CGRect, Set<GlowGeometry.Side>)?)],
        wall: IOSurface, size: CGSize, at now: Date
    ) {
        for (t, picture, _, slot) in lit {
            guard let (slotFrame, strips) = slot, let frame = t.lastFrame, let view = feed.barGlows[t.slot],
                  let g = GlowGeometry.barGlow(slot: slotFrame, picture: picture, in: size) else { continue }
            if barRenderers[t.slot] == nil {
                barRenderers[t.slot] = GlowRenderer(
                    washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                    spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
                )
            }
            let item = GlowRenderer.Item(frame: frame, wash: g.wash, spill: g.spill, tile: g.tile, sides: g.sides,
                                         active: feed.areas.current(t.slot, at: now))
            let bars = GlowRenderer.Bars(wall: wall, offset: g.offset, slot: g.slotOnCanvas, strips: strips,
                                         band: CroppedVideo.barBand * GlowGeometry.pxPerPt, dim: CroppedVideo.barGlow)
            barRenderers[t.slot]?.render([item], size: g.canvas, bars: bars) { [weak view] in view?.show($0) }
        }
    }
}

/// A cropped tile's own glow, for its bars: the canvas reaches a margin past the slot for the
/// blur, and the view clips it to the slot.
struct BarGlowView: NSViewRepresentable {
    let feed: GlowFeed
    let slot: Int

    func makeNSView(context _: Context) -> BarGlowNSView {
        let view = BarGlowNSView()
        feed.barGlows[slot] = view
        return view
    }

    func updateNSView(_ view: BarGlowNSView, context _: Context) { feed.barGlows[slot] = view }

    static func dismantleNSView(_ view: BarGlowNSView, coordinator _: ()) {
        view.layer?.contents = nil
    }
}

final class BarGlowNSView: NSView {
    private let glowLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        glowLayer.contentsGravity = .resize
        layer?.addSublayer(glowLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let m = GlowGeometry.margin
        glowLayer.frame = bounds.insetBy(dx: -m, dy: -m)
        CATransaction.commit()
    }

    func show(_ surface: IOSurface) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.contents = surface
        CATransaction.commit()
    }
}
