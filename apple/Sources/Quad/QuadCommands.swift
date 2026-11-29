import QuadCore
import SwiftUI

/// The View menu: layouts, swaps and which slot is heard. Every control on
/// the wall has its command here, as the HIG asks.
struct QuadCommands: Commands {
    @Bindable var model: WallModel
    let client: WallClient

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Menu("Layouts") {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Toggle(isOn: Binding(get: { model.index == i }, set: { if $0 { model.choose(index: i) } })) {
                        Label { Text(WallModel.title(l)) } icon: { Image(nsImage: LayoutThumbnail.image(l)) }
                    }
                }
            }
            Menu("Swap") {
                ForEach(model.placements.map(\.slot), id: \.self) { slot in
                    let e = WallState.entry(for: slot, in: client.state)
                    Menu {
                        SwapItems(client: client, slot: slot)
                    } label: {
                        Label(e.title, systemImage: "\(slot).circle.fill")
                        if let sub = e.subtitle { Text(sub) }
                    }
                }
            }
            Divider()
            Menu("Audio") {
                ForEach(WallModel.slots, id: \.self) { s in
                    Toggle("Tile \(s)", isOn: Binding(get: { model.audible == s }, set: { _ in model.chooseAudio(s) }))
                }
                Divider()
                Toggle("Mute", isOn: Binding(get: { model.audible == nil }, set: { _ in model.toggleMute() }))
            }
            Divider()
        }
    }
}

/// The other three slots, in slot order, each swapping its stream with `slot`'s on the server.
struct SwapItems: View {
    let client: WallClient
    let slot: Int

    var body: some View {
        ForEach(WallState.swapEntries(for: slot, in: client.state), id: \.tile) { e in
            Button {
                client.swap(slot, e.tile)
            } label: {
                Label(e.title, systemImage: "\(e.tile).circle.fill")
                if let sub = e.subtitle { Text(sub) }
            }
        }
    }
}
