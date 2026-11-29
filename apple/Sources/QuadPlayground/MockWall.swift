import Foundation
import QuadCore
import SwiftUI

/// A fixed wall state for the playground: no network, no video.
enum MockWall {
    static let state = try! WallState.decode(Data(start.utf8))

    /// Each stream's tile color.
    static func color(for channel: String?) -> Color {
        switch channel {
        case "daerik": .indigo
        case "diffizzle": .teal
        case "panduh": .orange
        case "bahamutgaming": .pink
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
      "channels": []
    }
    """#
}
