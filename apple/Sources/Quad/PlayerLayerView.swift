import AVKit
import SwiftUI

/// A tile's video in AVKit's own player view, with no controls. SwiftUI's VideoPlayer has no way
/// to hide its playback controls on macOS.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context _: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        // four tiles mustn't fight over the system's Now Playing
        view.updatesNowPlayingInfoCenter = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context _: Context) {
        if view.player !== player { view.player = player }
    }
}
