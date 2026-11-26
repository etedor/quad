import QuadlinkCore
import SwiftUI

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let tiles: [TileModel]
    @State private var feed = GlowFeed()
    @State private var row: BarRow?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                GlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        PlayerLayerView(player: tiles[slot - 1].player)
                            .overlay(alignment: .topTrailing) {
                                TileNumber(model: model, slot: slot)
                                    .padding()
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .overlay(alignment: .bottom) {
            ControlBar(model: model, row: $row)
                .padding(.bottom, 12)
        }
        .tint(.quadlinkPurple)
        // Escape backs out of an open row
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onExitCommand {
            if row != nil { withAnimation(ControlBar.rowAnimation(reduceMotion: reduceMotion)) { row = nil } }
        }
        .onAppear { focused = true }
        .ignoresSafeArea()
        .background(WindowChrome())
        .onChange(of: model.placements.map(\.slot), initial: true) { sync() }
        .onChange(of: model.heard, initial: true) { sync() }
        .onChange(of: model.size) { sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
        }
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.heard == t.slot)
        }
        feed.size = model.size
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame) }
    }
}
