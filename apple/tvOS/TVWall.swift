import AVFoundation
import QuadCore
import SwiftUI

/// The tiles in the chosen layout, video only, and a bar of Layouts, one menu per tile, Speaker
/// and Server. Any remote input shows the bar and the tile labels; they fade after 3 s without
/// input, unless a menu is open.
struct TVWall: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    let address: ServerAddress
    let browser: ServerBrowser
    @State private var settingsShown = false
    @State private var feed = TVGlowFeed()
    @Environment(\.scenePhase) private var phase

    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// The bar item with focus: 0 Layouts, 1-4 the tiles, 5 Speaker, 6 Server.
    @FocusState private var barItem: Int?
    @State private var lastBarItem = 1
    // while the bar is hidden the wall itself holds focus, so a click or swipe reaches it
    @FocusState private var wallFocused: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                TVGlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { n in
                        TVTile(
                            player: tiles[n - 1].player, entry: WallState.entry(for: n, in: client.state),
                            heard: model.audible == n, labelShown: controlsVisible
                        )
                        .layoutValue(key: SlotKey.self, value: n)
                    }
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
        .focusable(!controlsVisible)
        .focused($wallFocused)
        .onTapGesture { reveal() }
        .overlay {
            GeometryReader { g in
                bar
                    .position(x: g.size.width / 2, y: barCentre(height: g.size.height))
                    .opacity(controlsVisible ? 1 : 0)
                    .disabled(!controlsVisible)
            }
            .ignoresSafeArea()
        }
        .onPlayPauseCommand {
            model.toggleMute()
            reveal()
        }
        .onMoveCommand { _ in reveal() }
        .onChange(of: barItem) { _, item in
            if let item { lastBarItem = item }
            // only a move within the shown bar is the viewer's; focus that the system settles on
            // while the bar hides isn't
            if controlsVisible { reveal() }
        }
        .onAppear {
            client.start()
            reveal()
        }
        // every tile's slot and frame: a new layout can keep the same slots
        .onChange(of: model.placements.map { [Double($0.slot), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }, initial: true) { sync() }
        .onChange(of: model.audible) { sync() }
        // tvOS pauses the players on the Home screen and resumes the app where it was, minutes
        // behind the live edge; stopping them there and starting fresh items on return keeps
        // every tile live
        .onChange(of: phase) { _, p in
            switch p {
            case .background:
                tiles.forEach { $0.setShown(false) }
                feed.view?.setPaused(true)
            case .active:
                sync()
                feed.view?.setPaused(false)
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

    private var bar: some View {
        HStack(spacing: 24) {
            // a menu item must be a plain Text or Label; a Toggle gives the chosen layout the
            // menu's own checkmark
            Menu {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Toggle(WallModel.title(l), isOn: Binding(get: { model.index == i }, set: { if $0 { model.choose(index: i) } }))
                }
            } label: {
                Label("Layouts", systemImage: "rectangle.split.2x2")
            }
            // tvOS builds a menu's items once, at its first draw, when there are no layouts yet;
            // a new identity for each list of layouts rebuilds it
            .id(model.layouts.map(\.sig))
            .focused($barItem, equals: 0)
            ForEach(WallModel.slots, id: \.self) { n in
                tileMenu(n).focused($barItem, equals: n)
            }
            let mute = model.muteItem
            Button { model.toggleMute() } label: {
                Label { Text(mute.title) } icon: { SpeakerSymbol(symbol: mute.symbol) }
            }
            .focused($barItem, equals: 5)
            Button { settingsShown = true } label: { Label("Server", systemImage: "server.rack") }
                .focused($barItem, equals: 6)
        }
        .labelStyle(.iconOnly)
    }

    /// A tile's menu: its stream, Listen or Mute, Lock or Unlock, and Swap with More inside.
    private func tileMenu(_ n: Int) -> some View {
        let me = WallState.entry(for: n, in: client.state)
        let audio = model.audioItem(for: n)
        let lock = WallState.lockItem(for: n, in: client.state)
        return Menu {
            Section(me.subtitle.map { "\(me.title) · \($0)" } ?? me.title) {
                Button { model.chooseAudio(n) } label: { Label(audio.title, systemImage: audio.symbol) }
                Button { lock.action.map(client.send) } label: { Label(lock.title, systemImage: lock.symbol) }
                    .disabled(lock.action == nil)
                Menu {
                    SwapItems(slot: n, state: client.state, send: client.send)
                } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                }
            }
        } label: {
            Label("Tile \(n)", systemImage: "\(n).circle.fill")
        }
    }

    /// The bar's one place in every layout: centred in the empty strip under the tiles of
    /// "1 large, 3 small", so in that layout it covers no video. Without that layout, it sits
    /// near the bottom.
    private func barCentre(height: CGFloat) -> CGFloat {
        guard let l = model.layouts.first(where: { $0.count == 4 && $0.large == 1 }),
              let bottom = l.streams.map({ $0.y + $0.h }).max(), bottom < height else { return height - 100 }
        return (bottom + height) / 2
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.audible == t.slot)
        }
        feed.size = model.size
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame) }
        feed.view?.relayout()
    }

    /// Shows the bar and labels, gives the bar focus, and restarts the countdown to hiding them.
    private func reveal() {
        if !controlsVisible {
            setControls(true)
            // the bar becomes focusable in this update, so focus moves to it in the next
            DispatchQueue.main.async { barItem = lastBarItem }
        }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            // with no bar item focused, a menu or the settings sheet is open
            guard !Task.isCancelled, barItem != nil, !settingsShown else { return }
            setControls(false)
            DispatchQueue.main.async { wallFocused = true }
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
