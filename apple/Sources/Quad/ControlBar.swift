import QuadCore
import SwiftUI

/// The control bar: the Layouts pull-down and Speaker.
struct ControlBar: View {
    @Bindable var model: WallModel

    // one menu button's size, measured from Layouts, so Speaker takes the same slot
    @State private var slot: CGSize?

    var body: some View {
        // Layouts | Speaker: 8 pt from the capsule's edges, twice that between them
        HStack(spacing: 16) {
            LayoutsMenu(model: model)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { slot = $0 }
            let mute = model.muteItem
            Button { model.toggleMute() } label: { SpeakerSymbol(symbol: mute.symbol) }
                .buttonStyle(.borderless)
                .frame(width: slot?.width, height: slot?.height)
                .help(mute.title)
                .accessibilityLabel(mute.title)
        }
        .font(.system(size: 15))
        .padding(8)
        .background(AppKitGlass())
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
        .barSymbol()
        .help("Layouts")
        .accessibilityLabel("Layouts")
    }
}

extension View {
    /// The look of the bar's pull-downs: a purple symbol on the bar's glass.
    func barSymbol() -> some View {
        buttonStyle(.borderless)
            .foregroundStyle(Color.quadPurple)
            .fixedSize()
    }
}
