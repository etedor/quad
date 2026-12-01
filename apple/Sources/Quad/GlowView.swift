import QuadCore
import SwiftUI

/// The defaults key for View > Crop Black Bars: each stream's own bars cut out of its tile, so
/// the glow fills them. On unless turned off.
let cropBarsKey = "cropBars"
/// The defaults key for how much of the glow shows in cropped bars (CroppedVideo).
let barGlowKey = "barGlow"

/// What the glow draws from: the lit tiles and the view's size, kept current by WallView.
final class GlowFeed {
    /// Each lit tile, and its sides that face a strip.
    var lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
    /// With bars cropped, every shown tile and its slot; which of them give light follows their
    /// active areas, so the glow works it out each frame.
    var shown: [(tile: TileModel, frame: CGRect)] = []
    var cropBars = false
    let areas = ActiveAreas()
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
    /// Each cropped tile's own glow, by slot, masked to its bars at the screen's resolution: the
    /// canvas is 10 pt a pixel, so a switch on it would blur the slot's edge.
    private var barLayers: [Int: (glow: CALayer, mask: CAShapeLayer)] = [:]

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
        if lit.isEmpty, !barLayers.isEmpty {
            barLayers.values.forEach { $0.glow.removeFromSuperlayer() }
            barLayers = [:]
        }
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
        var items: [GlowRenderer.Item] = []
        // a cropped tile's bars show its own glow, the wall's less its neighbours'
        var own: [Int: (slot: Int, bars: [CGRect])] = [:]
        for (t, f, sides, slot) in lit {
            guard let frame = t.lastFrame else { continue }
            let r = GlowGeometry.rects(for: f, in: size)
            if let s = slot?.0, f != s { own[items.count] = (t.slot, GlowGeometry.bars(slot: s, picture: f)) }
            items.append(GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill,
                                           tile: GlowGeometry.onCanvas(f, in: size), sides: sides,
                                           active: feed.areas.current(t.slot, at: now),
                                           slot: slot.map { (GlowGeometry.onCanvas($0.0, in: size), $0.1) }))
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size), own: Array(own.keys)) { [weak self] surface, mine in
            self?.show(wall: surface, own: own.compactMap { i, o in mine[i].map { (o.slot, o.bars, $0) } })
        }
    }

    /// Shows the wall's glow, and each cropped tile's own glow over it in its bars.
    func show(wall surface: IOSurface, own: [(slot: Int, bars: [CGRect], glow: IOSurface)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.contents = surface
        for o in own { showBars(slot: o.slot, bars: o.bars, glow: o.glow) }
        let shown = Set(own.map(\.slot))
        for slot in barLayers.keys where !shown.contains(slot) {
            barLayers[slot]?.glow.removeFromSuperlayer()
            barLayers[slot] = nil
        }
        CATransaction.commit()
    }

    /// Shows a tile's own glow over the wall's, framed as the wall's and masked to its bars.
    private func showBars(slot: Int, bars: [CGRect], glow surface: IOSurface) {
        let layers = barLayers[slot] ?? {
            let glow = CALayer(), mask = CAShapeLayer()
            glow.contentsGravity = .resize
            // the own glow is translucent: over black, as the window is, it replaces the wall's
            // glow in the bars rather than adding to it, neighbours' light and all
            glow.backgroundColor = CGColor(gray: 0, alpha: 1)
            glow.mask = mask
            layer?.addSublayer(glow)
            barLayers[slot] = (glow, mask)
            return (glow, mask)
        }()
        let m = GlowGeometry.margin
        layers.glow.frame = bounds.insetBy(dx: -m, dy: -m)
        layers.glow.contents = surface
        layers.mask.frame = layers.glow.bounds
        // the bars are in top-left points; the layer's y runs up from its bottom, a margin below
        // the view's
        let path = CGMutablePath()
        for b in bars {
            path.addRect(CGRect(x: b.minX + m, y: bounds.height - b.maxY + m, width: b.width, height: b.height))
        }
        layers.mask.path = path
    }
}
