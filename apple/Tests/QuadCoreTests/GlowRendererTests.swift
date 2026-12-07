import CoreVideo
import Foundation
import IOSurface
import ImageIO
import Testing
import simd
@testable import QuadCore

/// A video-range BT.709 4:2:0 picture of one colour, as the tiles hand to the glow.
private func picture(y: UInt8, cb: UInt8, cr: UInt8) -> CVPixelBuffer {
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ] as CFDictionary, &buf)
    let b = buf!
    CVPixelBufferLockBaseAddress(b, [])
    for (plane, bytes) in [(0, [y]), (1, [cb, cr])] {
        let base = CVPixelBufferGetBaseAddressOfPlane(b, plane)!.assumingMemoryBound(to: UInt8.self)
        let n = CVPixelBufferGetBytesPerRowOfPlane(b, plane) * CVPixelBufferGetHeightOfPlane(b, plane)
        for i in 0..<n { base[i] = bytes[i % bytes.count] }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

/// Renders one red tile lit only from its top side, with the app's blurs, on a 300×300 canvas,
/// and returns the alpha (0–255) 20 px above the tile and 20 px below it.
@MainActor private func aboveAndBelow() async throws -> (above: Int, below: Int) {
    let r = try #require(GlowRenderer(washSigma: 16, spillSigma: 8))
    let tile = CGRect(x: 100, y: 120, width: 100, height: 56)
    let grown = { (s: Double) in tile.insetBy(dx: -tile.width * (s - 1) / 2, dy: -tile.height * (s - 1) / 2) }
    let item = GlowRenderer.Item(frame: picture(y: 63, cb: 102, cr: 240), wash: grown(2.2), spill: grown(1.3),
                                 tile: tile, sides: [.top])
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([item], size: CGSize(width: 300, height: 300)) { done.resume(returning: eightBit($0)) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    // BGRA rows from the top: canvas y up becomes row 99 - y
    func alpha(_ y: Int) -> Int { Int((surface.baseAddress + (299 - y) * surface.bytesPerRow).load(fromByteOffset: 150 * 4 + 3, as: UInt8.self)) }
    return (alpha(196), alpha(100))
}

@MainActor @Test func aTileGlowsOnlyPastTheSidesThatFaceAStrip() async throws {
    let a = try await aboveAndBelow()
    #expect(a.above > 30, "the lit top side glows: \(a)")
    // the side's mask comes before the wash's 16 px blur, so some light still reaches past it
    #expect(a.below < a.above * 6 / 10, "past the unlit bottom side the glow fades: \(a)")
}

@MainActor @Test func twoVividTilesMeetAsAHueNotGrey() async throws {
    let r = try #require(GlowRenderer(washSigma: 16, spillSigma: 8))
    // yellow beside blue, both lit from the top: a linear mean gives grey between them
    func item(_ pic: CVPixelBuffer, _ x: Double) -> GlowRenderer.Item {
        let tile = CGRect(x: x, y: 60, width: 100, height: 56)
        let grown = { (s: Double) in tile.insetBy(dx: -tile.width * (s - 1) / 2, dy: -tile.height * (s - 1) / 2) }
        return GlowRenderer.Item(frame: pic, wash: grown(2.2), spill: grown(1.3), tile: tile, sides: [.top])
    }
    let yellow = picture(y: 219, cb: 16, cr: 138), blue = picture(y: 32, cb: 240, cr: 118)
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([item(yellow, 50), item(blue, 150)], size: CGSize(width: 300, height: 300)) { done.resume(returning: eightBit($0)) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    let p = (surface.baseAddress + (299 - 128) * surface.bytesPerRow).assumingMemoryBound(to: UInt8.self) + 150 * 4
    let c = [Double(p[0]), Double(p[1]), Double(p[2])], a = Double(p[3])
    #expect(a > 40)
    #expect(c.max()! - c.min()! > 0.3 * a, "seam colour bgr \(c) a \(a)")
}

/// A picture of one sRGB colour, 0–255 a channel, in video-range BT.709.
private func picture(r: Double, g: Double, b: Double) -> CVPixelBuffer {
    let (R, G, B) = (r / 255, g / 255, b / 255)
    let Y = 0.2126 * R + 0.7152 * G + 0.0722 * B
    func byte(_ v: Double) -> UInt8 { UInt8(max(0, min(255, v.rounded()))) }
    return picture(y: byte(16 + 219 * Y), cb: byte(128 + 224 * (B - Y) / 1.8556), cr: byte(128 + 224 * (R - Y) / 1.5748))
}

/// The owner's stacked layout: four tiles in one column, pillarbox strips left and right, in a
/// 1000×1600 pt view, with the app's geometry and blurs. Returns the glow, its view size, and
/// the tiles with their colours.
@MainActor private func stacked() async throws -> (glow: IOSurface, size: CGSize, tiles: [(CGRect, [Double])]) {
    let size = CGSize(width: 1000, height: 1600)
    let colours: [[Double]] = [[230, 160, 40], [170, 185, 200], [170, 20, 30], [60, 75, 65]]
    let placed = (0..<4).map { (slot: $0 + 1, frame: CGRect(x: 180, y: 80 + Double($0) * 360, width: 640, height: 360)) }
    let sides = Dictionary(uniqueKeysWithValues: GlowGeometry.edges(placed, in: size).map { ($0.slot, $0.sides) })
    let r = try #require(GlowRenderer(
        washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
        spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)
    ))
    let items = placed.map { p in
        let c = colours[p.slot - 1], rects = GlowGeometry.rects(for: p.frame, in: size)
        return GlowRenderer.Item(frame: picture(r: c[0], g: c[1], b: c[2]), wash: rects.wash, spill: rects.spill,
                                 tile: GlowGeometry.onCanvas(p.frame, in: size), sides: sides[p.slot] ?? [])
    }
    let glow: IOSurface = await withCheckedContinuation { done in
        r.render(items, size: GlowGeometry.canvas(for: size)) { done.resume(returning: eightBit($0)) }
    }
    return (glow, size, placed.map { ($0.frame, colours[$0.slot - 1]) })
}

