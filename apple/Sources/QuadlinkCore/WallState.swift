import Foundation

/// The server's wall state: the fields `api/README.md` names. Decoding ignores the rest.
public struct WallState: Decodable, Equatable {
    public struct Slot: Decodable, Equatable {
        public let slot: Int
        public let channel: String?
        public let displayName: String?
        public let category: String?
    }

    public struct Channel: Decodable, Equatable {
        public let channel: String
        public let displayName: String
        public let category: String?
        public let state: String
        public let slot: Int?
        public let extra: Bool
        public let priority: Double?
    }

    public let v: Int
    public let slots: [Slot]
    public let channels: [Channel]

    public static func decode(_ data: Data) throws -> WallState {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(WallState.self, from: data)
    }

    /// The channels a client can place, by the contract's Candidates rule.
    public var candidates: [Channel] {
        var seen = Set<String>()
        return channels.enumerated()
            .filter { !$0.element.extra && $0.element.slot == nil && $0.element.state == "live" }
            // the offset keeps equal priorities in payload order; Swift's sort promises no stability
            .sorted { x, y in
                let p = x.element.priority ?? -.infinity, q = y.element.priority ?? -.infinity
                return p != q ? p > q : x.offset < y.offset
            }
            .map(\.element)
            .filter { seen.insert($0.channel).inserted }
    }

    /// One line of a swap menu: the slot it swaps with, the streamer and the category.
    public struct SwapEntry: Equatable {
        public let slot: Int
        public let title: String
        public let subtitle: String?
    }

    /// The other three slots in slot order, for `slot`'s swap menu. Without a state, or for an
    /// empty slot, an entry is just "Slot N".
    public static func swapEntries(for slot: Int, in state: WallState?) -> [SwapEntry] {
        WallModel.slots.filter { $0 != slot }.map { other in
            guard let s = state?.slots.first(where: { $0.slot == other }), let channel = s.channel else {
                return SwapEntry(slot: other, title: "Slot \(other)", subtitle: nil)
            }
            return SwapEntry(slot: other, title: s.displayName ?? channel, subtitle: s.category)
        }
    }
}
