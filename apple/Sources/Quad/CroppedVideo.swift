import QuadCore
import SwiftUI

/// The defaults key for Crop Black Bars: each stream's own bars cut out of its tile, so the glow
/// fills them. On unless turned off.
let cropBarsKey = "cropBars"
/// The defaults key for how much of the glow shows in cropped bars (CroppedVideo).
let barGlowKey = "barGlow"

/// A tile's video with its stream's own bars cut away: a box the size of the active picture,
/// where the picture sits in the slot, holding the full-size video offset to line up. AVFoundation
/// can't crop an HLS stream, so the view clips it. A new area eases in over the glow's transition.
struct CroppedVideo<Video: View>: View {
    let active: CGRect
    /// The platform's player view, which fills the slot.
    @ViewBuilder let video: Video

    /// How much of the glow shows in the cut-away bars, against the strips outside the tiles:
    /// dimmer there, the bars still read as part of the tile's 16:9 frame. Settings sets it.
    @AppStorage(barGlowKey) private var barGlow = CroppedVideoDefaults.barGlow

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let picture = CGRect(x: active.minX * w, y: active.minY * h, width: active.width * w, height: active.height * h)
            ZStack(alignment: .topLeading) {
                // the bars dimmed edge to edge: the slot less the picture, with no feather; as
                // rectangles they ease with the crop
                let bars = GlowGeometry.bars(slot: CGRect(origin: .zero, size: g.size), picture: picture)
                ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                    Rectangle()
                        .fill(.black.opacity(1 - barGlow))
                        .frame(width: bar.width, height: bar.height)
                        .offset(x: bar.minX, y: bar.minY)
                }
                video
                    .frame(width: w, height: h)
                    .offset(x: -picture.minX, y: -picture.minY)
                    .frame(width: picture.width, height: picture.height, alignment: .topLeading)
                    .clipped()
                    .offset(x: picture.minX, y: picture.minY)
            }
        }
        // the label above takes the clicks; the clipped player view still spans the whole slot
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: ActiveAreas.transition), value: active)
    }
}

/// CroppedVideo's defaults, apart from the generic type so the settings can name them.
enum CroppedVideoDefaults {
    static let barGlow = 0.4
}
