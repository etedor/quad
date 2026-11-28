import QuadlinkCore
import SwiftUI

/// The View menu: layouts, swaps and which slot is heard. Every control on
/// the wall has its command here, as the HIG asks.
struct QuadlinkCommands: Commands {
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
                    // a submenu's label shows no subtitle, so the category goes in parentheses
                    let e = WallState.entry(for: slot, in: client.state)
                    Menu {
                        SwapItems(client: client, slot: slot)
                    } label: {
                        Label(e.inline, systemImage: "\(slot).circle.fill")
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
