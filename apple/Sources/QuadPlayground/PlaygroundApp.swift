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
    @AppStorage(cropBarsKey) private var cropBars = true

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // the app's View > Crop Black Bars, in the playground's own defaults
        .commands {
            CommandMenu("Video") {
                Toggle("Crop Black Bars", isOn: $cropBars)
            }
        }
        // the app's Settings > Video
        Settings {
            VideoSettings()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
