import CoreVideo
import Foundation
import IOSurface
import Testing
@testable import QuadCore

/// A 64×36 grid: textured mid-grey picture, with `bar` cells set to near black.
private func grid(_ bar: (Int, Int) -> Bool = { _, _ in false }) -> LumaGrid {
    var v: [Float] = []
    for y in 0..<36 {
        for x in 0..<64 {
            v.append(bar(x, y) ? 0.01 : 0.35 + 0.2 * sin(Float(x) * 0.7) * cos(Float(y) * 0.9))
        }
    }
    return LumaGrid(width: 64, height: 36, values: v)
}

private func close(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 1e-6 && abs(a.minY - b.minY) < 1e-6 && abs(a.width - b.width) < 1e-6 && abs(a.height - b.height) < 1e-6
}

private let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

@Test func aBottomLetterboxIsCut() {
    let r = ActiveArea.detect(grid { _, y in y >= 30 })
    #expect(close(r, CGRect(x: 0, y: 0, width: 1, height: 30.0 / 36)), "\(r)")
}

@Test func sidePillarboxesAreCut() {
    let r = ActiveArea.detect(grid { x, _ in x < 8 || x >= 56 })
    #expect(close(r, CGRect(x: 8.0 / 64, y: 0, width: 48.0 / 64, height: 1)), "\(r)")
}

@Test func barsOnAllSidesAreCut() {
    let r = ActiveArea.detect(grid { x, y in x < 6 || x >= 58 || y < 4 || y >= 32 })
    #expect(close(r, CGRect(x: 6.0 / 64, y: 4.0 / 36, width: 52.0 / 64, height: 28.0 / 36)), "\(r)")
}

@Test func aPictureWithoutBarsIsWhole() {
    #expect(close(ActiveArea.detect(grid()), whole))
}

@Test func aDarkSceneWithoutBarsIsWhole() {
    // dark throughout, but with texture: a night scene, not bars
    var seed: UInt32 = 7
    let v = (0..<(64 * 36)).map { _ -> Float in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Float(seed >> 8) / Float(1 << 24) * 0.08
    }
    #expect(close(ActiveArea.detect(LumaGrid(width: 64, height: 36, values: v)), whole))
}

@Test func aBlackFrameIsWhole() {
    // a fade to black would otherwise read as bars on every side
    #expect(close(ActiveArea.detect(grid { _, _ in true }), whole))
}

@Test func theActiveAreaChangesOnlyAfterThreeAgreeingReads() {
    var t = ActiveAreaTracker()
    let boxed = CGRect(x: 0, y: 0.1, width: 1, height: 0.8)
    #expect(close(t.update(boxed), whole))
    #expect(close(t.update(boxed), whole))
    #expect(close(t.update(boxed), boxed))
    // one stray read doesn't move it back
    #expect(close(t.update(whole), boxed))
    #expect(close(t.update(boxed), boxed))
}

/// A 64×36 video-range BT.709 4:2:0 picture whose rows from the top take `row(y)` as (y, cb, cr).
func banded(_ row: (Int) -> (UInt8, UInt8, UInt8)) -> CVPixelBuffer { patterned { _, y in row(y) } }

