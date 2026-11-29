import QuadCore
import SwiftUI

/// The control bar: a Layouts pull-down, one pull-down per tile, then Speaker. `Source` is the
/// server in Quad and a local mock in the playground.
struct ControlBar<Source: WallSource>: View {
    @Bindable var model: WallModel
    let source: Source

    // one circle's size, measured from Layouts, so the borderless Speaker takes the same slot
    @State private var slot: CGSize?

    var body: some View {
        let _ = debugLog.notice("ControlBar body")
        GlassEffectContainer(spacing: 8) {
            // three groups, Layouts | 1-4 | Speaker: 8 pt inside a group and from the capsule's
            // edges, twice that between groups
            HStack(spacing: 16) {
                LayoutsMenu(model: model)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: {
                        debugLog.notice("ControlBar slot \($0.width) x \($0.height)")
                        slot = $0
                    }
                HStack(spacing: 8) {
                    ForEach(WallModel.slots, id: \.self) { tile in
                        TileMenu(model: model, source: source, tile: tile)
                    }
                }
                let mute = model.muteItem
                Button { model.toggleMute() } label: { SpeakerSymbol(symbol: mute.symbol) }
                    .buttonStyle(.borderless)
                    .frame(width: slot?.width, height: slot?.height)
                    .help(mute.title)
                    .accessibilityLabel(mute.title)
            }
            .font(.system(size: 15))
            .padding(8)
            .glassEffect(.regular.interactive(), in: .capsule)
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
            Image(systemName: "rectangle.split.2x2")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .barCircle()
        .help("Layouts")
        .accessibilityLabel("Layouts")
    }
}

/// One tile's pull-down: the stream it shows, Listen or Mute, and Swap with More inside.
struct TileMenu<Source: WallSource>: View {
    @Bindable var model: WallModel
    let source: Source
    let tile: Int

    var body: some View {
        let _ = debugLog.notice("TileMenu \(tile) body")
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
            Image(systemName: "\(tile).circle.fill")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .barCircle()
        .help(me.title)
        .accessibilityLabel("Tile \(tile), \(me.title)")
    }
}

extension View {
    /// The look of the bar's pull-downs: a glass circle with a purple label. On a menu, prominent
    /// glass tints the label and leaves the glass clear.
    func barCircle() -> some View {
        buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(.quadPurple)
            .fixedSize()
    }
}
