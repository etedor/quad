import AppKit
import QuadCore
import SwiftUI

/// The other three slots, in slot order, each swapping its stream with `slot`'s on the server.
struct SwapItems: View {
    let client: WallClient
    let slot: Int

    var body: some View {
        ForEach(WallState.swapEntries(for: slot, in: client.state), id: \.tile) { e in
            Button {
                client.swap(slot, e.tile)
            } label: {
                Label(e.title, systemImage: "\(e.tile).circle.fill")
                if let sub = e.subtitle { Text(sub) }
            }
        }
    }
}

/// A tile's slot number, hosting AppKit's own glass circle button: its glass adapts the disc and
/// digit to the picture beneath, which SwiftUI's Menu label does not.
struct TileNumber: NSViewRepresentable {
    let model: WallModel
    let client: WallClient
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
        b.toolTip = active ? "Listen or Swap" : nil
        context.coordinator.model = model
        context.coordinator.client = client
        context.coordinator.active = active
    }

    func makeCoordinator() -> Coordinator { Coordinator(model: model, client: client) }

    @MainActor
    final class Coordinator: NSObject {
        var model: WallModel
        var client: WallClient
        var active = true
        init(model: WallModel, client: WallClient) {
            self.model = model
            self.client = client
        }

        /// The menu a tile's number opens: Listen or Mute for this tile, then Swap with the other
        /// three tiles' streams and "More" with the candidates to place in it.
        private func numberMenu(for slot: Int) -> NSMenu {
            let menu = NSMenu()
            let a = model.audioItem(for: slot)
            let audio = NSMenuItem(title: a.title, action: #selector(chooseAudio(_:)), keyEquivalent: "")
            audio.target = self
            audio.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
            audio.tag = slot
            menu.addItem(audio)

            let swaps = NSMenu()
            for e in WallState.swapEntries(for: slot, in: client.state) {
                let item = NSMenuItem(title: e.title, action: #selector(swap(_:)), keyEquivalent: "")
                item.target = self
                item.subtitle = e.subtitle
                item.image = NSImage(systemSymbolName: "\(e.tile).circle.fill", accessibilityDescription: nil)
                item.representedObject = [slot, e.tile]
                swaps.addItem(item)
            }
            swaps.addItem(.separator())
            // with no submenu and no action, autoenabling greys it out
            let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
            if let candidates = client.state?.candidates, !candidates.isEmpty {
                let sub = NSMenu()
                for c in candidates {
                    let item = NSMenuItem(title: c.displayName, action: #selector(place(_:)), keyEquivalent: "")
                    item.target = self
                    item.subtitle = c.category
                    item.representedObject = c.channel
                    item.tag = slot
                    sub.addItem(item)
                }
                more.submenu = sub
            }
            swaps.addItem(more)
            let swap = NSMenuItem(title: "Swap", action: nil, keyEquivalent: "")
            swap.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)
            swap.submenu = swaps
            menu.addItem(swap)
            return menu
        }

        @objc func open(_ sender: NSButton) {
            // a faded number takes no clicks; SwiftUI's hit-test gate needn't reach the hosted button
            guard active else { return }
            sender.highlight(true)
            numberMenu(for: sender.tag)
                .popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            sender.highlight(false)
        }

        @objc private func chooseAudio(_ sender: NSMenuItem) {
            model.chooseAudio(sender.tag)
        }

        @objc private func swap(_ sender: NSMenuItem) {
            guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
            client.swap(pair[0], pair[1])
        }

        @objc private func place(_ sender: NSMenuItem) {
            guard let channel = sender.representedObject as? String else { return }
            client.place(channel, in: sender.tag)
        }
    }
}