/// A 64×36 video-range BT.709 4:2:0 picture whose pixels take `at(x, y)` as (y, cb, cr), y from
/// the top; chroma follows each 2×2 block's top-left pixel.
func patterned(_ at: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CVPixelBuffer {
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
                if plane == 0 {
                    base[y * stride + x] = c.0
                } else {
                    base[y * stride + 2 * x] = c.1
                    base[y * stride + 2 * x + 1] = c.2
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

@Test func theProbeFindsALetterboxInAFrame() {
    let p = GlowProbe()
    let frame = banded { y in y >= 30 ? (16, 128, 128) : (63, 102, 240) }
    for i in 0..<3 { p.update(frame, now: Date(timeIntervalSince1970: Double(i) * 2)) }
    #expect(abs(p.active.maxY - 30.0 / 36) < 0.02, "\(p.active)")
    #expect(abs(p.active.minY) < 0.02 && abs(p.active.width - 1) < 0.02)
}

/// Renders one tile lit from the top on a 300×300 canvas and returns the glow 20 px above it as
/// unpremultiplied 0–1 RGB, and its alpha 0–1.
@MainActor private func above(_ frame: CVPixelBuffer, bright: Bool, vivid: Bool = false) async throws -> (rgb: [Double], a: Double) {
    let r = try #require(GlowRenderer(washSigma: 16, spillSigma: 8))
    r.options = GlowRenderer.Options(brightColour: bright, vividColour: vivid)
    let probe = GlowProbe()
    probe.update(frame)
    let tile = CGRect(x: 100, y: 120, width: 100, height: 56)
    let grown = { (s: Double) in tile.insetBy(dx: -tile.width * (s - 1) / 2, dy: -tile.height * (s - 1) / 2) }
    let item = GlowRenderer.Item(frame: frame, wash: grown(2.2), spill: grown(1.3), tile: tile, sides: [.top],
                                 meanL: probe.meanL)
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([item], size: CGSize(width: 300, height: 300)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    let p = (surface.baseAddress + (299 - 196) * surface.bytesPerRow).assumingMemoryBound(to: UInt8.self) + 150 * 4
    let a = max(Double(p[3]), 1)
    return ([Double(p[2]) / a, Double(p[1]) / a, Double(p[0]) / a], Double(p[3]) / 255)
}

@MainActor @Test func aBlackEdgeTakesTheColourWithin() async throws {
    // the top third black, red below: the glow above the tile comes mostly from the black rows
    let frame = banded { y in y < 12 ? (16, 128, 128) : (63, 102, 240) }
    let off = try await above(frame, bright: false), on = try await above(frame, bright: true)
    #expect(on.rgb[0] > 0.4 && on.rgb[0] > 2 * max(on.rgb[1], on.rgb[2]), "red with bright colour: \(on)")
    #expect(on.rgb[0] > 1.5 * off.rgb[0], "redder than without: \(on) vs \(off)")
    #expect(abs(on.a - off.a) < 0.02, "strength still follows coverage: \(on.a) vs \(off.a)")
}

@MainActor @Test func aDarkTileStaysDim() async throws {
    let frame = banded { _ in (26, 122, 138) }
    let off = try await above(frame, bright: false), on = try await above(frame, bright: true)
    let lum = { (c: [Double]) in 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
    #expect(lum(on.rgb) < lum(off.rgb) + 0.02, "\(on) vs \(off)")
    #expect(lum(on.rgb) < 0.15, "\(on)")
}

@MainActor @Test func aSmallRedAreaInAGreyBandLeads() async throws {
    // a grey frame, as a game's HUD, with a red patch an eighth of the band's width at its centre
    let frame = patterned { x, y in y < 12 && (28..<36).contains(x) ? (63, 102, 240) : (110, 124, 132) }
    let bright = try await above(frame, bright: true), vivid = try await above(frame, bright: false, vivid: true)
    #expect(vivid.rgb[0] > 1.6 * max(vivid.rgb[1], vivid.rgb[2]), "clearly red with vivid colour: \(vivid)")
    let saturation = { (c: [Double]) in (c.max()! - c.min()!) / max(c.max()!, 1e-3) }
    #expect(saturation(vivid.rgb) > saturation(bright.rgb) + 0.1, "more vivid than bright colour: \(vivid) vs \(bright)")
    #expect(abs(vivid.a - bright.a) < 0.02, "strength still follows coverage: \(vivid.a) vs \(bright.a)")
}

@MainActor @Test func aGreyBandWithNothingVividKeepsItsColour() async throws {
    let frame = banded { _ in (110, 124, 132) }
    let bright = try await above(frame, bright: true), vivid = try await above(frame, bright: false, vivid: true)
    #expect(zip(vivid.rgb, bright.rgb).allSatisfy { abs($0 - $1) < 0.03 }, "\(vivid) vs \(bright)")
}
