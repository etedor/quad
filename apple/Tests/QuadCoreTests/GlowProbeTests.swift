import CoreVideo
import Foundation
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
private func banded(_ row: (Int) -> (UInt8, UInt8, UInt8)) -> CVPixelBuffer {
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
                let c = row(plane == 0 ? y : 2 * y)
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
