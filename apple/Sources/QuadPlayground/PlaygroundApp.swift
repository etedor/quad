import QuadCore
import SwiftUI

/// Quad's wall with live video from the relay, for trying changes before the app takes them. Its
/// settings are its own, apart from the app's.
@main
struct PlaygroundApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var client = WallClient(base: ServerURL.fallback)
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0, base: ServerURL.fallback) }
    @State private var glow = GlowRenderer.Options()

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // trial glow changes, off at launch, to compare live
        .commands {
            CommandMenu("Glow") {
                Toggle("Active Area", isOn: Binding(get: { glow.activeArea }, set: { glow.activeArea = $0; GlowSettings.options = glow }))
                Toggle("Bright Colour", isOn: Binding(get: { glow.brightColour }, set: { glow.brightColour = $0; GlowSettings.options = glow }))
                Toggle("Vivid Colour", isOn: Binding(get: { glow.vividColour }, set: { glow.vividColour = $0; GlowSettings.options = glow }))
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
