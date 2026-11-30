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
    @State private var cropBars = false

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // each stream's own bars cut away, on trial; off at launch, to compare live
        .commands {
            CommandMenu("Video") {
                Toggle("Crop Bars", isOn: Binding(get: { cropBars }, set: { cropBars = $0; VideoSettings.shared.cropBars = $0 }))
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
