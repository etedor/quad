import Foundation

/// The server's wall state: the fields `api/README.md` names. Decoding ignores the rest.
public struct WallState: Decodable, Equatable {
    /// The API numbers slots 0 to 3; the client shows tile N, plays `/streams/ll/N` and keeps
    /// `WallModel.slots` 1 to 4. This is the one place that maps between them.
    public static func apiSlot(tile: Int) -> Int { tile - 1 }

    public struct Slot: Decodable, Equatable {
        /// 0-based; see `apiSlot(tile:)`.
        public let slot: Int
        public let channel: String?
        public let displayName: String?
        public let category: String?
        /// "hard" or "soft" while the slot is locked, nil when it isn't.
        public let hold: String?
    }

    public struct Channel: Decodable, Equatable {
        public let channel: String
        public let displayName: String
        public let category: String?
        public let state: String
        /// 0-based; see `apiSlot(tile:)`.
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
        channels.enumerated()
            .filter { !$0.element.extra && $0.element.slot == nil && $0.element.state == "live" }
            // the offset keeps equal priorities in payload order; Swift's sort promises no stability
            .sorted { x, y in
                let p = x.element.priority ?? -.infinity, q = y.element.priority ?? -.infinity
                return p != q ? p > q : x.offset < y.offset
            }
            .map(\.element)
    }

    /// One line of a swap menu: a tile, its streamer and the category.
    public struct SwapEntry: Equatable {
        public let tile: Int
        public let title: String
        public let subtitle: String?
    }

    /// The stream in `tile`. Without a state, or for an empty slot, it is just "Slot N".
    public static func entry(for tile: Int, in state: WallState?) -> SwapEntry {
        let api = apiSlot(tile: tile)
        guard let s = state?.slots.first(where: { $0.slot == api }), let channel = s.channel else {
            return SwapEntry(tile: tile, title: "Slot \(tile)", subtitle: nil)
        }
        return SwapEntry(tile: tile, title: s.displayName ?? channel, subtitle: s.category)
    }

    /// The other three tiles in order, for `tile`'s swap menu.
    public static func swapEntries(for tile: Int, in state: WallState?) -> [SwapEntry] {
        WallModel.slots.filter { $0 != tile }.map { entry(for: $0, in: state) }
    }

    /// One of a tile menu's lock items. Without a state there is one, Lock, with no action.
    public struct LockItem: Equatable {
        public let title: String
        public let symbol: String
        public let action: Action?
    }

    /// A tile menu's lock items, as the contract has them: Lock (a hard lock) while the slot has
    /// no hard lock, and Unlock while it has any lock, so a soft-locked slot shows both.
    public static func lockItems(for tile: Int, in state: WallState?) -> [LockItem] {
        guard let s = state?.slots.first(where: { $0.slot == apiSlot(tile: tile) }) else {
            return [LockItem(title: "Lock", symbol: "lock.fill", action: nil)]
        }
        let lock = LockItem(title: "Lock", symbol: "lock.fill", action: .lock(tile: tile))
        let unlock = LockItem(title: "Unlock", symbol: "lock.open", action: .unpin(tile: tile))
        return switch s.hold {
        case nil: [lock]
        case "hard": [unlock]
        default: [lock, unlock]
        }
    }

    /// A `POST /api/actions` request, named by tile numbers.
    public enum Action: Equatable {
        case swap(tile: Int, with: Int)
        case place(channel: String, tile: Int)
        /// A hard lock: the slot keeps its channel.
        case lock(tile: Int)
        case unpin(tile: Int)

        /// The JSON body, with 0-based API slots.
        public var body: Data {
            let json: [String: Any] = switch self {
            case let .swap(a, b): ["action": "swap", "a": apiSlot(tile: a), "b": apiSlot(tile: b)]
            case let .place(channel, tile): ["action": "place", "channel": channel, "slot": apiSlot(tile: tile)]
            case let .lock(tile): ["action": "lock", "slot": apiSlot(tile: tile), "soft": false]
            case let .unpin(tile): ["action": "unpin", "slot": apiSlot(tile: tile)]
            }
            return try! JSONSerialization.data(withJSONObject: json, options: .sortedKeys)
        }
    }
}
