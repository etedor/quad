import AppKit
import QuadCore
import SwiftUI
import Zones

extension NSColor {
    /// The web UI's --twitch purple; on dark, its lighter mix with white (--accent-ink there).
    static let quadPurple = NSColor(name: "QuadPurple") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0xBD / 255, green: 0x91 / 255, blue: 0xFF / 255, alpha: 1)
            : NSColor(srgbRed: 0x91 / 255, green: 0x47 / 255, blue: 0xFF / 255, alpha: 1)
    }
}

extension Color {
    static let quadPurple = Color(nsColor: .quadPurple)
}

enum LayoutThumbnail {
    /// The layout's arrangement in the app's purple: the streams scaled as one to fit a fixed box
    /// and centred in it, without the bars around them, so every stream keeps its 16:9 shape while
    /// the icon ignores the window's size. It isn't a template, since a menu draws templates in its
    /// text colour; the purple resolves when drawn, so it follows the menu's appearance.
    static func image(_ l: Zones.Layout) -> NSImage {
        let box = NSSize(width: 22, height: 16)
        let x0 = l.streams.map(\.x).min()!, y0 = l.streams.map(\.y).min()!
        let bw = l.streams.map { $0.x + $0.w }.max()! - x0, bh = l.streams.map { $0.y + $0.h }.max()! - y0
        let scale = min(box.width / bw, box.height / bh)
        let dx = (box.width - bw * scale) / 2, dy = (box.height - bh * scale) / 2
        let image = NSImage(size: box, flipped: true) { _ in
            NSColor.quadPurple.setFill()
            for r in l.streams {
                let rect = NSRect(x: dx + (r.x - x0) * scale, y: dy + (r.y - y0) * scale, width: r.w * scale, height: r.h * scale)
                NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.2, yRadius: 1.2).fill()
            }
            return true
        }
        image.accessibilityDescription = WallModel.title(l)
        return image
    }
}
