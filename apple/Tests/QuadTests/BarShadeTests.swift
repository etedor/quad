import CoreGraphics
import CoreVideo
import IOSurface
import QuadCore
import SwiftUI
import Testing
@testable import Quad

/// A 64×36 video-range frame of one colour.
private func solid(y: UInt8, cb: UInt8, cr: UInt8) -> CVPixelBuffer {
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

/// RGBA bytes of an image, rows from the top.
private func pixels(_ image: CGImage) -> (bytes: [UInt8], width: Int) {
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (px, w)
}

@MainActor @Test func barsShowTheWallsGlowDimmedWithSharpEdges() async throws {
    // the wall's glow for one 4:3 tile with strips left and right, as the app renders it
    let size = CGSize(width: 1600, height: 360)
    let slot = CGRect(x: 480, y: 0, width: 640, height: 360), active = CGRect(x: 0.125, y: 0, width: 0.75, height: 1)
    let e = try #require(GlowGeometry.emitters([(slot: 1, frame: slot, active: active)], in: size).first)
    let r = GlowGeometry.rects(for: e.picture, in: size)
    let renderer = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                             spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    let item = GlowRenderer.Item(frame: solid(y: 63, cb: 102, cr: 240), wash: r.wash, spill: r.spill,
                                 tile: GlowGeometry.onCanvas(e.picture, in: size), sides: e.sides, active: active,
                                 slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    let surface: IOSurface = await withCheckedContinuation { done in
        renderer.render([item], size: GlowGeometry.canvas(for: size)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    let canvas = CGContext(data: surface.baseAddress, width: surface.width, height: surface.height, bitsPerComponent: 8,
                           bytesPerRow: surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
    surface.unlock(options: .readOnly, seed: nil)
    // the slot's part of the canvas, as the glow layer shows it behind the tile
    let m = GlowGeometry.margin
    let glow = Image(decorative: canvas, scale: 1).resizable()
        .frame(width: size.width + 2 * m, height: size.height + 2 * m)
        .offset(x: -m - slot.minX, y: -m - slot.minY)
        .frame(width: slot.width, height: slot.height, alignment: .topLeading)
        .clipped()
        .background(.black)
    let picture = CGRect(x: 80, y: 0, width: 480, height: 360)
    func draw(_ view: some View) throws -> (bytes: [UInt8], width: Int) {
        let r = ImageRenderer(content: view.frame(width: slot.width, height: slot.height))
        r.scale = 1
        // as the window server blends, on the display's encoded values
        r.colorMode = .nonLinear
        return pixels(try #require(r.cgImage))
    }
    let plain = try draw(glow)
    let shaded = try draw(ZStack(alignment: .topLeading) { glow; BarShade(size: slot.size, picture: picture) })
    func px(_ p: (bytes: [UInt8], width: Int), _ x: Int, _ y: Int) -> [Double] {
        let i = (y * p.width + x) * 4
        return (0..<3).map { Double(p.bytes[i + $0]) }
    }
    // the glow is lit in both bars, so the comparison below means something
    #expect(px(plain, 70, 180).max()! > 40 && px(plain, 570, 180).max()! > 40, "\(px(plain, 70, 180)) \(px(plain, 570, 180))")
    // across both bars and the picture between, on three rows
    for y in [20, 180, 340] {
        for x in Array(0..<79) + Array(561..<640) {
            let a = px(plain, x, y), b = px(shaded, x, y)
            for c in 0..<3 {
                #expect(abs(b[c] - a[c] * BarShade.defaultGlow) <= 1.5, "bar at x \(x), y \(y): \(b) is \(a) × \(BarShade.defaultGlow)")
            }
        }
        for x in [81, 320, 558] {
            #expect(px(shaded, x, y) == px(plain, x, y), "the picture's area isn't shaded at x \(x), y \(y)")
        }
    }
}
