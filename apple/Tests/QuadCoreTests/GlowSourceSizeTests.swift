import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import IOSurface
import Testing
@testable import QuadCore

/// A JPEG fixture as a video-range 4:2:0 frame of `width` × `height`, scaled with Lanczos as
/// VideoToolbox scales for AVPlayerItemVideoOutput.
private func fixtureFrame(_ name: String, width: Int, height: Int) throws -> CVPixelBuffer {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)")
    let image = try #require(CIImage(contentsOf: url))
    let scale = Double(height) / image.extent.height
    let scaled = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: Double(width) / (image.extent.width * scale)])
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ] as CFDictionary, &buf)
    let b = try #require(buf)
    CIContext().render(scaled, to: b, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
    return b
}

/// One tile's glow, cropped to `active`, in a slot with strips left and right, as the app draws it.
@MainActor private func glow(_ frame: CVPixelBuffer, active: CGRect) async throws -> IOSurface {
    let size = CGSize(width: 1600, height: 450), slot = CGRect(x: 400, y: 0, width: 800, height: 450)
    let e = try #require(GlowGeometry.emitters([(slot: 1, frame: slot, active: active)], in: size).first)
    let r = GlowGeometry.rects(for: e.picture, in: size)
    let item = GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                 sides: e.sides, active: active, slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    let renderer = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                             spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    return await withCheckedContinuation { done in renderer.render([item], size: GlowGeometry.canvas(for: size)) { done.resume(returning: eightBit($0)) } }
}

private func bytes(_ s: IOSurface) -> [UInt8] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    var out: [UInt8] = []
    for y in 0..<s.height {
        let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self)
        out += (0..<s.width * 4).map { row[$0] }
    }
    return out
}

private func surfaceImage(_ s: IOSurface) -> CGImage {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    return CGContext(data: s.baseAddress, width: s.width, height: s.height, bitsPerComponent: 8, bytesPerRow: s.bytesPerRow,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.makeImage()!
}

@MainActor @Test(arguments: [("bobross-easel.jpg", true), ("bobross-backdrop.jpg", true), ("bobross-easel.jpg", false)])
func theGlowLooksTheSameFromSmallFrames(_ name: String, cropped: Bool) async throws {
    let active = cropped ? CGRect(x: 0.125, y: 0, width: 0.75, height: 1) : CGRect(x: 0, y: 0, width: 1, height: 1)
    let full = try await glow(try fixtureFrame(name, width: 1280, height: 720), active: active)
    let small = try await glow(try fixtureFrame(name, width: TileModel.glowFrame.width, height: TileModel.glowFrame.height), active: active)
    let a = bytes(full), b = bytes(small)
    let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max()!
    if let dir = ProcessInfo.processInfo.environment["GLOW_SIZE_PNG_DIR"] {
        // full-size frames on top, small ones below
        let top = surfaceImage(full), bottom = surfaceImage(small)
        let ctx = CGContext(data: nil, width: top.width * 4, height: top.height * 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .none
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.draw(top, in: CGRect(x: 0, y: top.height * 4, width: top.width * 4, height: top.height * 4))
        ctx.draw(bottom, in: CGRect(x: 0, y: 0, width: top.width * 4, height: top.height * 4))
        let url = URL(fileURLWithPath: dir).appending(path: "glow-full-vs-320-\(name.replacingOccurrences(of: ".jpg", with: ""))-\(cropped ? "cropped" : "whole").png")
        let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
    }
    print("SIZEDIFF \(name) cropped \(cropped): worst \(worst)")
    #expect(worst <= 2, "\(name): the glow from 320 × 180 frames differs by \(worst) levels")
}

@Test(arguments: ["bobross-easel.jpg", "bobross-backdrop.jpg"])
func theBarProbeReadsSmallFrames(_ name: String) throws {
    let frame = try fixtureFrame(name, width: TileModel.glowFrame.width, height: TileModel.glowFrame.height)
    let areas = ActiveAreas()
    areas.snaps = true
    for i in 0..<3 { areas.read(1, frame: frame, now: Date(timeIntervalSince1970: Double(i))) }
    let r = try #require(areas.rects[1])
    #expect(abs(r.minX - 0.125) < 1e-6 && abs(r.width - 0.75) < 1e-6, "\(name): \(r)")
}
