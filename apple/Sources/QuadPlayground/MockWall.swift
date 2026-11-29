import Foundation
import Observation
import QuadCore
import SwiftUI

/// A wall state that actions change locally, as the server would: no network, no video.
@MainActor
@Observable
final class MockWall: WallSource {
    private var current: WallState

    var state: WallState? { current }

    init() {
        current = try! WallState.decode(Data(Self.start.utf8))
    }

    func send(_ action: WallState.Action) {
        current.apply(action)
    }

    /// Each stream keeps its color, so a swap or a place shows on the tiles.
    static func color(for channel: String?) -> Color {
        switch channel {
        case "daerik": .indigo
        case "diffizzle": .teal
        case "panduh": .orange
        case "bahamutgaming": .pink
        case "shroud": .green
        case "northernlion": .brown
        case "lirik": .mint
        case "fextralife": .cyan
        default: .gray
        }
    }

    // the shape of api/fixtures/state.json, with names the owner knows
    private static let start = #"""
    {
      "v": 3,
      "slots": [
        {"slot": 0, "channel": "daerik", "display_name": "Daerik", "category": "Slice & Dice"},
        {"slot": 1, "channel": "diffizzle", "display_name": "Diffizzle", "category": "Marathon"},
        {"slot": 2, "channel": "panduh", "display_name": "Panduh", "category": "Destiny 2"},
        {"slot": 3, "channel": "bahamutgaming", "display_name": "BahamutGaming", "category": "Heroes of the Storm"}
      ],
      "channels": [
        {"channel": "daerik", "display_name": "Daerik", "category": "Slice & Dice", "state": "in quad", "slot": 0, "extra": false, "priority": 60},
        {"channel": "diffizzle", "display_name": "Diffizzle", "category": "Marathon", "state": "in quad", "slot": 1, "extra": false, "priority": 55},
        {"channel": "panduh", "display_name": "Panduh", "category": "Destiny 2", "state": "in quad", "slot": 2, "extra": false, "priority": 50},
        {"channel": "bahamutgaming", "display_name": "BahamutGaming", "category": "Heroes of the Storm", "state": "in quad", "slot": 3, "extra": false, "priority": 45},
        {"channel": "shroud", "display_name": "Shroud", "category": "VALORANT", "state": "live", "slot": null, "extra": false, "priority": 80},
        {"channel": "northernlion", "display_name": "Northernlion", "category": "The Binding of Isaac: Repentance+", "state": "live", "slot": null, "extra": false, "priority": 70},
        {"channel": "lirik", "display_name": "LIRIK", "category": "Teenage Mutant Ninja Turtles: Shredder's Revenge", "state": "live", "slot": null, "extra": false, "priority": 40},
        {"channel": "fextralife", "display_name": "Fextralife", "category": null, "state": "live", "slot": null, "extra": false, "priority": null},
        {"channel": "sodapoppin", "display_name": "Sodapoppin", "category": null, "state": "offline", "slot": null, "extra": false, "priority": 30},
        {"channel": "explorepick", "display_name": "Explore Pick", "category": "Chess", "state": "live", "slot": null, "extra": true, "priority": null}
      ]
    }
    """#
}

extension WallState {
    /// What the server does with an action: swap trades two slots' streams, and place puts a
    /// channel in a slot, so the stream it replaces becomes a candidate again.
    mutating func apply(_ action: Action) {
        switch action {
        case let .swap(a, b):
            let i = Self.apiSlot(tile: a), j = Self.apiSlot(tile: b)
            (slots[i].channel, slots[j].channel) = (slots[j].channel, slots[i].channel)
            (slots[i].displayName, slots[j].displayName) = (slots[j].displayName, slots[i].displayName)
            (slots[i].category, slots[j].category) = (slots[j].category, slots[i].category)
        case let .place(channel, tile):
            guard let c = channels.first(where: { $0.channel == channel }) else { return }
            let i = Self.apiSlot(tile: tile)
            slots[i].channel = c.channel
            slots[i].displayName = c.displayName
            slots[i].category = c.category
        }
        for k in channels.indices {
            let slot = slots.first { $0.channel == channels[k].channel }?.slot
            channels[k].slot = slot
            if slot != nil {
                channels[k].state = "in quad"
            } else if channels[k].state == "in quad" {
                channels[k].state = "live"
            }
        }
    }
}
