import QuadlinkCore
import SwiftUI

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let tiles: [TileModel]

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { slot in
                    PlayerLayerView(player: tiles[slot - 1].player)
                        .layoutValue(key: SlotKey.self, value: slot)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .ignoresSafeArea()
        .background(WindowChrome())
        .onChange(of: model.placements.map(\.slot), initial: true) { sync() }
        .onChange(of: model.heard, initial: true) { sync() }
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
    }
}
