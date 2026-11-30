import AVFoundation
import AVKit
import QuadCore
import SwiftUI

/// The tiles in the chosen layout, each with its label as the button for its menu, and a bar of
/// Layouts, Speaker and Server. Any remote input shows the bar and the labels; they fade after
/// 3 s without input, unless a menu is open.
struct TVWall: View {
    @Bindable var model: WallModel
    let client: WallClient
    let tiles: [TileModel]
    let address: ServerAddress
    let browser: ServerBrowser
    @State private var settingsShown = false
    @State private var feed = TVGlowFeed()
    @Environment(\.scenePhase) private var phase

    private static let idleHide = 3.0
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    /// The control with focus: 0 Layouts, 1-4 the tile labels, 5 Speaker, 6 Server, 11-14 the
    /// tiles' Listen buttons, and `wake` while the controls hide.
    @FocusState private var barItem: Int?
    @State private var labelHeight: [Int: CGFloat] = [:]
    @State private var lastInTile: [Int: Int] = [:]
    @State private var lastBarItem = 1
    private static let wake = -1

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // while the controls hide, this layer holds focus so a click wakes them. It is a
                // sibling of the tiles: a focusable view's children can't take focus, so on the
                // wall itself it kept the labels from ever getting focus
                Color.clear
                    .focusable(!controlsVisible)
                    .focused($barItem, equals: Self.wake)
                    .onTapGesture { reveal() }
                // the glow lies under all tiles, so no tile's light falls on another tile
                TVGlowView(feed: feed)
                ZoneLayout(frames: Dictionary(uniqueKeysWithValues: model.placements.map { ($0.slot, $0.frame) })) {
                    ForEach(model.placements.map(\.slot), id: \.self) { n in
                        VideoView(player: tiles[n - 1].player)
                            .overlay(alignment: .topLeading) {
                                HStack(alignment: .top, spacing: 16) {
                                    tileMenu(n)
                                        .focused($barItem, equals: n)
                                        .accessibilityIdentifier("label-\(n)")
                                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { labelHeight[n] = $0 }
                                    listenButton(n)
                                        .focused($barItem, equals: 10 + n)
                                        .accessibilityIdentifier("listen")
                                }
                                .padding(24)
                                // the tile's focus section spans its width, so a swipe up from the
                                // bar enters the tile above even when its label isn't straight
                                // above the focused button
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .focusSection()
                                // entering a tile, focus returns to its item focused last, the label
                                // at first, rather than to whichever is nearer
                                .defaultFocus($barItem, lastInTile[n] ?? n, priority: .userInitiated)
                                .opacity(controlsVisible ? 1 : 0)
                                .disabled(!controlsVisible)
                            }
                            .layoutValue(key: SlotKey.self, value: n)
                    }
                }
                // the bar shares the tiles' container, so the focus engine weighs labels and bar
                // together; as an overlay of the wall it found no route between them
                bar
                    // the bar's focus section spans the screen's width, so a swipe down from a
                    // label anywhere in the row above, not only one over the bar, enters it
                    .frame(maxWidth: .infinity)
                    .focusSection()
                    .position(x: geo.size.width / 2, y: barCentre(height: geo.size.height))
                    .opacity(controlsVisible ? 1 : 0)
                    .disabled(!controlsVisible)
            }
            .onChange(of: geo.size, initial: true) { _, size in
                model.resize(to: size)
                // a television starts on all four tiles, equal, until a layout is chosen
                if !model.hasChoice, let i = model.layouts.firstIndex(where: { $0.count == 4 && $0.large == 4 }) {
                    model.choose(index: i)
                }
            }
        }
        .background(.black)
        .ignoresSafeArea()
        .onPlayPauseCommand {
            model.toggleMute()
            reveal()
        }
        .onMoveCommand { _ in reveal() }
        // when the controls show, focus goes back to the control that had it last
        .defaultFocus($barItem, lastBarItem)
        // Menu steps back: from a label to the bar, from the bar to hiding the controls; with
        // the controls hidden, nil leaves it to the system, which goes to the Home screen
        .onExitCommand(perform: controlsVisible ? stepBack : nil)
        // hiding disables the focused control, and tvOS then leaves nothing focused, so no press
        // reaches the wall to wake it; focus is moved by hand, once the change has taken effect
        .onChange(of: controlsVisible) { _, on in
            barItem = on ? lastBarItem : Self.wake
        }
        .onChange(of: barItem) { _, item in
            if let item, item != Self.wake {
                lastBarItem = item
                if (1...4).contains(item % 10) { lastInTile[item % 10] = item }
            }
            // only a move within the shown bar is the viewer's; focus that the system settles on
            // while the bar hides isn't
            if controlsVisible { reveal() }
        }
        .onAppear {
            client.start()
            reveal()
        }
        // every tile's slot and frame: a new layout can keep the same slots
        .onChange(of: model.placements.map { [Double($0.slot), $0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height] }, initial: true) { sync() }
        .onChange(of: model.audible) { sync() }
        // tvOS pauses the players on the Home screen and resumes the app where it was, minutes
        // behind the live edge; stopping them there and starting fresh items on return keeps
        // every tile live
        // logs a tile whose video stands still without a stall notice, as the Mac does; in the
        // background the tiles aren't shown, and checkProgress does nothing for them
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            tiles.forEach { $0.checkProgress() }
        }
        .onChange(of: phase) { _, p in
            switch p {
            case .background:
                tiles.forEach { $0.setShown(false) }
                feed.view?.setPaused(true)
            case .active:
                sync()
                feed.view?.setPaused(false)
            default: break
            }
        }
        .alert(
            "The wall did not change",
            isPresented: Binding(get: { client.actionError != nil }, set: { if !$0 { client.actionError = nil } })
        ) {} message: {
            Text(client.actionError ?? "")
        }
        .sheet(isPresented: $settingsShown) {
            TVServerSettings(address: address, browser: browser)
        }
    }

    private var bar: some View {
        HStack(spacing: 24) {
            // a menu item must be a plain Text or Label; a Toggle gives the chosen layout the
            // menu's own checkmark
            Menu {
                ForEach(Array(model.layouts.enumerated()), id: \.offset) { i, l in
                    Toggle(WallModel.title(l), isOn: Binding(get: { model.index == i }, set: { if $0 { model.choose(index: i) } }))
                }
            } label: {
                Label("Layouts", systemImage: "rectangle.split.2x2")
            }
            // tvOS builds a menu's items once, at its first draw, when there are no layouts yet;
            // a new identity for each list of layouts rebuilds it
            .id(model.layouts.map(\.sig))
            .focused($barItem, equals: 0)
            .accessibilityIdentifier("layouts")
            let mute = model.muteItem
            Button { model.toggleMute() } label: {
                Label { Text(mute.title) } icon: { SpeakerSymbol(symbol: mute.symbol) }
            }
            .focused($barItem, equals: 5)
            .accessibilityIdentifier("speaker")
            Button { settingsShown = true } label: { Label("Server", systemImage: "server.rack") }
                .focused($barItem, equals: 6)
                .accessibilityIdentifier("server")
        }
        .labelStyle(.iconOnly)
    }

    /// Listen on a tile that isn't heard, Mute on the one that is; as tall as its label.
    private func listenButton(_ n: Int) -> some View {
        let heard = model.audible == n
        let title = heard ? "Mute" : "Listen"
        return Button { model.chooseAudio(n) } label: {
            TVListenGlyph(symbol: heard ? "speaker.wave.2.fill" : "speaker.slash", side: labelHeight[n] ?? 60)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }

    /// A tile's menu: its stream, Lock or Unlock, and Swap with More inside.
    private func tileMenu(_ n: Int) -> some View {
        let me = WallState.entry(for: n, in: client.state)
        let lock = WallState.lockItem(for: n, in: client.state)
        return Menu {
            Section(me.subtitle.map { "\(me.title) · \($0)" } ?? me.title) {
                Button { lock.action.map(client.send) } label: { Label(lock.title, systemImage: lock.symbol) }
                    .disabled(lock.action == nil)
                Menu {
                    SwapItems(slot: n, state: client.state, send: client.send)
                } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                }
            }
        } label: {
            TVTileLabel(entry: me)
        }
        // borderless: focus lifts and brightens the label alone, with no platter or outline
        .buttonStyle(.borderless)
    }

    /// The bar's one place in every layout: centred in the empty strip under the tiles of
    /// "1 large, 3 small", so in that layout it covers no video. Without that layout, it sits
    /// near the bottom.
    private func barCentre(height: CGFloat) -> CGFloat {
        guard let l = model.layouts.first(where: { $0.count == 4 && $0.large == 1 }),
              let bottom = l.streams.map({ $0.y + $0.h }).max(), bottom < height else { return height - 100 }
        return (bottom + height) / 2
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
        feed.view?.relayout()
    }

    private func stepBack() {
        if let item = barItem, (1...4).contains(item) || (11...14).contains(item) {
            barItem = 0
            reveal()
        } else {
            hideTask?.cancel()
            setControls(false)
        }
    }

    /// Shows the bar and labels, gives the bar focus, and restarts the countdown to hiding them.
    private func reveal() {
        setControls(true)
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.idleHide))
            // with no bar item focused, a menu or the settings sheet is open
            guard !Task.isCancelled, barItem != nil, !settingsShown else { return }
            setControls(false)
        }
    }

    private func setControls(_ on: Bool) {
        guard controlsVisible != on else { return }
        withAnimation(.easeOut(duration: on ? 0.15 : 0.4)) { controlsVisible = on }
    }
}

