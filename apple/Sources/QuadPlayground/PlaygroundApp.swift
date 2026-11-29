import QuadCore
import SwiftUI

/// Quad's wall, with live video from the relay, using SwiftUI's glass for the bar and labels in
/// place of the app's AppKit glass. Its settings are its own, apart from the app's.
@main
struct PlaygroundApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var client = WallClient(base: ServerURL.fallback)
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0, base: ServerURL.fallback) }
    @State private var glow = GlowFeed.style

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // the glow on trial: switch between the current wash and the edge glow while watching
        .commands {
            CommandMenu("Glow") {
                Picker("Glow", selection: Binding(get: { glow }, set: { glow = $0; GlowFeed.style = $0 })) {
                    Text("Current").tag(GlowFeed.Style.wash)
                    Text("Edges").tag(GlowFeed.Style.edges)
                }
                .pickerStyle(.inline)
                Divider()
                Button("Switch Glow") {
                    glow = glow == .wash ? .edges : .wash
                    GlowFeed.style = glow
                }
                .keyboardShortcut("g")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
