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

/// The other three slots, in slot order, each swapping its stream with `slot`'s, then More with
/// the candidates to place in `slot`.
struct SwapItems: View {
    let slot: Int
    let state: WallState?
    let send: (WallState.Action) -> Void

    var body: some View {
        let candidates = state?.candidates ?? []
        ForEach(WallState.swapEntries(for: slot, in: state), id: \.tile) { e in
            Button {
                send(.swap(tile: slot, with: e.tile))
            } label: {
                Label(e.title, systemImage: "\(e.tile).circle.fill")
                if let sub = e.subtitle { Text(sub) }
            }
        }
        Divider()
        Menu("More") {
            ForEach(candidates, id: \.channel) { c in
                Button { send(.place(channel: c.channel, tile: slot)) } label: {
                    Text(c.displayName)
                    if let sub = c.category { Text(sub) }
                }
            }
        }
        .disabled(candidates.isEmpty)
    }
}