/// A tile's number, streamer and category.
struct TVTileLabel: View {
    let entry: WallState.SwapEntry
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "\(entry.tile).circle.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).fontWeight(.semibold)
                if let sub = entry.subtitle {
                    Text(sub).foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        // focused, the label turns to the system's light material and grows, so it reads from
        // across the room without an outline
        .background(focused ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.regularMaterial), in: .rect(cornerRadius: 16))
        .environment(\.colorScheme, focused ? .light : .dark)
        .scaleEffect(focused ? 1.12 : 1, anchor: .topLeading)
        .animation(.easeOut(duration: 0.15), value: focused)
        .accessibilityElement(children: .combine)
    }
}

/// A Listen button's symbol in a circle of the label's material, with the label's focus look.
struct TVListenGlyph: View {
    let symbol: String
    let side: CGFloat
    @Environment(\.isFocused) private var focused

    var body: some View {
        Image(systemName: symbol)
            .font(.callout)
            .frame(width: side, height: side)
            .background(focused ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.regularMaterial), in: .circle)
            .environment(\.colorScheme, focused ? .light : .dark)
            .scaleEffect(focused ? 1.12 : 1)
            .animation(.easeOut(duration: 0.15), value: focused)
    }
}

/// A tile's video in AVKit's own player view controller, with no controls, so the remote's
/// presses go to the wall rather than to a transport bar. SwiftUI's VideoPlayer shows controls.
struct VideoView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context _: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.videoGravity = .resizeAspect
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context _: Context) {
        if vc.player !== player { vc.player = player }
    }
}
