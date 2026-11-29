import QuadCore
import SwiftUI

/// Quad's controls on local state: the same bar and tile labels, with a mock wall in place of the
/// server, so a design change can be tried without touching the live wall.
@main
struct PlaygroundApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()
    @State private var wall = MockWall()

    init() {
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            PlaygroundWall(model: model, wall: wall)
        }
        .defaultSize(width: 1280, height: 720)
        .restorationBehavior(.disabled)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

/// The wall: solid-color tiles in the layout engine's frames, each with its passive label, under
/// the same toolbar as Quad's. The labels fade as the live app's do.
struct PlaygroundWall: View {
    @Bindable var model: WallModel
    let wall: MockWall

    private static let idleHide = 3.0
    @State private var labelsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var menuOpen = false

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { tile in
                    let e = WallState.entry(for: tile, in: wall.state)
                    Rectangle()
                        .fill(MockWall.color(for: wall.state?.slots[WallState.apiSlot(tile: tile)].channel).gradient)
                        .overlay(alignment: .topLeading) {
                            TileLabel(entry: e, heard: model.audible == tile)
                                .padding()
                                .opacity(labelsVisible ? 1 : 0)
                        }
                        .layoutValue(key: SlotKey.self, value: tile)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .toolbar { WallToolbar(model: model, source: wall) }
        .windowToolbarFullScreenVisibility(.onHover)
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuOpen = false
            reveal()
        }
        .tint(.quadPurple)
        .onAppear {
            reveal()
        }
        .background(WindowChrome(onPointer: { pointerMoved(to: $0) }))
    }

    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            lastPointer = nil
            hideTask?.cancel()
            if !menuOpen { setLabels(false) }
            return
        }
        guard p != lastPointer else { return }
        lastPointer = p
        reveal()
    }

    private func reveal() {
        setLabels(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, !menuOpen else { return }
            setLabels(false)
        }
    }

    private func setLabels(_ on: Bool) {
        guard labelsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { labelsVisible = on }
    }
}
