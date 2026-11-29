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

    init() {
        // the playground opens on the edge glow, the one being tuned
        GlowFeed.style = .edges
    }

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)

        // the glow on trial, tuned live beside the wall
        Window("Glow Tuning", id: "tuning") {
            GlowTuningPanel()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
