import CoreGraphics
import Foundation
import Observation
import Zones

/// What this device shows: which slots are hidden, which one is heard and which layout. The
/// state is local to the device; the relay never sees it. Which stream plays in a slot is the
/// server's, through `WallClient`.
@Observable
public final class WallModel {
    public static let slots = [1, 2, 3, 4]
    /// The smallest stream still worth watching on these displays, in points.
    public static let minWidth = 360.0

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
        hidden = Set(defaults.array(forKey: "hidden") as? [Int] ?? []).intersection(Self.slots)
        let heard = defaults.integer(forKey: "audible")
        audible = Self.slots.contains(heard) ? heard : nil
        lastAudible = Self.slots.contains(heard) ? heard : 1
        if let sig = defaults.string(forKey: "sig"), let kind = defaults.string(forKey: "kind") {
            chosen = (sig, kind)
        }
    }

    /// Slots shown, in slot order: the first fills the largest tile.
    public var visible: [Int] { Self.slots.filter { !hidden.contains($0) } }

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

    /// "1 large, 3 small", "4 equal" and so on: what a layout offers, for its menu item.
    public static func title(_ l: Layout) -> String {
        if l.count == 1 { return "1 stream" }
        if l.large == l.count { return "\(l.count) equal" }
        return "\(l.large) large, \(l.count - l.large) small"
    }
}
