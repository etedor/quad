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

/// Renders one red tile lit only from its top side on a 100×100 canvas, and returns the alpha
/// (0–255) just above the tile and just below it.
@MainActor private func aboveAndBelow(_ fixes: GlowRenderer.Fixes) async throws -> (above: Int, below: Int) {
    let r = try #require(GlowRenderer(washSigma: 4, spillSigma: 2))
    r.fixes = fixes
    let tile = CGRect(x: 30, y: 40, width: 40, height: 22)
    let grown = { (s: Double) in tile.insetBy(dx: -tile.width * (s - 1) / 2, dy: -tile.height * (s - 1) / 2) }
    let item = GlowRenderer.Item(frame: picture(y: 63, cb: 102, cr: 240), wash: grown(2.2), spill: grown(1.3),
                                 tile: tile, sides: [.top])
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([item], size: CGSize(width: 100, height: 100)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    // BGRA rows from the top: canvas y up becomes row 99 - y
    func alpha(_ y: Int) -> Int { Int((surface.baseAddress + (99 - y) * surface.bytesPerRow).load(fromByteOffset: 50 * 4 + 3, as: UInt8.self)) }
    return (alpha(68), alpha(34))
}

@MainActor @Test func withNoFixesATileGlowsOnBothSides() async throws {
    let a = try await aboveAndBelow(GlowRenderer.Fixes())
    #expect(a.above > 60 && a.below > 60, "\(a)")
}

@MainActor @Test func occlusionDarkensPastASideThatFacesNoStrip() async throws {
    var f = GlowRenderer.Fixes()
    f.occlusion = true
    let a = try await aboveAndBelow(f)
    #expect(a.above > 60, "the lit top side still glows: \(a)")
    #expect(a.below < a.above / 3, "past the unlit bottom side the glow fades: \(a)")
}

@MainActor @Test func everyFixCompiles() async throws {
    var f = GlowRenderer.Fixes()
    f.occlusion = true
    f.proximity = true
    f.perceptual = true
    let a = try await aboveAndBelow(f)
    #expect(a.above > 30, "\(a)")
}
