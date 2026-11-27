import SwiftUI

/// The slot a tile shows, for `ZoneLayout`.
struct SlotKey: LayoutValueKey {
    static let defaultValue = 0
}

/// Places each tile at the frame the layout engine gave its slot, in points from the top-left.
struct ZoneLayout: Layout {
    let frames: [Int: CGRect]

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for s in subviews {
            guard let f = frames[s[SlotKey.self]] else { continue }
            s.place(
                at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: f.width, height: f.height)
            )
        }
    }
}
