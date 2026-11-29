import QuadCore
import SwiftUI

/// A tile's label as a menu button: Listen or Mute, Lock or Unlock, and Swap with More inside.
struct TileMenu: View {
    @Bindable var model: WallModel
    let tile: Int
    let state: WallState?
    let send: (WallState.Action) -> Void

    var body: some View {
        let audio = model.audioItem(for: tile)
        let lock = WallState.lockItem(for: tile, in: state)
        Menu {
            Button { model.chooseAudio(tile) } label: { Label(audio.title, systemImage: audio.symbol) }
            Button { lock.action.map(send) } label: { Label(lock.title, systemImage: lock.symbol) }
                .disabled(lock.action == nil)
            Menu {
                SwapItems(slot: tile, state: state, send: send)
            } label: {
                Label("Swap", systemImage: "arrow.left.arrow.right")
            }
        } label: {
            TileLabel(entry: WallState.entry(for: tile, in: state), heard: model.audible == tile)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}
