import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import Testing
@testable import QuadCore

/// A 64×36 video-range frame: `at(x, y)` gives each pixel's (y, cb, cr), y from the top.
private func frame(_ at: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CVPixelBuffer {
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ] as CFDictionary, &buf)
    let b = buf!
    CVPixelBufferLockBaseAddress(b, [])
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(b, plane)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(b, plane)
        for y in 0..<CVPixelBufferGetHeightOfPlane(b, plane) {
            for x in 0..<CVPixelBufferGetWidthOfPlane(b, plane) {
                let c = plane == 0 ? at(x, y) : at(2 * x, 2 * y)
                if plane == 0 { base[y * stride + x] = c.0 } else { base[y * stride + 2 * x] = c.1; base[y * stride + 2 * x + 1] = c.2 }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

/// The 2×2 layout at 440 × 450: tiles 220 × 124, letterboxed.
let twoByTwo = (size: CGSize(width: 440, height: 450),
                slots: [CGRect(x: 0, y: 101, width: 220, height: 124), CGRect(x: 220, y: 101, width: 220, height: 124),
                        CGRect(x: 0, y: 225, width: 220, height: 124), CGRect(x: 220, y: 225, width: 220, height: 124)])
let fourByThree = CGRect(x: 0.125, y: 0, width: 0.75, height: 1)

/// The wall's glow for tiles in slots, each with its active area, as the app renders it with
/// bars cropped, each cropped tile's own glow, and its bars in view points; `skip` leaves one
/// slot's tile out.
@MainActor func renderWall(_ size: CGSize, _ slots: [CGRect], _ active: [CGRect], _ frames: [CVPixelBuffer], skip: Int? = nil) async throws
    -> (wall: IOSurface, own: [(glow: IOSurface, bars: [CGRect])], plain: IOSurface) {
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: active[$0]) }
    var items: [GlowRenderer.Item] = [], bars: [Int: [CGRect]] = [:]
    for e in GlowGeometry.emitters(placed, in: size) where e.slot != skip {
        let r = GlowGeometry.rects(for: e.picture, in: size)
        if e.picture != e.frame { bars[items.count] = GlowGeometry.bars(slot: e.frame, picture: e.picture) }
        items.append(GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                       sides: e.sides, active: active[e.slot - 1], slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides)))
    }
    func renderer() throws -> GlowRenderer {
        try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                  spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    }
    let canvas = GlowGeometry.canvas(for: size)
    let r = try renderer()
    let (wall, mine): (IOSurface, [Int: IOSurface]) = await withCheckedContinuation { done in
        r.render(items, size: canvas, own: Array(bars.keys)) { done.resume(returning: (eightBit($0), $1.mapValues(eightBit))) }
    }
    // the wall's glow as the app drew it before
    let p = try renderer()
    let plain: IOSurface = await withCheckedContinuation { done in p.render(items, size: canvas) { done.resume(returning: eightBit($0)) } }
    return (wall, bars.compactMap { i, b in mine[i].map { ($0, b) } }, plain)
}

/// A glow surface as an image, rows from the top.
func image(_ s: IOSurface) -> CGImage {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    return CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
}

/// The glow on screen at a point a pixel, as the view lays its layers out: the wall's glow over
/// the view and its margin, and each own glow the same, clipped to its bars. Premultiplied RGBA
/// rows from the top.
func onScreen(_ size: CGSize, wall: IOSurface, own: [(glow: IOSurface, bars: [CGRect])]) -> (bytes: [UInt8], width: Int) {
    let w = Int(size.width), h = Int(size.height), m = GlowGeometry.margin
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .low
    let frame = CGRect(x: -m, y: -m, width: size.width + 2 * m, height: size.height + 2 * m)
    ctx.draw(image(wall), in: frame)
    for o in own {
        ctx.saveGState()
        // the bars are in top-left points; the context's y runs up
        ctx.clip(to: o.bars.map { CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height) })
        ctx.clear(CGRect(origin: .zero, size: size))
        ctx.draw(image(o.glow), in: frame)
        ctx.restoreGState()
    }
    return (px, w)
}

