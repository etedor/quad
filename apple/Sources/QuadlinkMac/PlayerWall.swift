import AppKit
import AVFoundation
import os
import Zones

/// One of Quadlink's four tiles: a player that rebuilds itself on a stall, as QuadStream does.
final class Tile {
    let slot: Int
    let player = AVPlayer()
    let layer: AVPlayerLayer
    private var observers: [NSObjectProtocol] = []
    // `log show --predicate 'subsystem == "net.et42.quadlink"'` reads a tile's history; notice level
    // keeps it on disk, where info would live only in memory
    private static let log = Logger(subsystem: "net.et42.quadlink", category: "tile")
    private var waiting: NSKeyValueObservation?
    // the playback time last seen advancing, and when; for the still-video check
    private var progress: (time: Double, at: Date) = (0, Date())
    private var reportedStill = false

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
        waiting = player.observe(\.timeControlStatus) { [slot] player, _ in
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            Self.log.notice("slot \(slot) player \(state, privacy: .public) reason \(reason, privacy: .public)")
        }
        restart("start")
    }

    // the relay keeps every playlist live, so a fresh item resumes at its live edge
    private var shown = true

    /// Plays the tile or stops it entirely: a tile off screen neither downloads nor decodes. It
    /// comes back with a fresh item, which the relay starts at its live edge.
    func setShown(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        if on {
            restart("shown")
        } else {
            Self.log.notice("slot \(self.slot) stopped: hidden")
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            player.replaceCurrentItem(with: nil)
        }
    }

    func restart(_ why: String) {
        observers.forEach(NotificationCenter.default.removeObserver)
        if let old = player.currentItem, let a = old.accessLog()?.events.last {
            Self.log.notice(
                "slot \(self.slot) replacing item: \(why, privacy: .public); last access: \(a.numberOfStalls) stalls, \(a.numberOfBytesTransferred) bytes, \(a.numberOfMediaRequests) requests, \(a.segmentsDownloadedDuration, format: .fixed(precision: 1)) s downloaded"
            )
        } else {
            Self.log.notice("slot \(self.slot) new item: \(why, privacy: .public)")
        }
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
            ) { [weak self] _ in self?.restart("stalled") },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                self?.restart("failed to play to end: \(error.map { "\($0.domain) \($0.code)" } ?? "no error")")
            },
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry, object: item, queue: .main
            ) { [slot] _ in
                guard let e = item.errorLog()?.events.last else { return }
                Self.log.notice("slot \(slot) error log: \(e.errorStatusCode) \(e.errorDomain, privacy: .public) \(e.errorComment ?? "", privacy: .public)")
            },
        ]
        // a failed item (relay restarting, HTTP error) is retried after a pause
        status = item.observe(\.status) { [weak self, slot] item, _ in
            let state = ["unknown", "ready", "failed"][item.status.rawValue]
            Self.log.notice("slot \(slot) item \(state, privacy: .public) \(item.error.map { "\($0)" } ?? "", privacy: .public)")
            guard item.status == .failed else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.restart("failed, retrying") }
        }
        // HLS lists its tracks only once the stream loads, and again after a discontinuity
        tracks = item.observe(\.tracks) { [weak self] _, _ in self?.enableAudio() }
        player.replaceCurrentItem(with: item)
        player.play()
        progress = (0, Date())
        reportedStill = false
    }

    /// Logs once when a playing tile's time has stood still for `limit` seconds, and again when
    /// it moves; it changes nothing, so the log shows whether AVFoundation ever freezes silently.
    func checkProgress(limit: TimeInterval = 10) {
        guard shown, let item = player.currentItem else { return }
        let t = item.currentTime().seconds
        if t.isFinite, t != progress.time {
            if reportedStill { Self.log.notice("slot \(self.slot) video moving again at \(t, format: .fixed(precision: 1)) s") }
            progress = (t, Date())
            reportedStill = false
        } else if !reportedStill, Date().timeIntervalSince(progress.at) >= limit {
            reportedStill = true
            let state = ["paused", "waiting", "playing"][player.timeControlStatus.rawValue]
            Self.log.error(
                "slot \(self.slot) video still for \(limit, format: .fixed(precision: 0)) s: player \(state, privacy: .public), reason \(self.player.reasonForWaitingToPlay?.rawValue ?? "-", privacy: .public), item \(["unknown", "ready", "failed"][item.status.rawValue], privacy: .public), buffer empty \(item.isPlaybackBufferEmpty), likely to keep up \(item.isPlaybackLikelyToKeepUp)"
            )
        }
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
    // the control bar: one glass capsule holding either the main buttons or, in their place, a
    // close button and one row of choices
    private let bar = NSGlassEffectView()
    // Close is a section of its own, as the HIG asks: a glass circle beside the bar, in one
    // container so the two pieces of glass merge as it appears
    private let controls = NSGlassEffectContainerView()
    private var closeButton: NSButton!
    private var layoutsButton: NSButton!
    private var speakerButton: NSButton!
    private var mainButtons: NSStackView!
    private let picker = NSSegmentedControl()
    private let speakers = NSSegmentedControl()
    private enum Row { case layouts, audio }
    private var openRow: Row?
    private var barWidth: NSLayoutConstraint!
    // the bar fades out after this long without pointer movement, as playback controls do
    private static let idleHide = 3.0
    private var hideTimer: Timer?
    private var pointerOverBar = false
    private var lastPointer: NSPoint?
    private static let barInset = 14.0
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
    // each tile's slot number as a glass button: it shows and hides with the bar, and opens the
    // menu that swaps this tile's stream with another
    private var numbers: [Int: NSButton] = [:]
    private static let numberInset = 10.0
    private var dragFrom: Int?
    private var dragged = false
    // the one tile heard, or none; muting remembers it for unmuting
    private var audibleSlot: Int?
    private var lastAudible = 1

    override init(frame: NSRect) {
        let saved = defaults.array(forKey: "order") as? [Int] ?? []
        order = Set(saved) == [1, 2, 3, 4] ? saved : [1, 2, 3, 4]
        hiddenSlots = Set(defaults.array(forKey: "hidden") as? [Int] ?? [])
        let heard = defaults.integer(forKey: "audible")
        audibleSlot = (1...4).contains(heard) ? heard : nil
        lastAudible = audibleSlot ?? 1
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
        let check = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tiles.forEach { $0.checkProgress() } }
        RunLoop.main.add(check, forMode: .common)
        for slot in 1...4 {
            let b = NSButton(title: "\(slot)", target: self, action: #selector(openSwapMenu(_:)))
            b.bezelStyle = .glass
            b.borderShape = .circle
            b.controlSize = .large
            b.tag = slot
            b.toolTip = "Swap Slot \(slot)"
            b.setAccessibilityLabel("Slot \(slot)")
            // a menu opens on mouse-down, as pull-down menus do
            b.sendAction(on: .leftMouseDown)
            addSubview(b, positioned: .below, relativeTo: controls)
            numbers[slot] = b
        }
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

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: self, action: action)
        b.isBordered = false
        b.contentTintColor = .labelColor
        b.toolTip = label
        b.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        b.imagePosition = .imageLeading
        b.title = ""
        return b
    }

    private func setUpControls() {
        layoutsButton = button("rectangle.split.2x2", "Layouts", #selector(openLayouts))
        speakerButton = button("speaker.wave.2", "Audio", #selector(openAudio))
        mainButtons = NSStackView(views: [layoutsButton, speakerButton])
        mainButtons.spacing = 18

        picker.trackingMode = .selectOne
        picker.selectedSegmentBezelColor = Self.purple
        picker.segmentStyle = .automatic
        picker.controlSize = .large
        picker.target = self
        picker.action = #selector(pickLayout)

        speakers.segmentCount = 4
        speakers.trackingMode = .selectAny
        speakers.selectedSegmentBezelColor = Self.purple
        speakers.segmentStyle = .automatic
        speakers.controlSize = .large
        speakers.target = self
        speakers.action = #selector(pickAudio)
        for i in 0..<4 {
            speakers.setLabel("\(i + 1)", forSegment: i)
            speakers.setWidth(44, forSegment: i)
            speakers.setToolTip("Hear tile \(i + 1)", forSegment: i)
        }

        closeButton = NSButton(
            image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")!,
            target: self, action: #selector(closeRow)
        )
        closeButton.bezelStyle = .glass
        closeButton.borderShape = .circle
        closeButton.controlSize = .extraLarge
        closeButton.toolTip = "Close"
        closeButton.isHidden = true

        let holder = NSStackView(views: [mainButtons])
        holder.edgeInsets = NSEdgeInsets(top: 0, left: Self.barInset, bottom: 0, right: Self.barInset)
        // the capsule's width animates on its own; the stack mustn't hold it open meanwhile
        holder.setClippingResistancePriority(.defaultLow, for: .horizontal)
        bar.contentView = holder
        bar.cornerRadius = Self.capsuleHeight / 2
        bar.translatesAutoresizingMaskIntoConstraints = false
        let content = NSStackView(views: [closeButton, bar])
        content.spacing = 8
        content.alignment = .centerY
        controls.contentView = content
        controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        addSubview(controls)
        barWidth = bar.widthAnchor.constraint(equalToConstant: mainButtons.fittingSize.width + 2 * Self.barInset)
        NSLayoutConstraint.activate([
            barWidth,
            bar.heightAnchor.constraint(equalToConstant: Self.capsuleHeight),
            // the bar stays centred; Close attaches to its leading side, as a toolbar's leading
            // section sits beside its centre controls
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        refreshSpeakers()
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        ))
        revealBar()
    }

    override func mouseMoved(with event: NSEvent) {
        // AppKit also sends moves when the content under a still pointer changes, as fading
        // controls do; only a pointer that went somewhere reveals the bar
        let p = convert(event.locationInWindow, from: nil)
        guard p != lastPointer else { return }
        lastPointer = p
        pointerOverBar = controls.frame.insetBy(dx: -8, dy: -8).contains(p)
        revealBar()
    }

    override func mouseExited(with _: NSEvent) {
        pointerOverBar = false
        hideTimer?.invalidate()
        if openRow == nil { fadeBar(in: false) }
    }

    override func keyDown(with event: NSEvent) {
        revealBar()
        super.keyDown(with: event)
    }

    /// Shows the bar and restarts the countdown to hiding it; an open row or a pointer on the bar
    /// keeps it up.
    private func revealBar() {
        fadeBar(in: true)
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: Self.idleHide, repeats: false) { [weak self] _ in
            guard let self, self.openRow == nil, !self.pointerOverBar else { return }
            self.fadeBar(in: false)
        }
    }

    private func fadeBar(in visible: Bool) {
        let shown = Set(placements().map(\.slot))
        // the window's close, minimize and zoom buttons hide with the controls, as QuickTime's do
        let titleButtons = window?.standardWindowButton(.closeButton)?.superview
        let views = [controls] + numbers.filter { shown.contains($0.key) }.map(\.value) + [titleButtons].compactMap { $0 }
        if visible { views.forEach { $0.isHidden = false } }
        guard controls.alphaValue != (visible ? 1 : 0) else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = visible ? 0.15 : 0.4
            views.forEach { $0.animator().alphaValue = visible ? 1 : 0 }
        }, completionHandler: { [weak self] in
            // faded controls mustn't keep taking clicks meant for the tiles
            guard let self, !visible, self.controls.alphaValue == 0 else { return }
            views.forEach { $0.isHidden = true }
        })
    }

    @objc private func openLayouts() { show(.layouts) }
    @objc private func openAudio() { show(.audio) }
    @objc private func closeRow() {
        show(nil)
        revealBar()
    }

    // Escape backs out of an open row
    override func cancelOperation(_ sender: Any?) {
        if openRow != nil { closeRow() } else { super.cancelOperation(sender) }
    }

    /// Puts a row of choices in the bar in place of the main buttons, or the main buttons back:
    /// the old contents fade out, the glass stretches to the new width, the new contents fade in.
    private func show(_ row: Row?) {
        openRow = row
        guard let holder = bar.contentView as? NSStackView, let old = holder.views.first else { return }
        let next: NSView = row.map { $0 == .layouts ? picker : speakers } ?? mainButtons
        if row != nil { window?.makeFirstResponder(self) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            old.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            next.alphaValue = 0
            holder.setViews([next], in: .leading)
            let width = next.fittingSize.width + 2 * Self.barInset
            // with Reduce Motion the glass changes width at once and only the contents fade
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if still {
                self.barWidth.constant = width
                self.closeButton.isHidden = row == nil
                self.layoutSubtreeIfNeeded()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = still ? 0.15 : 0.3
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                ctx.allowsImplicitAnimation = true
                if !still {
                    self.barWidth.animator().constant = width
                    self.closeButton.animator().isHidden = row == nil
                    self.layoutSubtreeIfNeeded()
                }
                next.animator().alphaValue = 1
            }
        })
    }

    /// Makes `slot` the one tile heard, or silences all with nil.
    private func setAudible(_ slot: Int?) {
        audibleSlot = slot
        if let slot { lastAudible = slot }
        defaults.set(slot ?? 0, forKey: "audible")
        refreshSpeakers()
        apply()
    }

    @objc private func pickAudio() {
        // selectAny reports a click as a selection change: the one now selected that wasn't, else silence
        let clicked = (0..<4).first { speakers.isSelected(forSegment: $0) && $0 + 1 != audibleSlot }
        setAudible(clicked.map { $0 + 1 })
    }

    private func refreshSpeakers() {
        for i in 0..<4 {
            let on = audibleSlot == i + 1
            speakers.setSelected(on, forSegment: i)
            speakers.setEnabled(!hiddenSlots.contains(i + 1), forSegment: i)
        }
        speakerButton?.image = NSImage(systemSymbolName: audibleSlot == nil ? "speaker.slash" : "speaker.wave.2",
                                      accessibilityDescription: "Audio")
        speakerButton?.title = audibleSlot.map { "\($0)" } ?? ""
        if openRow == nil, let mainButtons, let barWidth {
            barWidth.constant = mainButtons.fittingSize.width + 2 * Self.barInset
        }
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
        image.accessibilityDescription = title(l)
        return image
    }

    private func refreshPicker() {
        if picker.segmentCount != layouts.count { picker.segmentCount = layouts.count }
        for (i, l) in layouts.enumerated() {
            picker.setImage(thumbnail(l), forSegment: i)
            picker.setToolTip(title(l), forSegment: i)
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

    private func apply(animated: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.3)
        let shown = placements()
        let placed = Dictionary(uniqueKeysWithValues: shown.map { ($0.slot, $0.frame) })
        // a hidden slot can't be heard
        let audible = audibleSlot.flatMap { placed[$0] == nil ? nil : $0 }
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
            let number = numbers[t.slot]
            guard let f = placed[t.slot] else {
                t.layer.isHidden = true
                number?.isHidden = true
                continue
            }
            if let number {
                // a glass circle reports a frame narrower than the circle it draws (21 x 28 at large
                // size), so a square frame keeps the inset equal on both edges
                let side = max(number.fittingSize.width, number.fittingSize.height)
                // top-trailing, clear of the title bar's buttons at the window's top-leading corner
                let target = NSRect(x: f.maxX - Self.numberInset - side, y: f.maxY - Self.numberInset - side, width: side, height: side)
                if animated { number.animator().frame = target } else { number.frame = target }
                number.isHidden = controls.isHidden
                number.alphaValue = controls.alphaValue
            }
            let lit = (bars.top && f.maxY >= box.maxY - 1) || (bars.bottom && f.minY <= box.minY + 1)
                || (bars.left && f.minX <= box.minX + 1) || (bars.right && f.maxX >= box.maxX - 1)
            if lit { self.lit.append((t, f)) }
            t.layer.isHidden = false
            t.layer.frame = f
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

    /// Trades the places of two slots on this Mac: their positions in the order, and whether each
    /// is hidden, so the layout keeps its number of tiles.
    private func swapSlots(_ a: Int, _ b: Int) {
        guard let i = order.firstIndex(of: a), let j = order.firstIndex(of: b), i != j else { return }
        let before = Set(placements().map(\.slot))
        order.swapAt(i, j)
        defaults.set(order, forKey: "order")
        if hiddenSlots.contains(a) != hiddenSlots.contains(b) {
            for slot in [a, b] {
                if hiddenSlots.contains(slot) { hiddenSlots.remove(slot) } else { hiddenSlots.insert(slot) }
            }
            defaults.set(Array(hiddenSlots), forKey: "hidden")
            refreshSpeakers()
        }
        // the audible stream leaving the screen hands its sound to the stream that takes its tile
        if let heard = audibleSlot, before.contains(heard), let other = [a, b].first(where: { $0 != heard }),
           [a, b].contains(heard), !Set(placements().map(\.slot)).contains(heard) {
            setAudible(other)
        }
        apply(animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// The menu a tile's number opens: the other three slots, in slot order, each choosing the
    /// stream to swap into this tile.
    private func swapMenu(for slot: Int, header: Bool) -> NSMenu {
        let menu = NSMenu()
        if header { menu.addItem(.sectionHeader(title: "Swap Slot \(slot) With")) }
        let shown = Set(placements().map(\.slot))
        for other in (1...4) where other != slot {
            let item = NSMenuItem(title: "Slot \(other)", action: #selector(swapFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: "\(other).circle.fill", accessibilityDescription: nil)
            item.representedObject = [slot, other]
            if hiddenSlots.contains(other) { item.subtitle = "Hidden" } else if !shown.contains(other) { item.subtitle = "Not Shown" }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func openSwapMenu(_ sender: NSButton) {
        sender.highlight(true)
        swapMenu(for: sender.tag, header: true)
            .popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        sender.highlight(false)
        revealBar()
    }

    @objc private func swapFromMenu(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Int], pair.count == 2 else { return }
        swapSlots(pair[0], pair[1])
    }

    private func slot(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return placements().first { $0.frame.contains(p) }?.slot
    }

    override func mouseDown(with event: NSEvent) {
        dragFrom = slot(at: event)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        dragged = true
        revealBar()
        let target = slot(at: event)
        for (slot, b) in numbers { b.highlight(dragFrom != nil && slot == target && slot != dragFrom) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragFrom = nil }
        numbers.values.forEach { $0.highlight(false) }
        guard let from = dragFrom, dragged, let to = slot(at: event) else { return }
        swapSlots(from, to)
    }

    // the View menu's actions; each reaches this view through the responder chain

    @objc func chooseLayout(_ sender: NSMenuItem) { choose(sender.tag) }

    @objc func toggleSlot(_ sender: NSMenuItem) {
        let s = sender.tag
        if hiddenSlots.contains(s) { hiddenSlots.remove(s) } else { hiddenSlots.insert(s) }
        defaults.set(Array(hiddenSlots), forKey: "hidden")
        refreshSpeakers()
        recompute()
    }

    @objc func chooseAudio(_ sender: NSMenuItem) {
        setAudible(audibleSlot == sender.tag ? nil : sender.tag)
    }

    @objc func toggleMute(_: Any?) {
        setAudible(audibleSlot == nil ? lastAudible : nil)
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
        case #selector(chooseAudio(_:)):
            item.state = audibleSlot == item.tag ? .on : .off
            return !hiddenSlots.contains(item.tag)
        case #selector(toggleMute(_:)):
            item.state = audibleSlot == nil ? .on : .off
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
        case "Swap":
            menu.removeAllItems()
            for (slot, _) in placements() {
                let item = NSMenuItem(title: "Slot \(slot)", action: nil, keyEquivalent: "")
                item.submenu = swapMenu(for: slot, header: false)
                menu.addItem(item)
            }
        default:
            break
        }
    }
}

