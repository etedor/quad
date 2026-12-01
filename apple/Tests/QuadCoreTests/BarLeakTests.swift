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
/// bars cropped: with `own`, cropped tiles' bars show their own light; `skip` leaves one slot's
/// tile out. Returns the glow and the cropped tiles' bars, slot and picture, in view points.
@MainActor func renderWall(_ size: CGSize, _ slots: [CGRect], _ active: [CGRect], _ frames: [CVPixelBuffer],
                           own: Bool = true, skip: Int? = nil) async throws -> (glow: IOSurface, bars: [(slot: CGRect, picture: CGRect)]) {
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: active[$0]) }
    var items: [GlowRenderer.Item] = [], mine: [(item: Int, slot: CGRect, picture: CGRect)] = [], bars: [(slot: CGRect, picture: CGRect)] = []
    for e in GlowGeometry.emitters(placed, in: size) where e.slot != skip {
        let r = GlowGeometry.rects(for: e.picture, in: size)
        if e.picture != e.frame {
            mine.append((items.count, GlowGeometry.onCanvas(e.frame, in: size), GlowGeometry.onCanvas(e.picture, in: size)))
            bars.append((e.frame, e.picture))
        }
        items.append(GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                       sides: e.sides, active: active[e.slot - 1], slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides)))
    }
    let r = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                      spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    let glow: IOSurface = await withCheckedContinuation { done in
        r.render(items, size: GlowGeometry.canvas(for: size), own: own ? mine : []) { done.resume(returning: $0) }
    }
    return (glow, bars)
}

/// The glow at a view point: premultiplied 0–255 RGBA.
func glowAt(_ s: IOSurface, _ p: CGPoint) -> [Double] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    let x = Int(((p.x + m) * k).rounded(.down)), y = Int(((p.y + m) * k).rounded(.down))
    let px = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self) + x * 4
    return [Double(px[2]), Double(px[1]), Double(px[0]), Double(px[3])]
}

/// Every canvas pixel as BGRA bytes, and whether its centre lies in one of `bars`.
func canvasBytes(_ s: IOSurface, bars: [(slot: CGRect, picture: CGRect)]) -> [(bytes: [Int], inBar: Bool)] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    var out: [(bytes: [Int], inBar: Bool)] = []
    for y in 0..<s.height {
        let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self)
        for x in 0..<s.width {
            let p = CGPoint(x: (Double(x) + 0.5) / k - m, y: (Double(y) + 0.5) / k - m)
            let inBar = bars.contains { $0.slot.insetBy(dx: -1, dy: -1).contains(p) && !$0.picture.insetBy(dx: 1, dy: 1).contains(p) }
            out.append(((0..<4).map { Int(row[x * 4 + $0]) }, inBar))
        }
    }
    return out
}

private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
// panduh and psyer dark grey, bobross mid grey and cropped to 4:3, jeukes dark with a bright blue
// top-left, as on the owner's wall
private let ownersFrames = [frame { _, _ in (60, 128, 128) }, frame { _, _ in (110, 128, 128) },
                            frame { x, y in x < 24 && y < 14 ? (60, 230, 100) : (50, 128, 128) }, frame { _, _ in (60, 128, 128) }]
private let ownersActive = [whole, fourByThree, whole, whole]

@MainActor @Test func aNeighboursBlueStaysOutOfACroppedTilesBar() async throws {
    // jeukes's share of the glow in bobross's left bar: the glow with and without jeukes
    func worst(own: Bool) async throws -> Double {
        let wall = try await renderWall(twoByTwo.size, twoByTwo.slots, ownersActive, ownersFrames, own: own).glow
        let without = try await renderWall(twoByTwo.size, twoByTwo.slots, ownersActive, ownersFrames, own: own, skip: 3).glow
        var worst = 0.0
        for y in stride(from: 105.0, to: 225, by: 10) {
            for x in [222.0, 232, 242] {
                let a = glowAt(wall, CGPoint(x: x, y: y)), b = glowAt(without, CGPoint(x: x, y: y))
                worst = max(worst, zip(a.prefix(3), b.prefix(3)).map { abs($0 - $1) }.max()! / max(a.prefix(3).max()!, 1))
            }
        }
        return worst
    }
    let before = try await worst(own: false), now = try await worst(own: true)
    #expect(before > 0.05, "jeukes's light reaches the bar from the wall's canvas: \(before)")
    #expect(now < 0.05, "jeukes's light in bobross's left bar: \(now), from \(before)")
}

@MainActor @Test func outsideCroppedBarsTheGlowIsByteForByteTheSame() async throws {
    let now = try await renderWall(twoByTwo.size, twoByTwo.slots, ownersActive, ownersFrames)
    let then = try await renderWall(twoByTwo.size, twoByTwo.slots, ownersActive, ownersFrames, own: false)
    var outside = 0
    for (a, b) in zip(canvasBytes(now.glow, bars: now.bars), canvasBytes(then.glow, bars: now.bars)) where !a.inBar {
        #expect(zip(a.bytes, b.bytes).allSatisfy { abs($0 - $1) <= 1 }, "outside the bars: \(a.bytes) vs \(b.bytes)")
        outside += 1
    }
    #expect(outside > 1000)
}

@MainActor @Test func aLoneCroppedTilesGlowIsTheSame() async throws {
    let size = CGSize(width: 1600, height: 360), slot = CGRect(x: 480, y: 0, width: 640, height: 360)
    let now = try await renderWall(size, [slot], [fourByThree], [ownersFrames[1]])
    let then = try await renderWall(size, [slot], [fourByThree], [ownersFrames[1]], own: false)
    for (a, b) in zip(canvasBytes(now.glow, bars: now.bars), canvasBytes(then.glow, bars: now.bars)) {
        #expect(zip(a.bytes, b.bytes).allSatisfy { abs($0 - $1) <= 1 }, "\(a.inBar ? "in" : "outside") the bars: \(a.bytes) vs \(b.bytes)")
    }
}
