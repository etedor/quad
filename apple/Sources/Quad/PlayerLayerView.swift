import AVKit
import QuadCore
import SwiftUI

/// A tile's video, following the tile's player when the watchdog rebuilds it: the player is read
/// in this body, so SwiftUI tracks it here.
struct TilePlayerView: View {
    let tile: TileModel

    var body: some View { PlayerLayerView(player: tile.player) }
}

/// A tile's video in AVKit's own player view, with no controls. SwiftUI's VideoPlayer has no way
/// to hide its playback controls on macOS.
struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context _: Context) -> AVPlayerView {
        let view = PassiveAVPlayerView()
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

/// A player view that takes no clicks, so a tile's label over it gets them however SwiftUI places
/// and clips the view. The wall needs no clicks on the video itself.
final class PassiveAVPlayerView: AVPlayerView {
    override func hitTest(_: NSPoint) -> NSView? { nil }
}
