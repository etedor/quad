import AVFoundation
import SwiftUI

/// A tile's video: the player's own layer, which AVFoundation hands to the display hardware.
/// SwiftUI's VideoPlayer would add playback controls.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context _: Context) -> PlayerNSView { PlayerNSView(player: player) }

    func updateNSView(_ view: PlayerNSView, context _: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerNSView: NSView {
    let playerLayer = AVPlayerLayer()

    init(player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        // a layer set before wantsLayer makes the view host it, so the player's layer is the view's
        layer = playerLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}
