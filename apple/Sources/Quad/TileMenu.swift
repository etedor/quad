import QuadCore
import SwiftUI

/// Where a tile's Listen or Mute lives: in its menu, as the app has it, or in a button beside
/// its label, separate from the label's glass or joined to it. The playground tries the buttons.
enum TileAudio { case menu, separate, joined }

/// The setting every tile reads, observed so a change redraws them.
@Observable
final class TileAudioSetting {
    static let shared = TileAudioSetting()
    var place = TileAudio.menu
}

/// A tile's label as a menu button: Lock or Unlock and Swap with More inside, and Listen or
/// Mute, in the menu or beside the label as TileAudioSetting says.
struct TileMenu: View {
    @Bindable var model: WallModel
    let tile: Int
    let state: WallState?
    let send: (WallState.Action) -> Void

    var body: some View {
        switch TileAudioSetting.shared.place {
        case .menu: menu
        case .separate: menu.overlay(alignment: .trailing) { listen }
        // the label's and the button's glass, close enough to merge into one shape
        case .joined: GlassEffectContainer(spacing: 12) { menu.overlay(alignment: .trailing) { listen } }
        }
    }

    // the label keeps its own size and truncation: the button hangs past its trailing edge
    @State private var labelHeight: CGFloat = 0

    private var listen: some View {
        let heard = model.audible == tile
        let title = heard ? "Mute" : "Listen"
        return Button { model.chooseAudio(tile) } label: {
            Image(systemName: heard ? "speaker.wave.2.fill" : "speaker.slash")
                .frame(width: labelHeight, height: labelHeight)
        }
        .buttonStyle(.plain)
        .glassEffect(Glass.overVideo.interactive(), in: .circle)
        .environment(\.colorScheme, .dark)
        .help(title)
        .accessibilityLabel(title)
        .alignmentGuide(.trailing) { $0[.leading] - 8 }
    }

    private var menu: some View {
        let audio = model.audioItem(for: tile)
        let lock = WallState.lockItem(for: tile, in: state)
        return Menu {
            if TileAudioSetting.shared.place == .menu {
                Button { model.chooseAudio(tile) } label: { Label(audio.title, systemImage: audio.symbol) }
            }
            Button { lock.action.map(send) } label: { Label(lock.title, systemImage: lock.symbol) }
                .disabled(lock.action == nil)
            Menu {
                SwapItems(slot: tile, state: state, send: send)
            } label: {
                Label("Swap", systemImage: "arrow.left.arrow.right")
            }
        } label: {
            // with the button beside it, the label's own speaker mark would repeat it
            TileLabel(entry: WallState.entry(for: tile, in: state), heard: TileAudioSetting.shared.place == .menu && model.audible == tile)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { labelHeight = $0 }
    }
}
