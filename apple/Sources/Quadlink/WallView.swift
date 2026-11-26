import QuadlinkCore
import SwiftUI

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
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
    @State private var overBar = false
    @State private var barFrame = CGRect.zero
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
                                TileNumber(model: model, slot: slot)
                                    .frame(width: TileNumber.side, height: TileNumber.side)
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
        .onContinuousHover(coordinateSpace: .named("wall")) { phase in
            switch phase {
            case let .active(p): pointerMoved(to: p)
            case .ended: pointerMoved(to: nil)
            }
        }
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
        }
        .ignoresSafeArea()
        .background(WindowChrome(controlsVisible: controlsVisible, onPointer: { pointerMoved(to: $0) }))
        .onChange(of: model.placements.map(\.slot), initial: true) { sync() }
        .onChange(of: model.heard, initial: true) { sync() }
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
            t.setAudible(model.heard == t.slot)
        }
        feed.size = model.size
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame) }
    }

    /// Routes a pointer position from either `onContinuousHover` or `WindowChrome`'s tracking
    /// area (the one that still fires when the window isn't key) to the same reveal/hide logic.
    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            overBar = false
            hideTask?.cancel()
            if row == nil, !menuOpen { setControls(false) }
            return
        }
        // a hover event also fires when opacity under the pointer changes; ignore it unless
        // the pointer itself moved, so fading controls can't retrigger their own reveal
        guard p != lastPointer else { return }
        lastPointer = p
        overBar = barFrame.insetBy(dx: -8, dy: -8).contains(p)
        reveal()
    }

    /// Shows the controls and restarts the countdown to hiding them. An open row or menu, a
    /// pointer on the bar keeps them up.
    private func reveal() {
        setControls(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            guard !Task.isCancelled, row == nil, !overBar, !menuOpen else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}
