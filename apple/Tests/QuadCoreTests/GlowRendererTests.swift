import CoreVideo
import Foundation
import IOSurface
import Testing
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
        r.render([item], size: CGSize(width: 300, height: 300)) { done.resume(returning: $0) }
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
        r.render([item(yellow, 50), item(blue, 150)], size: CGSize(width: 300, height: 300)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    let p = (surface.baseAddress + (299 - 128) * surface.bytesPerRow).assumingMemoryBound(to: UInt8.self) + 150 * 4
    let c = [Double(p[0]), Double(p[1]), Double(p[2])], a = Double(p[3])
    #expect(a > 40)
    #expect(c.max()! - c.min()! > 0.3 * a, "seam colour bgr \(c) a \(a)")
}
