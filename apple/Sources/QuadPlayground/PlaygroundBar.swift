import QuadCore
import SwiftUI

/// The proposed control bar: a Layouts pull-down, one pull-down per tile, then Speaker.
struct PlaygroundBar: View {
    @Bindable var model: WallModel
    let wall: MockWall

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 18) {
                LayoutsMenu(model: model)
                HStack(spacing: 6) {
                    ForEach(WallModel.slots, id: \.self) { tile in
                        TileMenu(model: model, wall: wall, tile: tile)
                    }
                }
                let mute = model.muteItem
                Button { model.toggleMute() } label: { SpeakerSymbol(symbol: mute.symbol) }
                    .buttonStyle(.borderless)
                    .help(mute.title)
                    .accessibilityLabel(mute.title)
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14)
            .frame(height: 40)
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
struct TileMenu: View {
    @Bindable var model: WallModel
    let wall: MockWall
    let tile: Int

    var body: some View {
        let me = WallState.entry(for: tile, in: wall.state)
        let audio = model.audioItem(for: tile)
        let candidates = wall.state.candidates
        Menu {
            // a disabled item, since a section header takes no image or subtitle
            Button {} label: {
                Label(me.title, systemImage: "\(tile).circle.fill")
                if let sub = me.subtitle { Text(sub) }
            }
            .disabled(true)
            Button { model.chooseAudio(tile) } label: { Label(audio.title, systemImage: audio.symbol) }
            Menu {
                ForEach(WallState.swapEntries(for: tile, in: wall.state), id: \.tile) { e in
                    Button { wall.send(.swap(tile: tile, with: e.tile)) } label: {
                        Label(e.title, systemImage: "\(e.tile).circle.fill")
                        if let sub = e.subtitle { Text(sub) }
                    }
                }
                Divider()
                Menu("More") {
                    ForEach(candidates, id: \.channel) { c in
                        Button { wall.send(.place(channel: c.channel, tile: tile)) } label: {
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
            // a menu's tint reaches a symbol label but not text, so the digit takes the colour itself
            Text("\(tile)").foregroundStyle(Color.quadPurple)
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
