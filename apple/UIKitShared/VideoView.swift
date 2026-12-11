import AVKit
import QuadCore
import SwiftUI

/// A tile's video, following the tile's player when the watchdog rebuilds it: the player is read
/// in this body, so SwiftUI tracks it here.
struct TileVideoView: View {
    let tile: TileModel

    var body: some View { VideoView(player: tile.player) }
}

/// A tile's video in AVKit's own player view controller, with no controls, so the remote's
/// presses and the screen's taps go to the wall rather than to a transport bar. SwiftUI's
/// VideoPlayer shows controls.
struct VideoView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context _: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context _: Context) {
        if vc.player !== player { vc.player = player }
    }
}
