import AVFoundation
import CoreGraphics
import Foundation
import IOSurface
import QuartzCore

/// What the glow draws from: the lit tiles, every shown tile with bars cropped, and the view's
/// size, kept current by the wall.
public final class GlowFeed {
    /// Each lit tile, and its sides that face a strip.
    public private(set) var lit: [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>)] = []
    /// With bars cropped, every shown tile and its slot; which of them give light follows their
    /// active areas, so the glow works it out each frame.
    public private(set) var shown: [(tile: TileModel, frame: CGRect)] = []
    public private(set) var cropBars = false
    public let areas = ActiveAreas()
    public private(set) var size: CGSize = .zero
    // SwiftUI doesn't observe the feed, so a change reaches the glow through its view directly
    public var relayout: (() -> Void)?
    public var pause: ((Bool) -> Void)?

    public init() {}

    /// Takes the wall's tiles in their slots, in top-left points.
    public func update(_ placements: [(slot: Int, frame: CGRect)], tiles: [TileModel], size: CGSize, cropBars: Bool) {
        self.size = size
        let sides = Dictionary(uniqueKeysWithValues: GlowGeometry.edges(placements, in: size).map { ($0.slot, $0.sides) })
        lit = GlowGeometry.lit(placements, in: size).map { (tiles[$0.slot - 1], $0.frame, sides[$0.slot] ?? []) }
        shown = placements.map { (tiles[$0.slot - 1], $0.frame) }
        self.cropBars = cropBars
        areas.snaps = cropBars
        relayout?()
    }

    /// Reads each shown tile's bars, for the glow and the crop; the wall calls it once a second.
    /// A tile the glow draws already has its newest frame taken; the others give theirs here.
    public func readActiveAreas() {
        areas.readInBackground(shown.compactMap { t, _ in
            if let f = t.newFrame() { t.lastFrame = f }
            return t.lastFrame.map { (t.slot, $0, t.framesTaken) }
        })
    }

    /// What gives light this frame: each tile with its picture's frame, the sides it lights, and,
    /// with bars cropped, its slot and the slot's sides that face a strip.
    func emitters(at now: Date) -> [(tile: TileModel, frame: CGRect, sides: Set<GlowGeometry.Side>, slot: (CGRect, Set<GlowGeometry.Side>)?)] {
        guard cropBars else { return lit.map { ($0.tile, $0.frame, $0.sides, nil) } }
        let tiles = Dictionary(uniqueKeysWithValues: shown.map { ($0.tile.slot, $0.tile) })
        let placed = shown.map { (slot: $0.tile.slot, frame: $0.frame, active: areas.current($0.tile.slot, at: now)) }
        return GlowGeometry.emitters(placed, in: size).compactMap { e in
            tiles[e.slot].map { ($0, e.picture, e.sides, (e.frame, e.slotSides)) }
        }
    }
}

/// Draws the glow into a host view's layer: the wall's glow, and each cropped tile's own glow
/// over it in its bars. The Mac's and the UIKit glow views host it.
public final class GlowLayers {
    private let feed: GlowFeed
    private weak var host: CALayer?
    // a host whose y runs down from the top, as UIKit's; AppKit's runs up
    private let flipped: Bool
    // GlowRenderer hands back an IOSurface, which a plain layer shows as its contents
    private let glowLayer = CALayer()
    /// Each cropped tile's own glow, by slot, masked to its bars at the screen's resolution: the
    /// canvas is 10 pt a pixel, so a switch on it would blur the slot's edge.
    private var barLayers: [Int: (glow: CALayer, mask: CAShapeLayer)] = [:]
    private lazy var renderer: GlowRenderer? = GlowRenderer(
        washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
        spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
    )
    /// How many display frames ahead the glow is made. Like the video, it's made early from the
    /// frames due then, which the decoder already has, and shown at that display frame: shown
    /// when the GPU finished, it landed a frame early or late whenever the GPU's time varied.
    static let ahead = 2.0
    /// Glow frames made and waiting for their display frame, oldest first.
    private var made: [(due: CFTimeInterval, wall: IOSurface, own: [(slot: Int, bars: [CGRect], glow: IOSurface)])] = []
    /// The display link's last target: a glow frame due by then is late, and shows at once.
    private var shownUpTo = 0.0
    /// When a lit tile last had a new frame.
    private var lastFresh = Date.distantPast
    /// How long the glow keeps drawing after the newest frame: an active area's move still
    /// changes it, at the display's rate whatever the streams' rate.
    static let settling: TimeInterval = 1

    /// How far ahead of the players' clock their video reaches the screen. On tvOS and iOS it
    /// shows early by the audio output's latency, so lips stay in sync with the sound: 80 ms over
    /// HDMI on the Apple TVs, where by the clock alone the glow trailed the picture by that much.
    private var videoAhead: CFTimeInterval = 0
    private var routeWatch: NSObjectProtocol?

