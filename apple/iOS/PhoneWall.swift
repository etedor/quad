import QuadCore
import SwiftUI

/// The tiles in the chosen layout for the safe area, with the glow behind them. A tap shows the
/// tiles' labels and the bar; they fade after 3 s. A tap on a label opens its tile's menu.
struct PhoneWall: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    let address: ServerAddress
    let browser: ServerBrowser
    @State private var feed = GlowFeed()
    @State private var settingsShown = false
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase

    private static let idleHide = 3.0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // a tap anywhere but a label or the bar lands here, through the tiles and glow
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { reveal() }
                    .accessibilityIdentifier("wall")
                // the glow lies under all tiles, so no tile's light falls on another tile; it
                // reaches past the safe area, into the space around a notch or the home bar
                GlowView(feed: feed)
                    .allowsHitTesting(false)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        // taps pass through the video to the layer under the tiles
                        VideoView(player: tiles[slot - 1].player)
                            .allowsHitTesting(false)
                            .overlay(alignment: .topLeading) {
                                TileMenu(model: model, tile: slot, state: client.state, send: client.send)
                                    .padding(8)
                                    .opacity(controlsVisible ? 1 : 0)
                                    // a faded label opens no menu; the tap shows the controls
                                    .allowsHitTesting(controlsVisible)
                                    .accessibilityIdentifier("label-\(slot)")
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            // the layout engine fills the safe area, so no tile sits under a notch or the home bar
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .overlay(alignment: .bottom) {
            ControlBar(model: model) { settingsShown = true }
                .padding(.bottom, 8)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        }
        .background(.black)
        .tint(.quadPurple)
        .onAppear {
            client.start()
            reveal()
        }
        // every tile's slot and frame: a new layout can keep the same slots
        .onChange(of: model.placements.map { [Double($0.slot), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }, initial: true) { sync() }
        .onChange(of: model.audible) { sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
        }
        // iOS pauses the players in the background and resumes them minutes behind the live
        // edge; stopping them there and starting fresh items on return keeps every tile live
        .onChange(of: phase) { _, p in
            switch p {
            case .background:
                tiles.forEach { $0.setShown(false) }
                feed.view?.setPaused(true)
                UIApplication.shared.isIdleTimerDisabled = false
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
            ServerSettings(address: address, browser: browser)
        }
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.audible == t.slot)
        }
        // playback alone doesn't keep the screen from locking
        UIApplication.shared.isIdleTimerDisabled = phase == .active && !shown.isEmpty
        feed.size = model.size
        let sides = Dictionary(uniqueKeysWithValues: GlowGeometry.edges(model.placements, in: model.size).map { ($0.slot, $0.sides) })
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame, sides[$0.slot] ?? []) }
        feed.view?.relayout()
    }

    /// Shows the labels and the bar, and restarts the countdown to hiding them.
    private func reveal() {
        withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, !settingsShown else { return }
            withAnimation(.easeOut(duration: 0.4)) { controlsVisible = false }
        }
    }
}