/// The glow's colour at a view point, from the canvas, as premultiplied 0–255 BGRA.
private func glowAt(_ s: IOSurface, _ p: CGPoint, in size: CGSize) -> [Double] {
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    let x = Int(((p.x + m) * k).rounded(.down)), y = Int(((p.y + m) * k).rounded(.down))
    let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self) + x * 4
    return (0..<4).map { Double(row[$0]) }
}

/// Writes the screen as it would look, glow upscaled under solid tiles, when GLOW_PNG names a file.
private func writeScreen(_ s: IOSurface, size: CGSize, tiles: [(CGRect, [Double])]) {
    guard let path = ProcessInfo.processInfo.environment["GLOW_PNG"] else { return }
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let glow = CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    let screen = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    screen.setFillColor(CGColor(gray: 0, alpha: 1))
    screen.fill(CGRect(origin: .zero, size: size))
    screen.interpolationQuality = .high
    let m = GlowGeometry.margin
    // the canvas's rows run top to bottom, as the view's; CG draws y up
    screen.draw(glow, in: CGRect(x: -m, y: -m, width: size.width + 2 * m, height: size.height + 2 * m))
    for (f, c) in tiles {
        screen.setFillColor(CGColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1))
        screen.fill(CGRect(x: f.minX, y: size.height - f.maxY, width: f.width, height: f.height))
    }
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, screen.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

@MainActor @Test func stackedColumnGlowRendersForInspection() async throws {
    let (glow, size, tiles) = try await stacked()
    writeScreen(glow, size: size, tiles: tiles)
}

/// Premultiplied 0–255 BGRA to Oklab, unpremultiplied.
private func oklab(_ px: [Double]) -> SIMD3<Double> {
    let a = max(px[3], 1)
    func lin(_ v: Double) -> Double { let c = v / a; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let (r, g, b) = (lin(px[2]), lin(px[1]), lin(px[0]))
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
}

@MainActor @Test func stackedColumnStripHasNoStepsOrStrayHues() async throws {
    let (glow, size, _) = try await stacked()
    glow.lock(options: .readOnly, seed: nil)
    defer { glow.unlock(options: .readOnly, seed: nil) }
    // down the left pillarbox, one canvas pixel at a time: the largest change between neighbours
    let column = stride(from: 80.0, through: 1520, by: 10).map { glowAt(glow, CGPoint(x: 90, y: $0), in: size) }
    let step = zip(column, column.dropFirst()).map { a, b in zip(a, b).map { abs($0 - $1) }.max()! }.max()!
    // between the middles of Panduh and Sang, the strip's colours' largest distance in Oklab from
    // the line between the colours beside each middle: a hue neither tile has lies far off it
    let a = oklab(glowAt(glow, CGPoint(x: 90, y: 260), in: size)), b = oklab(glowAt(glow, CGPoint(x: 90, y: 620), in: size))
    let off = stride(from: 260.0, through: 620, by: 10).map { y in
        let c = oklab(glowAt(glow, CGPoint(x: 90, y: y), in: size))
        let t = max(0, min(1, simd_dot(c - a, b - a) / simd_dot(b - a, b - a)))
        return simd_length(c - (a + t * (b - a)))
    }.max()!
    #expect(step < 12, "a hard step down the strip: \(step)")
    #expect(off < 0.03, "a hue far from both neighbours: \(off)")
}

@MainActor @Test func framesInFlightDrawTheSameGlow() async throws {
    // the same tile drawn again and again, several frames on the GPU at once: each frame's own
    // canvases give the same glow, and only the newest frame reaches the screen
    let r = try #require(GlowRenderer(washSigma: 16, spillSigma: 8))
    let tile = CGRect(x: 100, y: 120, width: 100, height: 56)
    let grown = { (s: Double) in tile.insetBy(dx: -tile.width * (s - 1) / 2, dy: -tile.height * (s - 1) / 2) }
    let item = GlowRenderer.Item(frame: picture(y: 63, cb: 102, cr: 240), wash: grown(2.2), spill: grown(1.3), tile: tile, sides: [.top, .left])
    func bytes(_ s: IOSurface) -> [UInt8] {
        s.lock(options: .readOnly, seed: nil)
        defer { s.unlock(options: .readOnly, seed: nil) }
        return (0..<s.height).flatMap { y in (0..<s.width * 4).map { (s.baseAddress + y * s.bytesPerRow).load(fromByteOffset: $0, as: UInt8.self) } }
    }
    var shown: [[UInt8]] = []
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        var left = 6
        for _ in 0..<6 {
            r.render([item], size: CGSize(width: 300, height: 300)) { s in
                shown.append(bytes(s))
                left -= 1
            }
        }
        // the frames past the third find all three in flight and are skipped
        func wait() { if shown.count >= 3 || left == 0 { done.resume() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: wait) } }
        wait()
    }
    #expect(shown.count == 3, "three frames in flight at once: \(shown.count)")
    #expect(shown.allSatisfy { $0 == shown[0] }, "each frame's canvases give the same glow")
}
