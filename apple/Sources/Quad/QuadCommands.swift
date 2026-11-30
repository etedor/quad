import QuadCore
import SwiftUI

/// The View menu: layouts, swaps, which slot is heard, and cropping the streams' own bars. Every
/// control on the wall has its command here, as the HIG asks.
struct QuadCommands: Commands {
    @Bindable var model: WallModel
    let client: WallClient
    @AppStorage(cropBarsKey) private var cropBars = true

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Menu("Layouts") {
                LayoutPicker(model: model)
            }
            Menu("Swap") {
                ForEach(model.placements.map(\.slot), id: \.self) { slot in
                    let e = WallState.entry(for: slot, in: client.state)
                    Menu {
                        SwapItems(slot: slot, state: client.state, send: client.send)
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
            Toggle("Crop Black Bars", isOn: $cropBars)
            Divider()
        }
    }
}
