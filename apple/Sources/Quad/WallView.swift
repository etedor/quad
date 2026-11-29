import QuadCore
import SwiftUI

/// The window's content: Quad's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    @State private var feed = GlowFeed()

    // the controls fade out after this long without pointer movement, as playback controls do
    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var barFrame = CGRect.zero
    @State private var buttonsFrame = CGRect.zero
    @State private var menuOpen = false

    var body: some View {
        let _ = debugLog.notice("WallView body")
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                GlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        PlayerLayerView(player: tiles[slot - 1].player)
                            .overlay(alignment: .topLeading) {
                                TileLabel(entry: WallState.entry(for: slot, in: client.state), heard: model.audible == slot)
                                    .padding()
                                    .opacity(controlsVisible ? 1 : 0)
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .overlay(alignment: .bottom) {
            ControlBar(model: model, source: client)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { barFrame = $0 }
                .padding(.bottom, 12)
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
        }
        .coordinateSpace(.named("wall"))
        // a menu open from the bar or the menu bar keeps the controls up until it closes
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { n in
            let m = n.object as? NSMenu
            debugLog.notice("menu begin \(m?.title ?? "?", privacy: .public) \(m.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue), radix: 16) } ?? "-", privacy: .public) items \(m?.items.count ?? -1)")
            menuOpen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { n in
            let m = n.object as? NSMenu
            debugLog.notice("menu end \(m?.title ?? "?", privacy: .public) \(m.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue), radix: 16) } ?? "-", privacy: .public)")
            menuOpen = false
            reveal()
        }
        .tint(.quadPurple)
        .onAppear {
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
    }

    /// Routes a pointer position from `WindowChrome`'s tracking area (the one source that
    /// fires in every case, including an inactive window) to the reveal/hide logic.
    private func pointerMoved(to p: CGPoint?) {
        guard let p else {
            lastPointer = nil
            hideTask?.cancel()
            if !menuOpen { setControls(false) }
            return
        }
        // a hover event also fires when opacity under the pointer changes; ignore it unless
        // the pointer itself moved, so fading controls can't retrigger their own reveal
        guard p != lastPointer else { return }
        lastPointer = p
        reveal()
    }

    /// Whether the last known pointer position sits on the bar or the window buttons, with a
    /// -8 tolerance.
    private var overControls: Bool {
        guard let p = lastPointer else { return false }
        return [barFrame, buttonsFrame].contains { $0.insetBy(dx: -8, dy: -8).contains(p) }
    }

    /// Shows the controls and restarts the countdown to hiding them. An open menu or a pointer
    /// on a control keeps them up.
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
        debugLog.notice("setControls \(on) menuOpen \(menuOpen) overControls \(overControls)")
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}
