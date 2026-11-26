import QuadlinkCore
import SwiftUI

/// Swaps two slots on this device, moving the tiles unless Reduce Motion is on.
func animatedSwap(_ model: WallModel, _ a: Int, _ b: Int) {
    let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    withAnimation(still ? nil : .easeInOut(duration: 0.3)) { model.swap(a, b) }
}

/// The other three slots, in slot order, each swapping its stream into `slot`'s tile.
struct SwapItems: View {
    @Bindable var model: WallModel
    let slot: Int

    var body: some View {
        ForEach(WallModel.slots.filter { $0 != slot }, id: \.self) { other in
            Button {
                animatedSwap(model, slot, other)
            } label: {
                Label("Slot \(other)", systemImage: "\(other).circle.fill")
                if let note = model.note(for: other) { Text(note) }
            }
        }
    }
}

/// A tile's slot number as a glass circle. Its menu swaps this tile's stream with another slot's.
struct TileNumber: View {
    @Bindable var model: WallModel
    let slot: Int

    // matches the diameter AppKit's .large glass circle button drew for one digit
    private static let diameter = 40.0

    var body: some View {
        Menu {
            Section("Swap Slot \(slot) With") {
                SwapItems(model: model, slot: slot)
            }
        } label: {
            Text("\(slot)")
                .font(.system(size: 17, weight: .medium))
                .frame(width: Self.diameter, height: Self.diameter)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .glassEffect(.regular.interactive(), in: .circle)
        // .primary, not the ancestor's purple accent: purple dulls the glass's content-matched colour
        .tint(.primary)
        .fixedSize()
        .help("Swap Slot \(slot)")
        .accessibilityLabel("Slot \(slot)")
    }
}
