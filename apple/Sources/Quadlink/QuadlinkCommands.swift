import QuadlinkCore
import SwiftUI

/// The View menu: layouts, swaps, which slots are shown and which one is heard. Every control on
/// the wall has its command here, as the HIG asks.
struct QuadlinkCommands: Commands {
    @Bindable var model: WallModel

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
                    Menu("Slot \(slot)") { SwapItems(model: model, slot: slot) }
                }
            }
            Divider()
            ForEach(WallModel.slots, id: \.self) { s in
                Toggle("Show Slot \(s)", isOn: Binding(get: { !model.hidden.contains(s) }, set: { _ in model.toggleHidden(s) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(s)")), modifiers: [])
            }
            Divider()
            Menu("Audio") {
                ForEach(WallModel.slots, id: \.self) { s in
                    Toggle("Tile \(s)", isOn: Binding(get: { model.audible == s }, set: { _ in model.chooseAudio(s) }))
                        .keyboardShortcut(KeyEquivalent(Character("\(s)")), modifiers: .option)
                        .disabled(model.hidden.contains(s))
                }
                Divider()
                Toggle("Mute", isOn: Binding(get: { model.audible == nil }, set: { _ in model.toggleMute() }))
                    .keyboardShortcut("m", modifiers: [])
            }
            Divider()
        }
    }
}
