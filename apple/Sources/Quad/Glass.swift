import SwiftUI

extension Glass {
    /// The glass of the labels and the bar, which always sit over video. Regular glass picks light
    /// or dark from the average brightness behind it and misjudges changing video, leaving dark
    /// text on dark frames; clear glass is the variant for rich media, and Apple's guidance pairs
    /// it with a dark dimming layer so light text reads over bright and dark frames alike.
    static let overVideo = Glass.clear.tint(.black.opacity(0.35))
}
