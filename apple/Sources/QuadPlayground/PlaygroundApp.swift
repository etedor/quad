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

    @State private var audio = TileAudio.separate

    init() {
        TileAudioSetting.shared.place = .separate
    }

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .defaultLaunchBehavior(.presented)
        // Listen or Mute beside each tile's label, on trial: its own glass, or joined to the label's
        .commands {
            CommandMenu("Tile Audio") {
                Picker("Tile Audio", selection: Binding(get: { audio }, set: { audio = $0; TileAudioSetting.shared.place = $0 })) {
                    Text("In the Menu").tag(TileAudio.menu)
                    Text("Separate Button").tag(TileAudio.separate)
                    Text("Joined Button").tag(TileAudio.joined)
                }
                .pickerStyle(.inline)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
