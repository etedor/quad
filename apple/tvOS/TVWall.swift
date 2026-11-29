import AVFoundation
import QuadCore
import SwiftUI

/// The four tiles in a 2x2 grid, full screen. Focus moves between tiles; a long press on Select
/// opens a tile's menu, and Play/Pause mutes or unmutes.
struct TVWall: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    let address: ServerAddress
    let browser: ServerBrowser
    @State private var settingsShown = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow { tile(1); tile(2) }
            GridRow { tile(3); tile(4) }
        }
        .background(.black)
        .ignoresSafeArea()
        .onPlayPauseCommand { model.toggleMute() }
        .onAppear {
            client.start()
            tiles.forEach { $0.setShown(true) }
            sync()
        }
        .onChange(of: model.audible) { sync() }
        // tvOS pauses the players on the Home screen and resumes the app where it was, minutes
        // behind the live edge; stopping them there and starting fresh items on return keeps
        // every tile live
        .onChange(of: phase) { _, p in
            switch p {
            case .background: tiles.forEach { $0.setShown(false) }
            case .active: tiles.forEach { $0.setShown(true) }
            default: break
            }
        }
        .alert(
            "The wall did not change",
            isPresented: Binding(get: { client.actionError != nil }, set: { if !$0 { client.actionError = nil } })
        ) {} message: {
            Text(client.actionError ?? "")
        }
        .sheet(isPresented: $settingsShown) {
            TVServerSettings(address: address, browser: browser)
        }
    }

    private func tile(_ n: Int) -> some View {
        TVTile(player: tiles[n - 1].player, entry: WallState.entry(for: n, in: client.state), heard: model.audible == n)
            .contextMenu {
                let audio = model.audioItem(for: n)
                let lock = WallState.lockItem(for: n, in: client.state)
                Button { model.chooseAudio(n) } label: { Label(audio.title, systemImage: audio.symbol) }
                Button { lock.action.map(client.send) } label: { Label(lock.title, systemImage: lock.symbol) }
                    .disabled(lock.action == nil)
                Menu {
                    SwapItems(slot: n, state: client.state, send: client.send)
                } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                }
                Divider()
                Button { settingsShown = true } label: { Label("Server…", systemImage: "server.rack") }
            }
    }

    private func sync() {
        for t in tiles { t.setAudible(model.audible == t.slot) }
    }
}

/// One tile: its video and its label, focusable with the system's highlight.
struct TVTile: View {
    let player: AVPlayer
    let entry: WallState.SwapEntry
    let heard: Bool

    var body: some View {
        VideoView(player: player)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                TVTileLabel(entry: entry, heard: heard).padding(24)
            }
            .focusable()
            .hoverEffect(.highlight)
    }
}

/// A tile's number, streamer and category, and a speaker mark on the tile heard.
struct TVTileLabel: View {
    let entry: WallState.SwapEntry
    let heard: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "\(entry.tile).circle.fill")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text(entry.title).fontWeight(.semibold)
                    if heard { Image(systemName: "speaker.wave.2.fill") }
                }
                if let sub = entry.subtitle {
                    Text(sub).foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// The player's own layer, which hands frames to the display hardware.
struct VideoView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context _: Context) -> PlayerUIView { PlayerUIView(player: player) }
    func updateUIView(_ view: PlayerUIView, context _: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

final class PlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    init(player: AVPlayer) {
        super.init(frame: .zero)
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        backgroundColor = .black
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }
}
