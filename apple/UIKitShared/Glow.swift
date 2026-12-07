import QuadCore
import SwiftUI
import UIKit

/// The ambient glow behind the tiles, the UIKit counterpart of the Mac's GlowView, for tvOS and iOS.
struct GlowView: UIViewRepresentable {
    let feed: GlowFeed

    func makeUIView(context _: Context) -> GlowUIView {
        let view = GlowUIView(feed: feed)
        feed.relayout = { [weak view] in view?.setNeedsLayout() }
        feed.pause = { [weak view] in view?.setPaused($0) }
        return view
    }

    func updateUIView(_ view: GlowUIView, context _: Context) { view.setNeedsLayout() }
}

final class GlowUIView: UIView {
    private var glow: GlowLayers!
    private var link: CADisplayLink?

    init(feed: GlowFeed) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        glow = GlowLayers(feed: feed, host: layer, flipped: true)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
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
        glow.layout()
    }

    @objc private func tick(_ l: CADisplayLink) { glow.tick(target: l.targetTimestamp, period: l.targetTimestamp - l.timestamp) }
}
