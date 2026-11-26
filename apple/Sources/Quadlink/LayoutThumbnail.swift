import AppKit
import QuadlinkCore
import SwiftUI
import Zones

extension Color {
    /// The web UI's --twitch purple; on dark, its lighter mix with white (--accent-ink there).
    static let quadlinkPurple = Color(nsColor: NSColor(name: "QuadlinkPurple") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0xBD / 255, green: 0x91 / 255, blue: 0xFF / 255, alpha: 1)
            : NSColor(srgbRed: 0x91 / 255, green: 0x47 / 255, blue: 0xFF / 255, alpha: 1)
    })
}

enum LayoutThumbnail {
    /// The layout's arrangement as a template image: the streams scaled as one to fit a fixed box
    /// and centred in it, without the bars around them, so every stream keeps its 16:9 shape while
    /// the icon ignores the window's size.
    static func image(_ l: Zones.Layout) -> NSImage {
        let box = NSSize(width: 22, height: 16)
        let x0 = l.streams.map(\.x).min()!, y0 = l.streams.map(\.y).min()!
        let bw = l.streams.map { $0.x + $0.w }.max()! - x0, bh = l.streams.map { $0.y + $0.h }.max()! - y0
        let scale = min(box.width / bw, box.height / bh)
        let dx = (box.width - bw * scale) / 2, dy = (box.height - bh * scale) / 2
        let image = NSImage(size: box, flipped: true) { _ in
            NSColor.black.setFill()
            for r in l.streams {
                let rect = NSRect(x: dx + (r.x - x0) * scale, y: dy + (r.y - y0) * scale, width: r.w * scale, height: r.h * scale)
                NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 1.2, yRadius: 1.2).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = WallModel.title(l)
        return image
    }
}
