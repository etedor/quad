import QuadCore
import SwiftUI
import Zones
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// the web UI's --twitch purple; on dark, its lighter mix with white (--accent-ink there)
private let purpleOnDark = (0xBD / 255.0, 0x91 / 255.0, 0xFF / 255.0), purpleOnLight = (0x91 / 255.0, 0x47 / 255.0, 0xFF / 255.0)

#if canImport(AppKit)
extension NSColor {
    static let quadPurple = NSColor(name: "QuadPurple") { appearance in
        let c = appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? purpleOnDark : purpleOnLight
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }
}

extension Color {
    static let quadPurple = Color(nsColor: .quadPurple)
}
#else
extension UIColor {
    static let quadPurple = UIColor { traits in
        let c = traits.userInterfaceStyle == .dark ? purpleOnDark : purpleOnLight
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }
}

extension Color {
    static let quadPurple = Color(uiColor: .quadPurple)
}
#endif

/// A layout's streams as rounded rects, scaled as one to fit the rect and centred in it, without
/// the bars around them, so every stream keeps its 16:9 shape whatever the window's size.
struct LayoutShape: Shape {
    let layout: Zones.Layout

    func path(in rect: CGRect) -> Path {
        let s = layout.streams
        let x0 = s.map(\.x).min()!, y0 = s.map(\.y).min()!
        let bw = s.map { $0.x + $0.w }.max()! - x0, bh = s.map { $0.y + $0.h }.max()! - y0
        let scale = min(rect.width / bw, rect.height / bh)
        let dx = rect.minX + (rect.width - bw * scale) / 2, dy = rect.minY + (rect.height - bh * scale) / 2
        var p = Path()
        for r in s {
            let box = CGRect(x: dx + (r.x - x0) * scale, y: dy + (r.y - y0) * scale, width: r.w * scale, height: r.h * scale)
            p.addRoundedRect(in: box.insetBy(dx: 0.75, dy: 0.75), cornerSize: CGSize(width: 1.2, height: 1.2))
        }
        return p
    }
}

enum LayoutThumbnail {
    /// The layout's shape in the app's purple, as an image for a menu item, which takes only
    /// images. It isn't a template, since a menu draws templates in its text colour.
    @MainActor
    static func image(_ l: Zones.Layout, scheme: ColorScheme) -> Image {
        let r = ImageRenderer(content: LayoutShape(layout: l)
            .fill(Color.quadPurple)
            .frame(width: 22, height: 16)
            .environment(\.colorScheme, scheme))
        r.scale = 2
        #if canImport(AppKit)
        guard let image = r.nsImage else { return Image(systemName: "rectangle.split.2x2") }
        image.accessibilityDescription = WallModel.title(l)
        return Image(nsImage: image)
        #else
        guard let image = r.uiImage else { return Image(systemName: "rectangle.split.2x2") }
        image.accessibilityLabel = WallModel.title(l)
        return Image(uiImage: image)
        #endif
    }
}
