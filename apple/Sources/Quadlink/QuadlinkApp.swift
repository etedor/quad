import QuadlinkCore
import SwiftUI

@main
struct QuadlinkApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var tiles = WallModel.slots.map { TileModel(slot: $0) }

    var body: some Scene {
        // one window: the wall is the app
        Window("Quadlink", id: "wall") {
            WallView(model: model, tiles: tiles)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}
