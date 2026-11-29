import QuadCore
import SwiftUI

@main
struct QuadApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var client = WallClient()
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0) }

    init() {
        // AppKit's saved state survives a killed app and can hold "no windows", which then opens
        // nothing at launch; the wall has no state worth restoring
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // one window: the wall is the app
        Window("Quad", id: "wall") {
            WallView(model: model, client: client, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .restorationBehavior(.disabled)
        .commands { QuadCommands(model: model, client: client) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }

    // temporary: does a fixed dark look stop the menus' glass from flipping over video?
    func applicationDidFinishLaunching(_: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }
}
