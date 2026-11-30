import CoreGraphics
import Foundation
import Observation
import Zones

/// What this device shows: which slot is heard and which layout. The
/// state is local to the device; the relay never sees it. Which stream plays in a slot is the
/// server's, through `WallClient`.
@Observable
public final class WallModel {
    public static let slots = [1, 2, 3, 4]
    /// The smallest stream still worth watching on these displays, in points. A phone is held
    /// close, and at 360 a row of two small tiles in portrait or a column of three in landscape
    /// never fits its width.
    #if os(iOS)
    public static let minWidth = 180.0
    #else
    public static let minWidth = 360.0
    #endif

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
        let heard = defaults.integer(forKey: "audible")
        audible = Self.slots.contains(heard) ? heard : nil
        lastAudible = Self.slots.contains(heard) ? heard : 1
        if let sig = defaults.string(forKey: "sig"), let kind = defaults.string(forKey: "kind") {
            chosen = (sig, kind)
        }
    }

    public var layout: Layout? { index < layouts.count ? layouts[index] : nil }

    /// Whether a layout was ever chosen on this device; until then the best ranked one shows.
    public var hasChoice: Bool { chosen != nil }

    /// Each shown slot and its tile, in points from the top-left corner. Slots fill the tiles in
    /// slot order, largest first; a layout with fewer tiles leaves the last slots off screen.
    public var placements: [(slot: Int, frame: CGRect)] {
        guard let l = layout else { return [] }
        return zoneOrder(l).enumerated().map { rank, zi in
            let r = l.streams[zi]
            return (Self.slots[rank], CGRect(x: r.x, y: r.y, width: r.w, height: r.h))
        }
    }

    /// Ranks the layouts for a new size and keeps the chosen one: the same structure, else the
    /// same kind.
    public func resize(to size: CGSize) {
        self.size = size
        relayout()
    }

    private func relayout() {
        if size.width <= 0 || size.height <= 0 {
            layouts = []
        } else {
            layouts = rank(
                width: size.width, height: size.height, count: Self.slots.count,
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

    public func setAudible(_ slot: Int?) {
        audible = slot
        if let slot { lastAudible = slot }
        defaults.set(slot ?? 0, forKey: "audible")
    }

    /// Makes `slot` heard, or silences it if it already is.
    public func chooseAudio(_ slot: Int) {
        setAudible(audible == slot ? nil : slot)
    }

    /// A tile number menu's audio item: Listen makes the tile the one heard, and Mute, on the
    /// heard tile, silences it. Both call `chooseAudio`.
    public struct AudioItem: Equatable {
        public let title: String
        public let symbol: String
    }

    public func audioItem(for slot: Int) -> AudioItem {
        audible == slot
            ? AudioItem(title: "Mute", symbol: "speaker.slash")
            : AudioItem(title: "Listen", symbol: "speaker.wave.2")
    }

    /// The control bar's Speaker button, which calls `toggleMute`: the symbol shows the sound
    /// now, and the title names what a click does.
    public var muteItem: AudioItem {
        audible == nil
            ? AudioItem(title: "Unmute", symbol: "speaker.slash")
            : AudioItem(title: "Mute", symbol: "speaker.wave.2")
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
