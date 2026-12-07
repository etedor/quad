import QuadCore
import SwiftUI

/// The ambient glow behind the tiles, redrawn whenever a lit tile has a new frame.
struct GlowView: NSViewRepresentable {
    let feed: GlowFeed

    func makeNSView(context _: Context) -> GlowNSView {
        let view = GlowNSView(feed: feed)
        feed.relayout = { [weak view] in view?.relayout() }
        return view
    }
    func updateNSView(_ view: GlowNSView, context _: Context) { view.relayout() }
}

final class GlowNSView: NSView {
    private var glow: GlowLayers!
    private var link: CADisplayLink?

    init(feed: GlowFeed) {
        super.init(frame: .zero)
        wantsLayer = true
        glow = GlowLayers(feed: feed, host: layer!, flipped: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    // a view's display link follows the screen its window is on, so it starts once there is one
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    override func layout() {
        super.layout()
        relayout()
    }

    func relayout() { glow.layout() }

    @objc private func tick(_ l: CADisplayLink) { glow.tick(target: l.targetTimestamp, period: l.targetTimestamp - l.timestamp) }

    /// Shows the wall's glow, and each cropped tile's own glow over it in its bars.
    func show(wall: IOSurface, own: [(slot: Int, bars: [CGRect], glow: IOSurface)]) { glow.show(wall: wall, own: own) }
}
