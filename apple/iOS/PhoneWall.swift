import QuadCore
import SwiftUI

/// The tiles in the chosen layout for the whole screen, with the glow behind them: video may run
/// under the Dynamic Island and the rounded corners, while the labels and the bar stay in the
/// safe area. A tap shows the labels and the bar; they fade after 3 s. A tap on a label opens its
/// tile's menu.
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
    @State private var insets = EdgeInsets()
    @Environment(\.scenePhase) private var phase

    private static let idleHide = 3.0

    var body: some View {
        GeometryReader { geo in
            let i = insets
            let safe = CGRect(x: i.leading, y: i.top, width: geo.size.width - i.leading - i.trailing,
                              height: geo.size.height - i.top - i.bottom)
            ZStack {
                // a tap anywhere but a label or the bar lands here, through the tiles and glow
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { reveal() }
                    .accessibilityIdentifier("wall")
                    // UI tests check the labels and the bar against the safe area
                    .accessibilityValue("\(Int(safe.minX)) \(Int(safe.minY)) \(Int(safe.width)) \(Int(safe.height))")
                // the glow lies under all tiles, so no tile's light falls on another tile; it
                // reaches the screen's edges
                GlowView(feed: feed)
                    .allowsHitTesting(false)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        // taps pass through the video to the layer under the tiles
                        VideoView(player: tiles[slot - 1].player)
                            .allowsHitTesting(false)
                            .overlay(alignment: .topLeading) {
                                TileMenu(model: model, tile: slot, state: client.state, send: client.send)
                                    .padding(labelInsets(slot, safe: safe))
                                    .opacity(controlsVisible ? 1 : 0)
                                    // a faded label opens no menu; the tap shows the controls
                                    .allowsHitTesting(controlsVisible)
                                    .accessibilityIdentifier("label-\(slot)")
                            }
                            // UI tests compare the video's frame with the tile's
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("tile-\(slot)")
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        // the tiles use the whole screen; the bar, outside this, keeps to the safe area
        .ignoresSafeArea()
        // inside, the safe area's insets read as zero; this sibling keeps the safe area, so its
        // insets are the screen's
        .background {
            Color.clear.onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets = $0 }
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

    /// A label's padding in its tile: 8 pt from the tile's corner, or from the safe area's edge
    /// where the tile runs past it, and no wider than the safe area.
    private func labelInsets(_ slot: Int, safe: CGRect) -> EdgeInsets {
        guard let f = model.placements.first(where: { $0.slot == slot })?.frame else { return EdgeInsets(top: 8, leading: 8, bottom: 0, trailing: 0) }
        return EdgeInsets(top: max(8, safe.minY - f.minY + 8), leading: max(8, safe.minX - f.minX + 8),
                          bottom: 0, trailing: max(0, f.maxX - safe.maxX))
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