func pixel(_ s: (bytes: [UInt8], width: Int), _ x: Int, _ y: Int) -> [Int] {
    let i = (y * s.width + x) * 4
    return (0..<4).map { Int(s.bytes[i + $0]) }
}

private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
// panduh and psyer dark grey, bobross mid grey and cropped to 4:3, jeukes dark with a bright blue
// top-left, as on the owner's wall
private let ownersFrames = [frame { _, _ in (60, 128, 128) }, frame { _, _ in (110, 128, 128) },
                            frame { x, y in x < 24 && y < 14 ? (60, 230, 100) : (50, 128, 128) }, frame { _, _ in (60, 128, 128) }]
private let ownersActive = [whole, fourByThree, whole, whole]

@MainActor @Test func aNeighboursBlueStaysOutOfACroppedTilesBar() async throws {
    let size = twoByTwo.size
    let with = try await renderWall(size, twoByTwo.slots, ownersActive, ownersFrames)
    let without = try await renderWall(size, twoByTwo.slots, ownersActive, ownersFrames, skip: 3)
    let a = onScreen(size, wall: with.wall, own: with.own), b = onScreen(size, wall: without.wall, own: without.own)
    let before = onScreen(size, wall: with.plain, own: []), beforeWithout = onScreen(size, wall: without.plain, own: [])
    // jeukes's share of the glow in bobross's left bar, x 220–247, now and as before
    func share(_ a: (bytes: [UInt8], width: Int), _ b: (bytes: [UInt8], width: Int)) -> Double {
        var worst = 0.0
        for y in stride(from: 105, to: 225, by: 5) {
            for x in stride(from: 222, to: 247, by: 4) {
                let p = pixel(a, x, y), q = pixel(b, x, y)
                worst = max(worst, Double(zip(p.prefix(3), q.prefix(3)).map { abs($0 - $1) }.max()!) / Double(max(p.prefix(3).max()!, 1)))
            }
        }
        return worst
    }
    let was = share(before, beforeWithout), now = share(a, b)
    #expect(was > 0.05, "jeukes's light reaches the bar in the wall's glow: \(was)")
    #expect(now < 0.05, "jeukes's light in bobross's left bar: \(now), from \(was)")
}

@MainActor @Test func theWallsGlowIsUnchanged() async throws {
    let r = try await renderWall(twoByTwo.size, twoByTwo.slots, ownersActive, ownersFrames)
    #expect(r.own.count == 1)
    let a = image(r.wall).dataProvider!.data! as Data, b = image(r.plain).dataProvider!.data! as Data
    #expect(a == b, "the wall's glow is byte for byte the one drawn before")
}

@MainActor @Test func aLoneCroppedTilesOwnGlowIsTheWalls() async throws {
    let size = CGSize(width: 1600, height: 360), slot = CGRect(x: 480, y: 0, width: 640, height: 360)
    let r = try await renderWall(size, [slot], [fourByThree], [ownersFrames[1]])
    let own = try #require(r.own.first)
    let a = image(own.glow).dataProvider!.data! as Data, b = image(r.wall).dataProvider!.data! as Data
    #expect(zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 }, "a lone tile's own glow is the wall's")
}

@MainActor @Test func theBarsMeetTheStripAtAHardEdge() async throws {
    // down through bobross's left bar from the strip above it: the strip shows the wall's glow,
    // the bar its own, and the change lies within a point of the slot's edge at y 101
    let size = twoByTwo.size
    let r = try await renderWall(size, twoByTwo.slots, ownersActive, ownersFrames)
    let screen = onScreen(size, wall: r.wall, own: r.own)
    let wall = onScreen(size, wall: r.wall, own: []), mine = onScreen(size, wall: r.own[0].glow, own: [])
    for x in [224, 234, 244] {
        for y in 92...110 where y != 100 && y != 101 {
            let shown = pixel(screen, x, y), want = y < 101 ? pixel(wall, x, y) : pixel(mine, x, y)
            #expect(zip(shown, want).allSatisfy { abs($0 - $1) <= 1 }, "at x \(x), y \(y): \(shown), want the \(y < 101 ? "strip's" : "bar's") \(want)")
        }
        #expect(pixel(wall, x, 104) != pixel(mine, x, 104), "the bar's own glow differs from the wall's at x \(x)")
    }
}
