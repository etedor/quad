import CoreGraphics
import Foundation
import Observation
import Zones

/// What this device shows: which slot sits in which tile, which slots are hidden, which one is
/// heard and which layout. The state is local to the device; the relay never sees it.
@Observable
public final class WallModel {
    public static let slots = [1, 2, 3, 4]
    /// The smallest stream still worth watching on these displays, in points.
    public static let minWidth = 360.0

    /// Slots in tile order: the first fills the largest tile.
    public private(set) var order: [Int]
    public private(set) var hidden: Set<Int>
    /// The slot chosen to be heard, or nil for silence.
    public private(set) var audible: Int?
    /// The slot that Mute brings back.
    public private(set) var lastAudible: Int
    public private(set) var size: CGSize = .zero
    public private(set) var layouts: [Layout] = []
    public private(set) var index = 0
    @ObservationIgnored private var chosen: (sig: String, kind: String)?
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.array(forKey: "order") as? [Int] ?? []
        order = saved.count == 4 && Set(saved) == Set(Self.slots) ? saved : Self.slots
        hidden = Set(defaults.array(forKey: "hidden") as? [Int] ?? []).intersection(Self.slots)
        let heard = defaults.integer(forKey: "audible")
        audible = Self.slots.contains(heard) ? heard : nil
        lastAudible = Self.slots.contains(heard) ? heard : 1
        if let sig = defaults.string(forKey: "sig"), let kind = defaults.string(forKey: "kind") {
            chosen = (sig, kind)
        }
        // keys of the AppKit client that nothing reads any more
        defaults.removeObject(forKey: "muted")
        defaults.removeObject(forKey: "overlayHidden")
    }

    /// Slots shown, in tile order.
    public var visible: [Int] { order.filter { !hidden.contains($0) } }

    /// The slot heard: the audible one, unless it is hidden.
    public var heard: Int? { audible.flatMap { hidden.contains($0) ? nil : $0 } }

    public var layout: Layout? { index < layouts.count ? layouts[index] : nil }

    /// Each shown slot and its tile, in points from the top-left corner.
    public var placements: [(slot: Int, frame: CGRect)] {
        guard let l = layout else { return [] }
        let shown = visible
        return zoneOrder(l).enumerated().map { rank, zi in
            let r = l.streams[zi]
            return (shown[rank], CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        }
    }

    /// Ranks the layouts for a new size and keeps the chosen one: the same structure, else the
    /// same kind.
    public func resize(to size: CGSize) {
        self.size = size
        relayout()
    }

    private func relayout() {
        if visible.isEmpty || size.width <= 0 || size.height <= 0 {
            layouts = []
        } else {
            layouts = rank(
                width: size.width, height: size.height, count: visible.count,
                options: LayoutOptions(minWidth: Self.minWidth)
            )
        }
        if let c = chosen {
            index = layouts.firstIndex { $0.sig == c.sig } ?? layouts.firstIndex { $0.kind == c.kind } ?? 0
        } else {
            index = 0
        }
    }

    public func choose(index i: Int) {
        guard !layouts.isEmpty else { return }
        index = (i + layouts.count) % layouts.count
        chosen = (layouts[index].sig, layouts[index].kind)
        defaults.set(layouts[index].sig, forKey: "sig")
        defaults.set(layouts[index].kind, forKey: "kind")
    }

    public func toggleHidden(_ slot: Int) {
        if hidden.contains(slot) { hidden.remove(slot) } else { hidden.insert(slot) }
        defaults.set(hidden.sorted(), forKey: "hidden")
        relayout()
    }

    public func setAudible(_ slot: Int?) {
        audible = slot
        if let slot { lastAudible = slot }
        defaults.set(slot ?? 0, forKey: "audible")
    }

    /// Makes `slot` heard, or silences it if it already is.
    public func chooseAudio(_ slot: Int) {
        setAudible(audible == slot ? nil : slot)
    }

    public func toggleMute() {
        setAudible(audible == nil ? lastAudible : nil)
    }

    /// Trades the places of two slots: their positions in the order and whether each is hidden,
    /// so the layout keeps its number of tiles. When the heard stream leaves the screen, the
    /// stream that takes its tile becomes heard.
    public func swap(_ a: Int, _ b: Int) {
        guard let i = order.firstIndex(of: a), let j = order.firstIndex(of: b), i != j else { return }
        let before = Set(placements.map(\.slot))
        order.swapAt(i, j)
        defaults.set(order, forKey: "order")
        if hidden.contains(a) != hidden.contains(b) {
            for s in [a, b] {
                if hidden.contains(s) { hidden.remove(s) } else { hidden.insert(s) }
            }
            defaults.set(hidden.sorted(), forKey: "hidden")
        }
        relayout()
        if let h = audible, [a, b].contains(h), before.contains(h), !placements.contains(where: { $0.slot == h }) {
            setAudible(h == a ? b : a)
        }
    }

    /// The subtitle for a slot in the swap menu: "Hidden", "Not Shown", or nil when it is on screen.
    public func note(for slot: Int) -> String? {
        if hidden.contains(slot) { return "Hidden" }
        return placements.contains { $0.slot == slot } ? nil : "Not Shown"
    }

    /// "1 large, 3 small", "4 equal" and so on: what a layout offers, for its menu item.
    public static func title(_ l: Layout) -> String {
        if l.count == 1 { return "1 stream" }
        if l.large == l.count { return "\(l.count) equal" }
        return "\(l.large) large, \(l.count - l.large) small"
    }
}
