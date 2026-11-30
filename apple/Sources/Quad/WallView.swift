import AVFoundation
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
    @State private var topInset: CGFloat = 0
    @AppStorage(cropBarsKey) private var cropBars = true

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // the glow lies under all tiles, so no tile's light falls on another tile
                GlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { slot in
                        CroppedVideo(player: tiles[slot - 1].player,
                                     active: cropBars ? feed.areas.rects[slot] ?? ActiveAreas.whole : ActiveAreas.whole)
                            .overlay(alignment: .topLeading) {
                                TileMenu(
                                    model: model, tile: slot, state: client.state, send: client.send
                                )
                                .padding([.horizontal, .bottom])
                                .padding(.top, topPadding(slot))
                                .opacity(controlsVisible ? 1 : 0)
                                // a faded label opens no menu
                                .allowsHitTesting(controlsVisible)
                            }
                            .layoutValue(key: SlotKey.self, value: slot)
                    }
                }
            }
            .onChange(of: geo.size, initial: true) { _, size in model.resize(to: size) }
        }
        .containerBackground(.black, for: .window)
        .overlay(alignment: .bottom) {
            ControlBar(model: model)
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
        // a menu open from the bar or the menu bar keeps the controls up until it closes; hover ends
        // when the pointer enters a menu, and SwiftUI has no API that says a menu is open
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
        .ignoresSafeArea()
        // the wall fills under the title bar; this sibling keeps the safe area, so its top inset is
        // the title-bar strip's height, and 0 in full screen
        .background {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        }
        .background(WindowChrome(
            controlsVisible: controlsVisible,
            onButtonsFrame: { buttonsFrame = $0 },
            // a wall nobody can see needn't keep the display awake
            onVisible: { on in tiles.forEach { $0.player.preventsDisplaySleepDuringVideoPlayback = on } }
        ))
        // every tile's slot and frame: a new layout can keep the same slots and the same size
        .onChange(of: model.placements.map { [Double($0.slot), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }, initial: true) { sync() }
        .onChange(of: model.audible, initial: true) { sync() }
        .onChange(of: model.size) { sync() }
        .onChange(of: cropBars) { sync() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
            readActiveAreas()
        }
    }

    /// Reads each shown tile's bars, for the glow and the crop. A tile the glow draws already has
    /// its newest frame taken; the others give theirs here.
    private func readActiveAreas() {
        for p in model.placements {
            let t = tiles[p.slot - 1]
            if let f = t.newFrame() { t.lastFrame = f }
            if let f = t.lastFrame { feed.areas.read(p.slot, frame: f) }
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
        let sides = Dictionary(uniqueKeysWithValues: GlowGeometry.edges(model.placements, in: model.size).map { ($0.slot, $0.sides) })
        feed.lit = GlowGeometry.lit(model.placements, in: model.size).map { (tiles[$0.slot - 1], $0.frame, sides[$0.slot] ?? []) }
        feed.shown = model.placements.map { (tiles[$0.slot - 1], $0.frame) }
        feed.cropBars = cropBars
        feed.areas.snaps = cropBars
        feed.view?.relayout()
    }

    /// A top-row label sits just under the title-bar strip, as far below it as the window buttons
    /// sit below the window's edge; nil keeps the normal margin, as in full screen.
    private func topPadding(_ slot: Int) -> CGFloat? {
        guard topInset > 0, (model.placements.first { $0.slot == slot }?.frame.minY ?? 1) < 0.5 else { return nil }
        return topInset + 6
    }

    /// Routes the pointer's position over the wall, or nil when it leaves, to the reveal/hide
    /// logic.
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
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}

/// A tile's video with its stream's own bars cut away: a box the size of the active picture,
/// where the picture sits in the slot, holding the full-size video offset to line up. AVFoundation
/// can't crop an HLS stream, so the view clips it. A new area eases in over the glow's transition.
struct CroppedVideo: View {
    let player: AVPlayer
    let active: CGRect

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let picture = CGRect(x: active.minX * w, y: active.minY * h, width: active.width * w, height: active.height * h)
            ZStack(alignment: .topLeading) {
                BarShade(size: g.size, picture: picture)
                PlayerLayerView(player: player)
                    .frame(width: w, height: h)
                    .offset(x: -picture.minX, y: -picture.minY)
                    .frame(width: picture.width, height: picture.height, alignment: .topLeading)
                    .clipped()
                    .offset(x: picture.minX, y: picture.minY)
            }
        }
        // the label above takes the clicks; the clipped player view still spans the whole slot
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: ActiveAreas.transition), value: active)
    }
}

/// The cut-away bars of a tile, darkened: the wall's glow shows through them as it does in the
/// strips, dimmer, so the bars still read as the tile's 16:9 frame. The bars are the slot less
/// the picture, edge to edge; rectangles, so they ease with the crop.
struct BarShade: View {
    let size: CGSize
    let picture: CGRect
    /// How much of the glow shows through the bars; the playground's slider sets it, the app keeps
    /// `defaultGlow`.
    @AppStorage(barGlowKey) private var barGlow = BarShade.defaultGlow

    static let defaultGlow = 0.65

    var body: some View {
        let bars = [
            CGRect(x: 0, y: 0, width: picture.minX, height: size.height),
            CGRect(x: picture.maxX, y: 0, width: size.width - picture.maxX, height: size.height),
            CGRect(x: picture.minX, y: 0, width: picture.width, height: picture.minY),
            CGRect(x: picture.minX, y: picture.maxY, width: picture.width, height: size.height - picture.maxY),
        ]
        ZStack(alignment: .topLeading) {
            ForEach(bars.indices, id: \.self) { i in
                Rectangle()
                    .fill(.black.opacity(1 - barGlow))
                    .frame(width: max(0, bars[i].width), height: max(0, bars[i].height))
                    .offset(x: bars[i].minX, y: bars[i].minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}
