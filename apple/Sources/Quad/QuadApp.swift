import QuadCore
import SwiftUI

@main
struct QuadApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var address: ServerAddress
    @State private var client: WallClient
    @State private var tiles: [TileModel]
    @State private var browser = ServerBrowser()

    init() {
        let address = ServerAddress()
        _address = State(initialValue: address)
        _client = State(initialValue: WallClient(base: address.base))
        _tiles = State(initialValue: WallModel.slots.map { TileModel(slot: $0, base: address.base) })
    }

    var body: some Scene {
        // one window: the wall is the app
        Window("Quad", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
                .onChange(of: address.base) { _, base in
                    client.setBase(base)
                    tiles.forEach { $0.setBase(base) }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        // SwiftUI restores the window's frame; saved state from a killed app can say no window was
        // open, and the wall must open at every launch regardless
        .defaultLaunchBehavior(.presented)
        .commands { QuadCommands(model: model, client: client) }

        Settings {
            TabView {
                ServerSettings(address: address, browser: browser)
                    .tabItem { Label("Server", systemImage: "server.rack") }
                VideoSettings()
                    .tabItem { Label("Video", systemImage: "rectangle.inset.filled") }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
