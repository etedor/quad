import QuadCore
import SwiftUI

/// The window toolbar: Layouts, one pull-down per tile, then Speaker, as three groups the system
/// spaces and styles. `Source` is the server in Quad and a local mock in the playground.
struct WallToolbar<Source: WallSource>: ToolbarContent {
    @Bindable var model: WallModel
    let source: Source

    var body: some ToolbarContent {
        ToolbarItem {
            LayoutsMenu(model: model)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup {
            ForEach(WallModel.slots, id: \.self) { tile in
                TileMenu(model: model, source: source, tile: tile)
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem {
            let mute = model.muteItem
            Button { model.toggleMute() } label: {
                Label { Text(mute.title) } icon: { SpeakerSymbol(symbol: mute.symbol) }
            }
            .help(mute.title)
        }
    }
}

/// The layouts for this window, as View > Layouts lists them; the chosen one has a checkmark.
struct LayoutsMenu: View {
    @Bindable var model: WallModel

    var body: some View {
        Menu {
            ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                Toggle(isOn: Binding(get: { model.index == i }, set: { if $0 { model.choose(index: i) } })) {
                    Label { Text(WallModel.title(l)) } icon: { Image(nsImage: LayoutThumbnail.image(l)) }
                }
            }
        } label: {
            Label("Layouts", systemImage: "rectangle.split.2x2")
        }
        .help("Layouts")
    }
}

/// One tile's pull-down: the stream it shows, Listen or Mute, and Swap with More inside.
struct TileMenu<Source: WallSource>: View {
    @Bindable var model: WallModel
    let source: Source
    let tile: Int

    var body: some View {
        let me = WallState.entry(for: tile, in: source.state)
        let audio = model.audioItem(for: tile)
        let candidates = source.state?.candidates ?? []
        Menu {
            // a disabled item, since a section header takes no image or subtitle
            Button {} label: {
                Label(me.title, systemImage: "\(tile).circle.fill")
                if let sub = me.subtitle { Text(sub) }
            }
            .disabled(true)
            Button { model.chooseAudio(tile) } label: { Label(audio.title, systemImage: audio.symbol) }
            Menu {
                ForEach(WallState.swapEntries(for: tile, in: source.state), id: \.tile) { e in
                    Button { source.send(.swap(tile: tile, with: e.tile)) } label: {
                        Label(e.title, systemImage: "\(e.tile).circle.fill")
                        if let sub = e.subtitle { Text(sub) }
                    }
                }
                Divider()
                Menu("More") {
                    ForEach(candidates, id: \.channel) { c in
                        Button { source.send(.place(channel: c.channel, tile: tile)) } label: {
                            Text(c.displayName)
                            if let sub = c.category { Text(sub) }
                        }
                    }
                }
                .disabled(candidates.isEmpty)
            } label: {
                Label("Swap", systemImage: "arrow.left.arrow.right")
            }
        } label: {
            Label("Tile \(tile)", systemImage: "\(tile).circle.fill")
        }
        .help(me.title)
        .accessibilityLabel("Tile \(tile), \(me.title)")
    }
}
