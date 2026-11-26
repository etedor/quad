import AppKit
import AVFoundation
import Zones

/// One of Quadlink's four tiles: a player that rebuilds itself on a stall, as QuadStream does.
final class Tile {
    let slot: Int
    let player = AVPlayer()
    let layer: AVPlayerLayer
    let label = CATextLayer()
    private var observers: [NSObjectProtocol] = []

    /// The tile's spill: its own picture, enlarged by this much and blurred, so its colours spill
    /// into the bars around it like light.
    static let spillScale = 1.3
    static let spillBlur = 80.0
    // the wash reaches this far beyond the tile, so the bars fill with colour instead of fading out
    static let washScale = 2.2
    // frames for the glow
    private var glowOut: AVPlayerItemVideoOutput?
    /// The newest frame `newFrame()` returned, kept for ticks when this tile has none.
    var lastFrame: CVPixelBuffer?

    /// The newest frame, if one arrived since the last call.
    func newFrame() -> CVPixelBuffer? {
        guard let out = glowOut else { return nil }
        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard out.hasNewPixelBuffer(forItemTime: t) else { return nil }
        return out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
    }

    private var status: NSKeyValueObservation?
    private var tracks: NSKeyValueObservation?
    private var audible = false

    /// Plays this tile's sound or not. A tile that isn't heard has its audio track switched off,
    /// so it isn't decoded at all; muting alone still decodes and resamples it.
    func setAudible(_ on: Bool) {
        audible = on
        player.isMuted = !on
        enableAudio()
    }

    private func enableAudio() {
        for t in player.currentItem?.tracks ?? [] where t.assetTrack?.mediaType == .audio {
            if t.isEnabled != audible { t.isEnabled = audible }
        }
    }

    var url: URL { URL(string: "https://quadlink.et42.net/streams/ll/\(slot)")! }

    init(slot: Int) {
        self.slot = slot
        layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        player.isMuted = true
        label.string = "\(slot)"
        label.fontSize = 13
        label.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
        label.foregroundColor = NSColor.white.cgColor
        label.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        label.cornerRadius = 3
        label.alignmentMode = .center
        layer.addSublayer(label)
        restart()
    }

    // the relay keeps every playlist live, so a fresh item resumes at its live edge
    private var shown = true

    /// Plays the tile or stops it entirely: a tile off screen neither downloads nor decodes. It
    /// comes back with a fresh item, which the relay starts at its live edge.
    func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if on {
            restart()
        } else {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            player.replaceCurrentItem(with: nil)
        }
    }

    func restart() {
        observers.forEach(NotificationCenter.default.removeObserver)
        let item = AVPlayerItem(url: url)
        // the decoder's own buffers, which Metal reads in place: no copy, no conversion
        let out = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(out)
        glowOut = out
        lastFrame = nil
        // spatial audio processing costs a few percent of a core on the audio thread
        item.allowedAudioSpatializationFormats = []
        observers = [
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
            ) { [weak self] _ in self?.restart() },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in self?.restart() },
        ]
        // a failed item (relay restarting, HTTP error) is retried after a pause
        status = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.restart() }
        }
        // HLS lists its tracks only once the stream loads, and again after a discontinuity
        tracks = item.observe(\.tracks) { [weak self] _, _ in self?.enableAudio() }
        player.replaceCurrentItem(with: item)
        player.play()
    }
}

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
///
/// The layouts button (top right) and the View menu choose a layout; the View menu also shows or
/// hides slots and mutes. Drag a tile onto another to rearrange; click a
/// smaller tile to promote it.
///
/// Audio follows the primary tile: the largest, which promoting a tile moves.
final class PlayerWall: NSView {
    private let tiles = (1...4).map(Tile.init)
    // the players draw into their own subview, so the controls added after it stay on top
    private let videos = NSView()
    // one capsule of Liquid Glass, as Finder's view switcher: the toggle, and the layouts as a
    // segmented control that opens beside it; the capsule's height is fixed, so it only widens
    private let controls = NSGlassEffectView()
    private let picker = NSSegmentedControl()
    private let divider = NSBox()
    // the wash under every spill: each tile's picture again, much larger, blurred and faint, so
    // the bars settle on the streams' colours instead of black
    private static let washBlur = 160.0
    // the glow's canvas resolution: the blurs leave no detail finer than this
    private static let pxPerPt = 0.1
    // the wash and spills of every lit tile, drawn by `glow` behind the tiles
    private let glowLayer = CALayer()
    private lazy var glow = GlowRenderer(
        washSigma: Float(Self.washBlur * Self.pxPerPt), spillSigma: Float(Tile.spillBlur * Self.pxPerPt)
    )
    private var link: CADisplayLink?
    private var lit: [(tile: Tile, frame: NSRect)] = []
    private let defaults = UserDefaults.standard

