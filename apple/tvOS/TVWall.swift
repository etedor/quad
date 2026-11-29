import AVFoundation
import QuadCore
import SwiftUI

/// The tiles in the chosen layout, each a button whose click opens its menu, and a bar of
/// Layouts, Speaker and Server. Any remote input shows the bar and the labels; they fade after
/// 3 s without input.
struct TVWall: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    let address: ServerAddress
    let browser: ServerBrowser
    @State private var settingsShown = false
    @Environment(\.scenePhase) private var phase

    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @FocusState private var focusedTile: Int?
    @FocusState private var barFocused: Bool

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { n in
                    tile(n).layoutValue(key: SlotKey.self, value: n)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in
                model.resize(to: size)
                // a television starts on all four tiles, equal, until a layout is chosen
                if !model.hasChoice, let i = model.layouts.firstIndex(where: { $0.count == 4 && $0.large == 4 }) {
                    model.choose(index: i)
                }
            }
        }
        .background(.black)
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            bar
                .padding(.bottom, 40)
                .opacity(controlsVisible ? 1 : 0)
                .disabled(!controlsVisible)
        }
        .onPlayPauseCommand {
            model.toggleMute()
            reveal()
        }
        .onMoveCommand { _ in reveal() }
        .onChange(of: focusedTile) { reveal() }
        .onChange(of: barFocused) { reveal() }
        .onAppear {
            client.start()
            focusedTile = 1
            reveal()
        }
        .onChange(of: model.placements.map(\.slot), initial: true) { sync() }
        .onChange(of: model.audible) { sync() }
        // tvOS pauses the players on the Home screen and resumes the app where it was, minutes
        // behind the live edge; stopping them there and starting fresh items on return keeps
        // every tile live
        .onChange(of: phase) { _, p in
            switch p {
            case .background: tiles.forEach { $0.setShown(false) }
            case .active: sync()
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
        let audio = model.audioItem(for: n)
        let lock = WallState.lockItem(for: n, in: client.state)
        return Menu {
            Button { model.chooseAudio(n) } label: { Label(audio.title, systemImage: audio.symbol) }
            Button { lock.action.map(client.send) } label: { Label(lock.title, systemImage: lock.symbol) }
                .disabled(lock.action == nil)
            Menu {
                SwapItems(slot: n, state: client.state, send: client.send)
            } label: {
                Label("Swap", systemImage: "arrow.left.arrow.right")
            }
        } label: {
            TVTile(
                player: tiles[n - 1].player, entry: WallState.entry(for: n, in: client.state),
                heard: model.audible == n, labelShown: controlsVisible
            )
        }
        .buttonStyle(.card)
        .focused($focusedTile, equals: n)
    }

    private var bar: some View {
        HStack(spacing: 24) {
            Menu {
                Picker("Layouts", selection: Binding(get: { model.index }, set: { model.choose(index: $0) })) {
                    ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                        Text(WallModel.title(l)).tag(i)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Layouts", systemImage: "rectangle.split.2x2")
            }
            let mute = model.muteItem
            Button { model.toggleMute() } label: {
                Label { Text(mute.title) } icon: { SpeakerSymbol(symbol: mute.symbol) }
            }
            Button { settingsShown = true } label: { Label("Server", systemImage: "server.rack") }
        }
        .labelStyle(.iconOnly)
        .focused($barFocused)
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.audible == t.slot)
        }
    }

    /// Shows the bar and labels and restarts the countdown to hiding them. They stay while the bar
    /// has focus.
    private func reveal() {
        setControls(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, !barFocused else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}

/// One tile: its video and its label.
struct TVTile: View {
    let player: AVPlayer
    let entry: WallState.SwapEntry
    let heard: Bool
    let labelShown: Bool

    var body: some View {
        VideoView(player: player)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                TVTileLabel(entry: entry, heard: heard)
                    .padding(24)
                    .opacity(labelShown ? 1 : 0)
            }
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
