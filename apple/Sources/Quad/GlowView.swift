import QuadCore
import SwiftUI

/// What the glow draws from: the lit tiles and the view's size, kept current by WallView.
final class GlowFeed {
    /// Which glow draws: the current wash and spill, or the edge glow on trial in the playground.
    enum Style { case wash, edges }
    static var style = Style.wash
    /// The edge glow's look, which the playground's tuning panel changes live.
    static var tuning = EdgeGlowRenderer.Tuning()

    var lit: [(tile: TileModel, frame: CGRect)] = []
    /// The tiles with a side that faces an empty strip, for the edge glow.
    var edges: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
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
    private lazy var edgeRenderer: EdgeGlowRenderer? = EdgeGlowRenderer(tuning: GlowFeed.tuning)
    private var link: CADisplayLink?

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
        glowLayer.isHidden = feed.lit.isEmpty && feed.edges.isEmpty
        CATransaction.commit()
    }

    /// Redraws the glow when any lit tile has a new frame.
    @objc private func tick() {
        if GlowFeed.style == .edges { return tickEdges() }
        guard !feed.lit.isEmpty, let renderer else { return }
        var fresh = false
        for (t, _) in feed.lit {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        let size = feed.size
        let items = feed.lit.compactMap { t, f -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let r = GlowGeometry.rects(for: f, in: size)
            return GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill)
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }

    private func tickEdges() {
        guard !feed.edges.isEmpty, let edgeRenderer else {
            glowLayer.contents = nil
            return
        }
        var fresh = false
        for (t, _, _) in feed.edges {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        if edgeRenderer.tuning != GlowFeed.tuning { edgeRenderer.tuning = GlowFeed.tuning }
        let size = feed.size
        let items = feed.edges.compactMap { t, f, sides -> EdgeGlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            return EdgeGlowRenderer.Item(frame: frame, tile: GlowGeometry.onCanvas(f, in: size), sides: sides)
        }
        edgeRenderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }
}
