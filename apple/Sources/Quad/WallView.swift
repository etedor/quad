import QuadCore
import SwiftUI

/// The window's content: Quad's tiles arranged by the ranked layouts for its size.
struct WallView: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    @State private var feed = GlowFeed()

    // the tile labels fade out after this long without pointer movement, as playback controls do
    private static let idleHide = 3.0
    @State private var labelsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointer: CGPoint?
    @State private var menuOpen = false

    var body: some View {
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
                                    .opacity(labelsVisible ? 1 : 0)
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .background(.black)
        .toolbar { WallToolbar(model: model, source: client) }
        // in full screen the toolbar shows when the pointer reaches the top edge
        .windowToolbarFullScreenVisibility(.onHover)
        // a menu open from the toolbar or the menu bar keeps the labels up until it closes
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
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
        .background(WindowChrome(onPointer: { pointerMoved(to: $0) }))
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
            if !menuOpen { setLabels(false) }
            return
        }
        // a hover event also fires when opacity under the pointer changes; ignore it unless
        // the pointer itself moved, so fading labels can't retrigger their own reveal
        guard p != lastPointer else { return }
        lastPointer = p
        reveal()
    }

    /// Shows the tile labels and restarts the countdown to hiding them. An open menu keeps them up.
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