    private var order: [Int]
    private var hiddenSlots: Set<Int>
    // the smallest stream still worth watching on these displays, in points
    private let minWidth = 360.0
    private var current: (sig: String, kind: String)?
    private var layouts: [Layout] = []
    private var index = 0
    private var dragFrom: Int?
    private var dragged = false
    private var muted: Bool

    override init(frame: NSRect) {
        let saved = defaults.array(forKey: "order") as? [Int] ?? []
        order = Set(saved) == [1, 2, 3, 4] ? saved : [1, 2, 3, 4]
        hiddenSlots = Set(defaults.array(forKey: "hidden") as? [Int] ?? [])
        muted = defaults.bool(forKey: "muted")
        if let sig = defaults.string(forKey: "sig"), let kind = defaults.string(forKey: "kind") {
            current = (sig, kind)
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        videos.wantsLayer = true
        videos.frame = bounds
        videos.autoresizingMask = [.width, .height]
        addSubview(videos)
        // the glow lies under all tiles, so no tile's light falls on another tile
        glowLayer.contentsGravity = .resize
        videos.layer?.addSublayer(glowLayer)
        for t in tiles { videos.layer?.addSublayer(t.layer) }
        setUpControls()
    }

    // a view's display link follows the screen its window is on, so it starts once there is one
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    // room around the window for the wash's blur, which would otherwise stop at the window's edge
    private var glowMargin: Double { Self.washBlur * 2 }

    /// Redraws the glow when any lit tile has a new frame.
    @objc private func tick() {
        guard !glowLayer.isHidden, let glow else { return }
        var fresh = false
        for (t, _) in lit {
            if let f = t.newFrame() {
                t.lastFrame = f
                fresh = true
            }
        }
        guard fresh else { return }
        let k = Self.pxPerPt, m = glowMargin
        func px(_ r: NSRect) -> CGRect {
            CGRect(x: (r.minX + m) * k, y: (r.minY + m) * k, width: r.width * k, height: r.height * k)
        }
        let items = lit.compactMap { t, f -> GlowRenderer.Item? in
            guard let frame = t.lastFrame else { return nil }
            let reach = f.insetBy(dx: -f.width * (Tile.washScale - 1) / 2, dy: -f.height * (Tile.washScale - 1) / 2)
            let picture = f.insetBy(dx: -f.width * (Tile.spillScale - 1) / 2, dy: -f.height * (Tile.spillScale - 1) / 2)
            return GlowRenderer.Item(frame: frame, wash: px(reach), spill: px(picture))
        }
        let size = CGSize(width: ((bounds.width + 2 * m) * k).rounded(), height: ((bounds.height + 2 * m) * k).rounded())
        glow.render(items, size: size) { [weak self] surface in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self?.glowLayer.contents = surface
            CATransaction.commit()
        }
    }

    private static let capsuleHeight = 40.0

    // the web UI's --twitch purple; on dark, its lighter mix with white (--accent-ink there)
    static let purple = NSColor(name: "QuadlinkPurple") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0xBD / 255, green: 0x91 / 255, blue: 0xFF / 255, alpha: 1)
            : NSColor(srgbRed: 0x91 / 255, green: 0x47 / 255, blue: 0xFF / 255, alpha: 1)
    }

    private func setUpControls() {
        let toggle = NSButton(
            image: NSImage(systemSymbolName: "rectangle.split.2x2", accessibilityDescription: "Layouts")!,
            target: self, action: #selector(togglePicker(_:))
        )
        toggle.isBordered = false
        toggle.setButtonType(.pushOnPushOff)
        toggle.contentTintColor = .labelColor
        toggle.toolTip = "Layouts"
        toggle.symbolConfiguration = .init(pointSize: 15, weight: .regular)

        picker.trackingMode = .selectOne
        picker.selectedSegmentBezelColor = Self.purple
        picker.segmentStyle = .automatic
        picker.controlSize = .large
        picker.target = self
        picker.action = #selector(pickLayout)
        picker.isHidden = true

        // the divider sets the toggle apart from the choices, as Finder sets apart its last view
        divider.boxType = .separator
        divider.isHidden = true
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 22).isActive = true

        let row = NSStackView(views: [picker, divider, toggle])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)

        controls.contentView = row
        controls.cornerRadius = Self.capsuleHeight / 2
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        NSLayoutConstraint.activate([
            controls.heightAnchor.constraint(equalToConstant: Self.capsuleHeight),
            controls.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    @objc private func togglePicker(_ sender: NSButton) {
        picker.isHidden = sender.state == .off
        divider.isHidden = picker.isHidden
        sender.contentTintColor = sender.state == .on ? Self.purple : .labelColor
    }

    @objc private func pickLayout() {
        choose(picker.selectedSegment)
    }

    /// The layout's arrangement as a template image: the streams scaled as one to fit a fixed box
    /// and centred in it, without the bars around them, so every stream keeps its 16:9 shape while
    /// the icon ignores the window's size.
    private func thumbnail(_ l: Layout) -> NSImage {
        let box = NSSize(width: 22, height: 16)
        let x0 = l.streams.map(\.x).min()!, y0 = l.streams.map(\.y).min()!
        let bw = l.streams.map { $0.x + $0.w }.max()! - x0, bh = l.streams.map { $0.y + $0.h }.max()! - y0
        let scale = min(box.width / bw, box.height / bh)
        let dx = (box.width - bw * scale) / 2, dy = (box.height - bh * scale) / 2
        let image = NSImage(size: box, flipped: true) { _ in
            NSColor.black.setFill()
            for r in l.streams {
                let rect = NSRect(x: dx + (r.x - x0) * scale, y: dy + (r.y - y0) * scale, width: r.w * scale, height: r.h * scale)
                NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.2, yRadius: 1.2).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func refreshPicker() {
        if picker.segmentCount != layouts.count { picker.segmentCount = layouts.count }
        for (i, l) in layouts.enumerated() {
            picker.setImage(thumbnail(l), forSegment: i)
            picker.setWidth(44, forSegment: i)
        }
        markPicked()
    }

    private func markPicked() {
        if index < layouts.count { picker.selectedSegment = index }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeBackingProperties() {
        let scale = window?.backingScaleFactor ?? 2
        for t in tiles { t.label.contentsScale = scale }
    }

    override func layout() {
        super.layout()
        recompute()
    }

    private var visible: [Int] { order.filter { !hiddenSlots.contains($0) } }

    private func recompute() {
        layouts = rank(
            width: bounds.width, height: bounds.height, count: visible.count,
            options: LayoutOptions(minWidth: minWidth)
        )
        // keep the chosen layout through a resize: the same structure, else the same kind
        if let c = current {
            index = layouts.firstIndex { $0.sig == c.sig } ?? layouts.firstIndex { $0.kind == c.kind } ?? 0
        } else {
            index = 0
        }
        refreshPicker()
        apply()
    }

    /// Slot shown in each stream rectangle of the current layout, in the view's coordinates.
    private func placements() -> [(slot: Int, frame: NSRect)] {
        guard index < layouts.count else { return [] }
        let l = layouts[index]
        let shown = visible
        return zoneOrder(l).enumerated().map { rank, zi in
            let r = l.streams[zi]
            // the layout engine measures from the top; AppKit from the bottom
            return (shown[rank], NSRect(x: r.x, y: bounds.height - r.y - r.h, width: r.w, height: r.h))
        }
    }

    private func apply() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shown = placements()
        let placed = Dictionary(uniqueKeysWithValues: shown.map { ($0.slot, $0.frame) })
        let audible = muted ? nil : shown.first?.slot
        // glow is drawn only where it can be seen: beside a tile that touches a bar. Glow hidden
        // behind tiles still makes macOS composite the window on the GPU every frame, where with
        // none the videos go to the display hardware at almost no cost.
        let box = placed.values.reduce(placed.values.first ?? .zero) { $0.union($1) }
        let bars = (
            top: bounds.maxY - box.maxY > 1, bottom: box.minY - bounds.minY > 1,
            left: box.minX - bounds.minX > 1, right: bounds.maxX - box.maxX > 1
        )
        glowLayer.isHidden = !(bars.top || bars.bottom || bars.left || bars.right)
        glowLayer.frame = bounds.insetBy(dx: -glowMargin, dy: -glowMargin)
        lit = []
        for t in tiles {
            t.setAudible(t.slot == audible)
            t.setShown(placed[t.slot] != nil)
            guard let f = placed[t.slot] else {
                t.layer.isHidden = true
                continue
            }
            let lit = (bars.top && f.maxY >= box.maxY - 1) || (bars.bottom && f.minY <= box.minY + 1)
                || (bars.left && f.minX <= box.minX + 1) || (bars.right && f.maxX >= box.maxX - 1)
            if lit { self.lit.append((t, f)) }
            t.layer.isHidden = false
            t.layer.frame = f
            t.label.frame = CGRect(x: 8, y: f.height - 26, width: 24, height: 18)
        }
        CATransaction.commit()
    }

    private func choose(_ i: Int) {
        guard !layouts.isEmpty else { return }
        index = (i + layouts.count) % layouts.count
        current = (layouts[index].sig, layouts[index].kind)
        defaults.set(current?.sig, forKey: "sig")
        defaults.set(current?.kind, forKey: "kind")
        markPicked()
        apply()
    }

    private func swapSlots(_ a: Int, _ b: Int) {
        guard let i = order.firstIndex(of: a), let j = order.firstIndex(of: b), i != j else { return }
        order.swapAt(i, j)
        defaults.set(order, forKey: "order")
        apply()
    }

    private func slot(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return placements().first { $0.frame.contains(p) }?.slot
    }

    override func mouseDown(with event: NSEvent) {
        dragFrom = slot(at: event)
        dragged = false
    }

    override func mouseDragged(with _: NSEvent) { dragged = true }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil }
        guard let from = dragFrom else { return }
        if dragged {
            if let to = slot(at: event) { swapSlots(from, to) }
        } else if let primary = visible.first, from != primary {
            swapSlots(from, primary)
        }
    }

    // the View menu's actions; each reaches this view through the responder chain

    @objc func chooseLayout(_ sender: NSMenuItem) { choose(sender.tag) }

    @objc func toggleSlot(_ sender: NSMenuItem) {
        let s = sender.tag
        if hiddenSlots.contains(s) { hiddenSlots.remove(s) } else { hiddenSlots.insert(s) }
        defaults.set(Array(hiddenSlots), forKey: "hidden")
        recompute()
    }

    @objc func toggleMute(_: Any?) {
        muted.toggle()
        defaults.set(muted, forKey: "muted")
        apply()
    }

    /// "1 large, 3 small", "4 equal" and so on: what a layout offers, for its menu item.
    private func title(_ l: Layout) -> String {
        if l.count == 1 { return "1 stream" }
        if l.large == l.count { return "\(l.count) equal" }
        return "\(l.large) large, \(l.count - l.large) small"
    }
}

extension PlayerWall: NSMenuItemValidation, NSMenuDelegate {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleSlot(_:)):
            item.state = hiddenSlots.contains(item.tag) ? .off : .on
        case #selector(toggleMute(_:)):
            item.state = muted ? .on : .off
        case #selector(chooseLayout(_:)):
            item.state = item.tag == index ? .on : .off
        default:
            break
        }
        return true
    }

    /// Rebuilds the Layouts submenu as it opens, from the current window.
    func menuNeedsUpdate(_ menu: NSMenu) {
        switch menu.title {
        case "Layouts":
            menu.removeAllItems()
            for (i, l) in layouts.enumerated() {
                let item = NSMenuItem(title: title(l), action: #selector(chooseLayout(_:)), keyEquivalent: "")
                item.tag = i
                item.image = thumbnail(l)
                menu.addItem(item)
            }
        default:
            break
        }
    }
}
