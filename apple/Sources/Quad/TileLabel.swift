import QuadCore
import SwiftUI

/// A tile's label: its number and streamer, a speaker mark on the tile heard, and the category on
/// a second line under the name. Each line truncates at the tile's edge, which the overlay's
/// proposal sets. `TileMenu` makes it the button of the tile's menu.
struct TileLabel: View {
    let entry: WallState.SwapEntry
    let heard: Bool

    var body: some View {
        // the circle centres on the whole text block: both lines, or the name alone
        HStack(alignment: .center, spacing: 6) {
            Image(systemName: "\(entry.tile).circle.fill")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.title).fontWeight(.semibold)
                    if heard {
                        Image(systemName: "speaker.wave.2.fill")
                            .accessibilityLabel("Heard")
                    }
                }
                if let sub = entry.subtitle {
                    Text(sub).foregroundStyle(.secondary)
                }
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .glassEffect(Glass.overVideo, in: .rect(cornerRadius: 12))
        // the dimmed clear glass is dark, so .primary and .secondary resolve to light text
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }
}
