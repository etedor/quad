import QuadCore
import SwiftUI

/// A mockup of the next control design: the tile menus in the control bar and a passive label on
/// each tile. It runs on local state, so the owner can try it without touching the live wall.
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
    let wall: MockWall
    @State private var row: BarRow?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var barFrame = CGRect.zero
    @State private var buttonsFrame = CGRect.zero
    @State private var menuOpen = false

    var body: some View {
        GeometryReader { geo in
            ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                ForEach(model.placements.map(\.slot), id: \.self) { tile in
                    let e = WallState.entry(for: tile, in: wall.state)
                    Rectangle()
                        .fill(MockWall.color(for: wall.state.slots[WallState.apiSlot(tile: tile)].channel).gradient)
                        .overlay(alignment: .topLeading) {
                            TileLabel(entry: e, heard: model.audible == tile)
                                .padding()
                                .opacity(controlsVisible ? 1 : 0)
                        }
                        .layoutValue(key: SlotKey.self, value: tile)
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .overlay(alignment: .bottom) {
            PlaygroundBar(model: model, wall: wall, row: $row)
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
        .onChange(of: row) { reveal() }
        .tint(.quadPurple)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onExitCommand {
            if row != nil { withAnimation(PlaygroundBar.rowAnimation(reduceMotion: reduceMotion)) { row = nil } }
        }
        .onAppear {
            focused = true
            reveal()
        }
        .ignoresSafeArea()
        .background(WindowChrome(
            controlsVisible: controlsVisible,
            onPointer: { pointerMoved(to: $0) },
            onButtonsFrame: { buttonsFrame = $0 }
        ))
    }

    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            lastPointer = nil
            hideTask?.cancel()
            if row == nil, !menuOpen { setControls(false) }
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
            guard !Task.isCancelled, row == nil, !overControls, !menuOpen else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}

/// A tile's passive label: its number and streamer, a speaker mark on the tile heard, and the
/// category on a second line under the name. Each line truncates at the tile's edge, which the
/// overlay's proposal sets; the label takes no clicks.
struct TileLabel: View {
    let entry: WallState.SwapEntry
    let heard: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "\(entry.tile).circle.fill")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.title).fontWeight(.semibold)
                    if heard {
                        Image(systemName: "speaker.wave.2.fill")
                            .accessibilityLabel("Heard")
                    }
                }
                if let sub = entry.subtitle {
                    Text(sub).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}
