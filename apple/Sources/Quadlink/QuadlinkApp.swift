import QuadlinkCore
import SwiftUI

@main
struct QuadlinkApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0) }

    init() {
        // AppKit's saved state survives a killed app and can hold "no windows", which then opens
        // nothing at launch; the wall has no state worth restoring
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // one window: the wall is the app
        Window("Quadlink", id: "wall") {
            WallView(model: model, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .restorationBehavior(.disabled)
        .commands { QuadlinkCommands(model: model) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
