import QuadCore
import SwiftUI

/// What the glow draws from: the lit tiles and the view's size, kept current by WallView.
final class GlowFeed {
    /// Each lit tile, and its sides that face a strip.
    var lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
    var size: CGSize = .zero
    // SwiftUI doesn't observe the feed, so a change reaches the glow through its view directly
    weak var view: GlowNSView?
}

/// The glow's trial options; the playground's Glow menu sets them, and the app keeps the defaults.
enum GlowSettings {
    static var options = GlowRenderer.Options()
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
    private var probes: [Int: GlowProbe] = [:]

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
        glowLayer.isHidden = feed.lit.isEmpty
        CATransaction.commit()
    }

    /// Redraws the glow when any lit tile has a new frame.
    @objc private func tick() {
        guard !feed.lit.isEmpty, let renderer else { return }
        var fresh = false
        for (t, _, _) in feed.lit {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        let size = feed.size
        let options = GlowSettings.options
        renderer.options = options
        let probing = options.activeArea || options.brightColour
        let items = feed.lit.compactMap { t, f, sides -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let r = GlowGeometry.rects(for: f, in: size)
            var probe: GlowProbe?
            if probing {
                probe = probes[t.slot] ?? GlowProbe()
                probes[t.slot] = probe
                probe?.update(frame)
            }
            return GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill,
                                     tile: GlowGeometry.onCanvas(f, in: size), sides: sides,
                                     active: probe?.active ?? CGRect(x: 0, y: 0, width: 1, height: 1),
                                     meanL: probe?.meanL)
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }
}