    public init(feed: GlowFeed, host: CALayer, flipped: Bool) {
        self.feed = feed
        self.host = host
        self.flipped = flipped
        #if os(iOS) || os(tvOS)
        videoAhead = AVAudioSession.sharedInstance().outputLatency
        routeWatch = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.videoAhead = AVAudioSession.sharedInstance().outputLatency
        }
        #endif
        glowLayer.contentsGravity = .resize
        host.addSublayer(glowLayer)
    }

    /// Frames the glow for the host's bounds: the canvas reaches a margin past them for the blur.
    public func layout() {
        guard let host else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let m = GlowGeometry.margin
        glowLayer.frame = host.bounds.insetBy(dx: -m, dy: -m)
        glowLayer.isHidden = feed.lit.isEmpty && !feed.cropBars
        CATransaction.commit()
    }

    /// Redraws the glow when any lit tile has a new frame, and on every display frame for a while
    /// after; the host calls it on each display frame.
    /// `target` is the display link's target timestamp, `period` its frame duration.
    public func tick(target: CFTimeInterval = CACurrentMediaTime(), period: CFTimeInterval = 1.0 / 60) {
        let now = Date()
        let lit = feed.emitters(at: now)
        glowLayer.isHidden = lit.isEmpty
        if lit.isEmpty, !barLayers.isEmpty {
            barLayers.values.forEach { $0.glow.removeFromSuperlayer() }
            barLayers = [:]
        }
        guard !lit.isEmpty, let renderer else { return }
        present(by: target, period: period)
        var fresh = false
        let due = target + Self.ahead * period
        for (t, _, _, _) in lit {
            if let f = t.newFrame(at: due + videoAhead) {
                t.lastFrame = f
                fresh = true
            }
        }
        if fresh { lastFresh = now }
        guard fresh || now.timeIntervalSince(lastFresh) < Self.settling else { return }
        let size = feed.size
        var items: [GlowRenderer.Item] = []
        // a cropped tile's bars show its own glow, the wall's less its neighbours'
        var own: [Int: (slot: Int, bars: [CGRect])] = [:]
        for (t, f, sides, slot) in lit {
            guard let frame = t.lastFrame else { continue }
            let r = GlowGeometry.rects(for: f, in: size)
            if let s = slot?.0, f != s { own[items.count] = (t.slot, GlowGeometry.bars(slot: s, picture: f)) }
            items.append(GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill,
                                           tile: GlowGeometry.onCanvas(f, in: size), sides: sides,
                                           active: feed.areas.current(t.slot, at: now + (due - target)),
                                           slot: slot.map { (GlowGeometry.onCanvas($0.0, in: size), $0.1) }))
        }
        renderer.render(items, size: GlowGeometry.canvas(for: size), own: Array(own.keys)) { [weak self] surface, mine in
            guard let self else { return }
            let frame = (due: due, wall: surface, own: own.compactMap { i, o in mine[i].map { (o.slot, o.bars, $0) } })
            if due <= self.shownUpTo + period / 2 {
                self.show(wall: frame.wall, own: frame.own)
            } else {
                self.made.append(frame)
            }
        }
    }

    /// Shows the newest glow frame due at `target`, in the display link's tick for it, so it
    /// lands with the video frames due then; older ones are dropped.
    private func present(by target: CFTimeInterval, period: CFTimeInterval) {
        shownUpTo = target
        guard let i = made.lastIndex(where: { $0.due <= target + period / 2 }) else { return }
        show(wall: made[i].wall, own: made[i].own)
        made.removeFirst(i + 1)
    }

    /// Shows the wall's glow, and each cropped tile's own glow over it in its bars.
    public func show(wall surface: IOSurface, own: [(slot: Int, bars: [CGRect], glow: IOSurface)]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.contents = surface
        for o in own { showBars(slot: o.slot, bars: o.bars, glow: o.glow) }
        let shown = Set(own.map(\.slot))
        for slot in barLayers.keys where !shown.contains(slot) {
            barLayers[slot]?.glow.removeFromSuperlayer()
            barLayers[slot] = nil
        }
        CATransaction.commit()
    }

    /// Shows a tile's own glow over the wall's, framed as the wall's and masked to its bars.
    private func showBars(slot: Int, bars: [CGRect], glow surface: IOSurface) {
        guard let host else { return }
        let layers = barLayers[slot] ?? {
            let glow = CALayer(), mask = CAShapeLayer()
            glow.contentsGravity = .resize
            // the own glow is translucent: over black, as the window is, it replaces the wall's
            // glow in the bars rather than adding to it, neighbours' light and all
            glow.backgroundColor = CGColor(gray: 0, alpha: 1)
            glow.mask = mask
            host.addSublayer(glow)
            barLayers[slot] = (glow, mask)
            return (glow, mask)
        }()
        let m = GlowGeometry.margin, bounds = host.bounds
        layers.glow.frame = bounds.insetBy(dx: -m, dy: -m)
        layers.glow.contents = surface
        layers.mask.frame = layers.glow.bounds
        // the bars are in top-left points, and the layer starts a margin before the host
        let path = CGMutablePath()
        for b in bars {
            let y = flipped ? b.minY + m : bounds.height - b.maxY + m
            path.addRect(CGRect(x: b.minX + m, y: y, width: b.width, height: b.height))
        }
        layers.mask.path = path
    }
}
