import AppKit
import SwiftUI

/// AppKit's glass as a background: a capsule, or a rounded rect with `radius`.
// SwiftUI glass over AVPlayerLayer video recomposites every frame and makes open menus flicker;
// NSGlassEffectView doesn't, so no view here uses SwiftUI's glassEffect
struct AppKitGlass: NSViewRepresentable {
    var radius: CGFloat?

    func makeNSView(context _: Context) -> RoundGlass { RoundGlass() }
    func updateNSView(_ v: RoundGlass, context _: Context) { v.radius = radius }
}

final class RoundGlass: NSGlassEffectView {
    var radius: CGFloat? { didSet { needsLayout = true } }

    override func layout() {
        super.layout()
        cornerRadius = radius ?? bounds.height / 2
    }
}
