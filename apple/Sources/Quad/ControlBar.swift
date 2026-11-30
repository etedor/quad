import QuadCore
import SwiftUI

/// The control bar: the Layouts pull-down and Speaker, and Server where the app has no settings
/// window.
struct ControlBar: View {
    @Bindable var model: WallModel
    var server: (() -> Void)?

    var body: some View {
        // Layouts | Speaker: 8 pt from the capsule's edges, twice that between them
        HStack(spacing: 16) {
            LayoutsMenu(model: model)
            let mute = model.muteItem
            Button { model.toggleMute() } label: { SpeakerSymbol(symbol: mute.symbol) }
                .buttonStyle(.borderless)
                .help(mute.title)
                .accessibilityLabel(mute.title)
            if let server {
                Button(action: server) { Image(systemName: "server.rack") }
                    .buttonStyle(.borderless)
                    .help("Server")
                    .accessibilityLabel("Server")
            }
        }
        .font(.system(size: 15))
        .padding(8)
        .glassEffect(Glass.overVideo, in: .capsule)
        .environment(\.colorScheme, .dark)
    }
}

/// The layouts for this window, one choice with a checkmark, for the inside of a menu. The bar's
/// Layouts and View > Layouts both hold it.
struct LayoutPicker: View {
    @Bindable var model: WallModel
    // the thumbnails render once, so they take the purple for this scheme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Picker("Layouts", selection: Binding(get: { model.index }, set: { model.choose(index: $0) })) {
            ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                Label { Text(WallModel.title(l)) } icon: { LayoutThumbnail.image(l, scheme: scheme) }
                    .tag(i)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// The bar's Layouts pull-down.
struct LayoutsMenu: View {
    @Bindable var model: WallModel

    var body: some View {
        Menu {
            LayoutPicker(model: model)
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
