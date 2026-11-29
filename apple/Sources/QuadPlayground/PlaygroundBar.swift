import QuadCore
import SwiftUI

enum BarRow { case layouts }

/// The proposed control bar: Speaker, one pull-down per tile, then Layouts. Layouts and Close
/// work as in the live app's bar.
struct PlaygroundBar: View {
    @Bindable var model: WallModel
    let wall: MockWall
    @Binding var row: BarRow?
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closeWidth: CGFloat = 32

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            content
                .padding(.horizontal, 14)
                .frame(height: 40)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("bar", in: glass)
                .overlay(alignment: .leading) {
                    if row != nil {
                        Button { show(nil) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.extraLarge)
                            .help("Close")
                            .accessibilityLabel("Close")
                            .glassEffectID("close", in: glass)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { closeWidth = $0 }
                            .offset(x: -(closeWidth + 8))
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch row {
        case nil:
            HStack(spacing: 18) {
                let mute = model.muteItem
                Button { model.toggleMute() } label: { SpeakerSymbol(symbol: mute.symbol) }
                    .buttonStyle(.borderless)
                    .help(mute.title)
                    .accessibilityLabel(mute.title)
                HStack(spacing: 6) {
                    ForEach(WallModel.slots, id: \.self) { tile in
                        TileMenu(model: model, wall: wall, tile: tile)
                    }
                }
                Button { show(.layouts) } label: { Image(systemName: "rectangle.split.2x2") }
                    .buttonStyle(.borderless)
                    .help("Layouts")
                    .accessibilityLabel("Layouts")
            }
            .font(.system(size: 15))
        case .layouts:
            Picker("Layouts", selection: Binding(get: { model.index }, set: { model.choose(index: $0) })) {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Image(nsImage: LayoutThumbnail.image(l))
                        .help(WallModel.title(l))
                        .tag(i)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .fixedSize()
        }
    }

    private func show(_ next: BarRow?) {
        withAnimation(Self.rowAnimation(reduceMotion: reduceMotion)) { row = next }
    }

    static func rowAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)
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
            Text("\(tile)")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(me.title)
        .accessibilityLabel("Tile \(tile), \(me.title)")
    }
}
