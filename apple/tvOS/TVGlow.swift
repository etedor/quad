import QuadCore
import SwiftUI
import UIKit

/// What the glow draws from: the lit tiles and the view's size, kept current by TVWall.
final class TVGlowFeed {
    /// Each lit tile, and its sides that face a strip.
    var lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
    var size: CGSize = .zero
    // SwiftUI doesn't observe the feed, so a change reaches the glow through its view directly
    weak var view: TVGlowUIView?
}

/// The ambient glow behind the tiles, the tvOS counterpart of the Mac's GlowView.
struct TVGlowView: UIViewRepresentable {
    let feed: TVGlowFeed

    func makeUIView(context _: Context) -> TVGlowUIView {
        let view = TVGlowUIView(feed: feed)
        feed.view = view
        return view
    }

    func updateUIView(_ view: TVGlowUIView, context _: Context) { view.relayout() }
}

final class TVGlowUIView: UIView {
    private let feed: TVGlowFeed
    // GlowRenderer hands back an IOSurface, which a plain layer shows as its contents
    private let glowLayer = CALayer()
    private lazy var renderer: GlowRenderer? = GlowRenderer(
        washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
        spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
    )
    private var link: CADisplayLink?
    private var probes: [Int: GlowProbe] = [:]

    init(feed: TVGlowFeed) {
        self.feed = feed
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        glowLayer.contentsGravity = .resize
        layer.addSublayer(glowLayer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func removeFromSuperview() {
        link?.invalidate()
        link = nil
        super.removeFromSuperview()
    }

    /// Stops or resumes the redraws, with the tiles.
    func setPaused(_ paused: Bool) { link?.isPaused = paused }

    override func layoutSubviews() {
        super.layoutSubviews()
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
        let items = feed.lit.compactMap { t, f, sides -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let r = GlowGeometry.rects(for: f, in: size)
            let probe = probes[t.slot] ?? GlowProbe()
            probes[t.slot] = probe
            probe.update(frame)
            return GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill,
                                     tile: GlowGeometry.onCanvas(f, in: size), sides: sides, active: probe.active)
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }
}
