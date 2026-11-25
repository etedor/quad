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
    private var status: NSKeyValueObservation?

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
    func restart() {
        observers.forEach(NotificationCenter.default.removeObserver)
        let item = AVPlayerItem(url: url)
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
        player.replaceCurrentItem(with: item)
        player.play()
    }
}

/// The window's content: Quadlink's tiles arranged by the ranked layouts for its size.
///
/// The layouts button (top right) and the View menu choose a layout; the View menu also shows or
/// hides slots, mutes and sets the minimum width. Drag a tile onto another to rearrange; click a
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
    private let defaults = UserDefaults.standard

    private var order: [Int]
    private var hiddenSlots: Set<Int>
    private var minWidth: Double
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
        minWidth = defaults.object(forKey: "minWidth") as? Double ?? 480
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
        for t in tiles { videos.layer?.addSublayer(t.layer) }
        setUpControls()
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

    /// The layout's zones drawn small, in the window's shape, as a template image.
    private func thumbnail(_ l: Layout) -> NSImage {
        let h = 16.0
        let w = min(max(h * bounds.width / max(bounds.height, 1), 10), 30)
        let sx = w / bounds.width, sy = h / bounds.height
        let image = NSImage(size: NSSize(width: w, height: h), flipped: true) { _ in
            NSColor.black.setFill()
            for r in l.streams {
                let rect = NSRect(x: r.x * sx, y: r.y * sy, width: r.w * sx, height: r.h * sy).insetBy(dx: 0.6, dy: 0.6)
                NSBezierPath(roundedRect: rect, xRadius: 1.2, yRadius: 1.2).fill()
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
        for t in tiles {
            t.player.isMuted = t.slot != audible
            guard let f = placed[t.slot] else {
                t.layer.isHidden = true
                continue
            }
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

    static let widths: [Double] = [320, 360, 400, 480, 560, 640, 720]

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

    @objc func setMinimumWidth(_ sender: NSMenuItem) { setMinWidth(Double(sender.tag)) }
    @objc func narrowerMinimum(_: Any?) { setMinWidth(minWidth - 20) }
    @objc func widerMinimum(_: Any?) { setMinWidth(minWidth + 20) }

    private func setMinWidth(_ w: Double) {
        minWidth = max(240, w)
        defaults.set(minWidth, forKey: "minWidth")
        recompute()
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
        case #selector(setMinimumWidth(_:)):
            item.state = Double(item.tag) == minWidth ? .on : .off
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
