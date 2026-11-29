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
    @State private var fixes = GlowFeed.fixes

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // the glow fixes on trial, each switched live
        .commands {
            CommandMenu("Glow") {
                Toggle("Occlusion", isOn: fix(\.occlusion))
                Toggle("Proximity", isOn: fix(\.proximity))
                Toggle("Perceptual Mix", isOn: fix(\.perceptual))
            }
        }
    }
}

extension PlaygroundApp {
    private func fix(_ key: WritableKeyPath<GlowRenderer.Fixes, Bool>) -> Binding<Bool> {
        Binding(get: { fixes[keyPath: key] }, set: { fixes[keyPath: key] = $0; GlowFeed.fixes = fixes })
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
