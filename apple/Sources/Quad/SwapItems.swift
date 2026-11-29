import QuadCore
import SwiftUI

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
