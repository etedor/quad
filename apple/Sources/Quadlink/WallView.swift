import QuadlinkCore
import SwiftUI

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    @State private var feed = GlowFeed()
    @State private var row: BarRow?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // the controls fade out after this long without pointer movement, as playback controls do
    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var barFrame = CGRect.zero
    @State private var numberFrames: [Int: CGRect] = [:]
    @State private var buttonsFrame = CGRect.zero
    @State private var menuOpen = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                GlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        PlayerLayerView(player: tiles[slot - 1].player)
                            .overlay(alignment: .topTrailing) {
                                TileNumber(model: model, client: client, slot: slot, active: controlsVisible)
                                    .frame(width: TileNumber.side, height: TileNumber.side)
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { numberFrames[slot] = $0 }
                                    .padding()
                                    .opacity(controlsVisible ? 1 : 0)
                                    .allowsHitTesting(controlsVisible)
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .overlay(alignment: .bottom) {
            ControlBar(model: model, row: $row)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { barFrame = $0 }
                .padding(.bottom, 12)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        }
        .coordinateSpace(.named("wall"))
        // a menu open from a number or the menu bar keeps the controls up until it closes
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            menuOpen = false
            reveal()
        }
        .onChange(of: row) { reveal() }
        .tint(.quadlinkPurple)
        // Escape backs out of an open row
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onExitCommand {
            if row != nil { withAnimation(ControlBar.rowAnimation(reduceMotion: reduceMotion)) { row = nil } }
        }
        .onAppear {
            focused = true
            reveal()
            client.start()
        }
        .alert(
            "The wall did not change",
            isPresented: Binding(get: { client.actionError != nil }, set: { if !$0 { client.actionError = nil } })
        ) {} message: {
            Text(client.actionError ?? "")
        }
        .ignoresSafeArea()
        .background(WindowChrome(
            controlsVisible: controlsVisible,
            onPointer: { pointerMoved(to: $0) },
            onButtonsFrame: { buttonsFrame = $0 }
        ))
        // every tile's slot and frame: a new layout can keep the same slots and the same size
        .onChange(of: model.placements.map { [Double($0.slot), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }, initial: true) { sync() }
        .onChange(of: model.audible, initial: true) { sync() }
        .onChange(of: model.size) { sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
        }
    }

    /// Starts or stops each player for its place on screen, and lets only the heard tile decode
    /// sound.
    private func sync() {
        let shown = Set(model.placements.map(\.slot))
        for t in tiles {
            t.setShown(shown.contains(t.slot))
            t.setAudible(model.audible == t.slot)
        }
        feed.size = model.size
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame) }
        feed.view?.relayout()
        // an off-screen slot's number is gone, and its last frame mustn't keep the controls up
        numberFrames = numberFrames.filter { shown.contains($0.key) }
    }

    /// Routes a pointer position from `WindowChrome`'s tracking area (the one source that
    /// fires in every case, including an inactive window) to the reveal/hide logic.
    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            lastPointer = nil
            hideTask?.cancel()
            if row == nil, !menuOpen { setControls(false) }
            return
        }
        // a hover event also fires when opacity under the pointer changes; ignore it unless
        // the pointer itself moved, so fading controls can't retrigger their own reveal
        guard p != lastPointer else { return }
        lastPointer = p
        reveal()
    }

    /// Whether the last known pointer position sits on the bar, a tile number, or the window
    /// buttons, each with the same -8 tolerance as the bar had alone.
    private var overControls: Bool {
        guard let p = lastPointer else { return false }
        let frames = [barFrame, buttonsFrame] + Array(numberFrames.values)
        return frames.contains { $0.insetBy(dx: -8, dy: -8).contains(p) }
    }

    /// Shows the controls and restarts the countdown to hiding them. An open row or menu, a
    /// pointer on any control keeps them up.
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
