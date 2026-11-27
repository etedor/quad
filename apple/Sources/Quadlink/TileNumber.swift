import AppKit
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

/// A tile's slot number, hosting AppKit's own glass circle button: its glass adapts the disc and
/// digit to the picture beneath, which SwiftUI's Menu label does not.
struct TileNumber: NSViewRepresentable {
    let model: WallModel
    let slot: Int
    /// False while the controls are faded out.
    let active: Bool

    /// The square side a configured button fits to, measured once from a sample button.
    static let side: CGFloat = {
        let b = NSButton(title: "1", target: nil, action: nil)
        b.bezelStyle = .glass
        b.borderShape = .circle
        b.controlSize = .large
        // the glass circle reports a frame narrower than the circle it draws, so squaring on
        // the larger dimension keeps the inset equal on both edges
        return max(b.fittingSize.width, b.fittingSize.height)
    }()

    func makeNSView(context: Context) -> NSButton {
        let b = NSButton(title: "\(slot)", target: context.coordinator, action: #selector(Coordinator.open(_:)))
        b.bezelStyle = .glass
        b.borderShape = .circle
        b.controlSize = .large
        b.tag = slot
        b.setAccessibilityLabel("Slot \(slot)")
        // a menu opens on mouse-down, as pull-down menus do
        b.sendAction(on: .leftMouseDown)
        return b
    }

    func updateNSView(_ b: NSButton, context: Context) {
        // a faded number stays in the tree for its fade; its tooltip mustn't show over video
        b.toolTip = active ? "Swap Slot \(slot)" : nil
        context.coordinator.model = model
        context.coordinator.active = active
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    @MainActor
    final class Coordinator: NSObject {
        var model: WallModel
        var active = true
        init(model: WallModel) { self.model = model }

        /// The menu a tile's number opens: the other three slots, in slot order, each choosing
        /// the stream to swap into this tile.
        private func swapMenu(for slot: Int) -> NSMenu {
            let menu = NSMenu()
            menu.addItem(.sectionHeader(title: "Swap Slot \(slot) With"))
            for other in WallModel.slots where other != slot {
                let item = NSMenuItem(title: "Slot \(other)", action: #selector(swap(_:)), keyEquivalent: "")
                item.target = self
                item.image = NSImage(systemSymbolName: "\(other).circle.fill", accessibilityDescription: nil)
                item.representedObject = [slot, other]
                if let note = model.note(for: other) { item.subtitle = note }
                menu.addItem(item)
            }
            return menu
        }

        @objc func open(_ sender: NSButton) {
            // a faded number takes no clicks; SwiftUI's hit-test gate needn't reach the hosted button
            guard active else { return }
            sender.highlight(true)
            swapMenu(for: sender.tag)
                .popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            sender.highlight(false)
        }

        @objc private func swap(_ sender: NSMenuItem) {
            guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
            animatedSwap(model, pair[0], pair[1])
        }
    }
}
