import QuadlinkCore
import SwiftUI

enum BarRow { case layouts, audio }

/// The control bar: one glass capsule with the Layouts and Speaker buttons. Either button puts
/// its row of choices in the capsule in their place, and a Close circle appears beside it. The
/// pieces of glass share a container, so they morph into one another.
struct ControlBar: View {
    @Bindable var model: WallModel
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
                // Close is a section of its own beside the centred bar, as the HIG asks of Close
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
                            // alignmentGuide has no effect inside a GlassEffectContainer; offset by
                            // the button's own measured width keeps the gap correct at any size
                            .offset(x: -(closeWidth + 8))
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch row {
        case nil:
            HStack(spacing: 18) {
                Button { show(.layouts) } label: { Image(systemName: "rectangle.split.2x2") }
                    .help("Layouts")
                    .accessibilityLabel("Layouts")
                Button { show(.audio) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: model.audible == nil ? "speaker.slash" : "speaker.wave.2")
                        if let a = model.audible { Text("\(a)") }
                    }
                }
                .help("Audio")
                .accessibilityLabel("Audio")
            }
            .buttonStyle(.borderless)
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
        case .audio:
            // one slot heard or none: a slot's toggle makes it the only one heard, and the heard
            // slot's toggle silences it
            ControlGroup {
                ForEach(WallModel.slots, id: \.self) { s in
                    Toggle("\(s)", isOn: Binding(get: { model.audible == s }, set: { _ in model.chooseAudio(s) }))
                        .disabled(model.hidden.contains(s))
                        .help("Hear tile \(s)")
                }
            }
            .controlSize(.large)
            .fixedSize()
        }
    }

    /// Opens a row, swaps it for the other, or closes it. With Reduce Motion the glass changes
    /// at once and only the contents fade.
    private func show(_ next: BarRow?) {
        withAnimation(Self.rowAnimation(reduceMotion: reduceMotion)) { row = next }
    }

    /// The one place the open/close animation is decided, so Escape (`WallView`) and the Close
    /// button can't drift apart on Reduce Motion.
    static func rowAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)
    }
}
