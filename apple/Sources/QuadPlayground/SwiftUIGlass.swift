import SwiftUI

/// The playground's stand-in for the app's AppKitGlass: SwiftUI's own glass behind the labels
/// and the bar, to test it over AVKit video.
struct AppKitGlass: View {
    var radius: CGFloat?

    var body: some View {
        if let radius {
            Color.clear.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            Color.clear.glassEffect(.regular, in: .capsule)
        }
    }
}
