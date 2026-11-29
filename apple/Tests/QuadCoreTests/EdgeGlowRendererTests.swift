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

@MainActor @Test func edgeGlowLightsTheStripWithTheSideColourAndFades() async throws {
    let r = try #require(EdgeGlowRenderer(falloff: 11, blurSigma: 4))
    // a red tile in the lower half of a 100×100 canvas, lit from its top side
    let tile = CGRect(x: 20, y: 10, width: 60, height: 34)
    let red = picture(y: 63, cb: 102, cr: 240)
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([.init(frame: red, tile: tile, sides: [.top])], size: CGSize(width: 100, height: 100)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    // BGRA rows from the top: canvas y up becomes row = 99 - y
    func px(_ x: Int, _ y: Int) -> (b: Int, g: Int, r: Int, a: Int) {
        let p = surface.baseAddress.assumingMemoryBound(to: UInt8.self) + (99 - y) * surface.bytesPerRow + x * 4
        return (Int(p[0]), Int(p[1]), Int(p[2]), Int(p[3]))
    }
    let near = px(50, 48), far = px(50, 75), below = px(50, 2)
    #expect(near.a > 100, "light just above the top side: \(near)")
    #expect(near.r > near.g * 3 && near.r > near.b * 3, "the side's colour is red: \(near)")
    #expect(far.a < near.a, "the light fades with distance: \(far) vs \(near)")
    #expect(below.a < 20, "no light below the tile, the side away from the lit one: \(below)")
}

@MainActor @Test func twoVividSidesMeetAsAHueNotGrey() async throws {
    let r = try #require(EdgeGlowRenderer(falloff: 11, blurSigma: 4))
    // a red tile and a blue tile side by side, both lit from the top
    let red = picture(y: 63, cb: 102, cr: 240), blue = picture(y: 32, cb: 240, cr: 118)
    let size = CGSize(width: 100, height: 100)
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([
            .init(frame: red, tile: CGRect(x: 10, y: 10, width: 40, height: 30), sides: [.top]),
            .init(frame: blue, tile: CGRect(x: 50, y: 10, width: 40, height: 30), sides: [.top]),
        ], size: size) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    let p = surface.baseAddress.assumingMemoryBound(to: UInt8.self) + (99 - 45) * surface.bytesPerRow + 50 * 4
    let (b, g, rr, a) = (Double(p[0]), Double(p[1]), Double(p[2]), Double(p[3]))
    // where the two meet, the colour keeps its chroma: a purple, not the grey a linear mean gives
    #expect(a > 60)
    #expect(max(rr, b) - g > 0.35 * a, "seam colour b\(b) g\(g) r\(rr) a\(a)")
}

@MainActor @Test func complementarySidesMeetWithoutGrey() async throws {
    let r = try #require(EdgeGlowRenderer(falloff: 11, blurSigma: 4))
    // yellow beside blue: a mean in linear RGB or plain Oklab gives grey between them
    let yellow = picture(y: 219, cb: 16, cr: 138), blue = picture(y: 32, cb: 240, cr: 118)
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([
            .init(frame: yellow, tile: CGRect(x: 10, y: 10, width: 40, height: 30), sides: [.top]),
            .init(frame: blue, tile: CGRect(x: 50, y: 10, width: 40, height: 30), sides: [.top]),
        ], size: CGSize(width: 100, height: 100)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    let p = surface.baseAddress.assumingMemoryBound(to: UInt8.self) + (99 - 45) * surface.bytesPerRow + 50 * 4
    let c = [Double(p[0]), Double(p[1]), Double(p[2])], a = Double(p[3])
    #expect(a > 60)
    #expect(c.max()! - c.min()! > 0.3 * a, "seam colour bgr \(c) a \(a)")
}
