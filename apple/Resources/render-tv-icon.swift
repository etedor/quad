// Renders the tvOS app icon layers and top-shelf images from Resources/AppIcon.icon/Assets/Q.svg.
// Run from apple/: `swift Resources/render-tv-icon.swift`, then rebuild the TV app.
import AppKit

let q = NSImage(contentsOf: URL(fileURLWithPath: "Resources/AppIcon.icon/Assets/Q.svg"))!
let purple = NSColor(srgbRed: 0x91 / 255, green: 0x47 / 255, blue: 0xFF / 255, alpha: 1)
let catalog = "tvOS/Assets.xcassets/AppIcon.brandassets"

/// Draws a PNG `w`×`h` px: purple behind when `back`, the Q at `qShare` of the height when `front`.
func png(_ path: String, _ w: Int, _ h: Int, back: Bool, front: Bool, qShare: Double = 0.75) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    if back {
        purple.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
    }
    if front {
        // the Q fills 75% of its SVG canvas, so the canvas side is the glyph height over 0.75
        let side = Double(h) * qShare / 0.75
        q.draw(in: NSRect(x: (Double(w) - side) / 2, y: (Double(h) - side) / 2, width: side, height: side))
    }
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(catalog)/\(path)"))
}

for (stack, sizes) in [("App Icon.imagestack", [(400, 240, "1x"), (800, 480, "2x")]),
                       ("App Icon - App Store.imagestack", [(1280, 768, "1x")])] {
    for (w, h, s) in sizes {
        png("\(stack)/Back.imagestacklayer/Content.imageset/back-\(s).png", w, h, back: true, front: false)
        png("\(stack)/Front.imagestacklayer/Content.imageset/front-\(s).png", w, h, back: false, front: true)
    }
}
for (set, w, h) in [("Top Shelf Image.imageset", 1920, 720), ("Top Shelf Image Wide.imageset", 2320, 720)] {
    png("\(set)/shelf-1x.png", w, h, back: true, front: true, qShare: 0.5)
    png("\(set)/shelf-2x.png", w * 2, h * 2, back: true, front: true, qShare: 0.5)
}
