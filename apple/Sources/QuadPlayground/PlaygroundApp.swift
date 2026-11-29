import QuadCore
import SwiftUI

/// Quad's bar and tile labels over a fixed mock wall, so a design change can be tried without
/// touching the live wall.
@main
struct PlaygroundApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = WallModel()

    init() {
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window("Quad Playground", id: "wall") {
            PlaygroundWall(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .restorationBehavior(.disabled)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { true }
}

/// The wall: solid-color tiles in the layout engine's frames, each with its passive label, and
/// the control bar. The controls fade as the live app's do.
struct PlaygroundWall: View {
    @Bindable var model: WallModel

    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var barFrame = CGRect.zero
    @State private var buttonsFrame = CGRect.zero
    @State private var menuOpen = false
    @State private var topInset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { tile in
                    Rectangle()
                        .fill(MockWall.color(for: MockWall.state.slots[WallState.apiSlot(tile: tile)].channel).gradient)
                        .overlay(alignment: .topLeading) {
                            // the mock wall is fixed, so swaps and places do nothing here
                            TileMenu(model: model, tile: tile, state: MockWall.state, swap: { _ in }, place: { _ in })
                                .padding([.horizontal, .bottom])
                                .padding(.top, topPadding(tile))
                                .opacity(controlsVisible ? 1 : 0)
                                .allowsHitTesting(controlsVisible)
                        }
                        .layoutValue(key: SlotKey.self, value: tile)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .overlay(alignment: .bottom) {
            ControlBar(model: model)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { barFrame = $0 }
                .padding(.bottom, 12)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        }
        .coordinateSpace(.named("wall"))
        // SwiftUI's Menu runs an NSMenu, so its tracking keeps the controls up as in the live app
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuOpen = false
            reveal()
        }
        .tint(.quadPurple)
        .onAppear {
            reveal()
        }
        .ignoresSafeArea()
        .background(WindowChrome(
            controlsVisible: controlsVisible,
            onPointer: { pointerMoved(to: $0) },
            onButtonsFrame: { buttonsFrame = $0 },
            onTopInset: { topInset = $0 }
        ))
    }

    private func topPadding(_ tile: Int) -> CGFloat? {
        guard topInset > 0, (model.placements.first { $0.slot == tile }?.frame.minY ?? 1) < 0.5 else { return nil }
        return topInset + 6
    }

    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            lastPointer = nil
            hideTask?.cancel()
            if !menuOpen { setControls(false) }
            return
        }
        guard p != lastPointer else { return }
        lastPointer = p
        reveal()
    }

    private var overControls: Bool {
        guard let p = lastPointer else { return false }
        return [barFrame, buttonsFrame].contains { $0.insetBy(dx: -8, dy: -8).contains(p) }
    }

    private func reveal() {
        setControls(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, !overControls, !menuOpen else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}
