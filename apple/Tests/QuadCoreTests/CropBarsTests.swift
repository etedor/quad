import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import ImageIO
import Testing
import simd
@testable import QuadCore

private let view = CGSize(width: 1600, height: 900)
/// Four equal 16:9 tiles that fill the view.
private let fourEqual = [
    (slot: 1, frame: CGRect(x: 0, y: 0, width: 800, height: 450)),
    (slot: 2, frame: CGRect(x: 800, y: 0, width: 800, height: 450)),
    (slot: 3, frame: CGRect(x: 0, y: 450, width: 800, height: 450)),
    (slot: 4, frame: CGRect(x: 800, y: 450, width: 800, height: 450)),
]
private let whole = ActiveAreas.whole
// 4:3 in 16:9: an eighth of the width each side
private let pillarbox = CGRect(x: 0.125, y: 0, width: 0.75, height: 1)
private let letterbox = CGRect(x: 0, y: 0.12, width: 1, height: 0.76)

private func emitters(_ active: [Int: CGRect]) -> [Int: (picture: CGRect, sides: Set<GlowGeometry.Side>, slotSides: Set<GlowGeometry.Side>)] {
    let placed = fourEqual.map { (slot: $0.slot, frame: $0.frame, active: active[$0.slot] ?? whole) }
    return Dictionary(uniqueKeysWithValues: GlowGeometry.emitters(placed, in: view).map { ($0.slot, ($0.picture, $0.sides, $0.slotSides)) })
}

@Test func aPillarboxedTileInFourEqualLightsItsBars() {
    let e = emitters([2: pillarbox])
    #expect(Set(e.keys) == [2])
    #expect(e[2]?.picture == CGRect(x: 900, y: 0, width: 600, height: 450))
    #expect(e[2]?.sides == [.left, .right])
    // the slots fill the view, so the light stops at the slot on every side
    #expect(e[2]?.slotSides == [])
}

@Test func aLetterboxedTileInFourEqualLightsItsBars() {
    let e = emitters([3: letterbox])
    #expect(Set(e.keys) == [3])
    #expect(e[3]?.sides == [.top, .bottom])
    #expect(e[3]?.slotSides == [])
}

@Test func withoutBarsFourEqualLightsNothing() {
    #expect(emitters([:]).isEmpty)
    #expect(GlowGeometry.lit(fourEqual, in: view).isEmpty)
}

@Test func withoutBarsATileLightsWhatItLitBefore() {
    // one tile in a wider view: strips left and right
    let size = CGSize(width: 1600, height: 450)
    let placed = [(slot: 1, frame: CGRect(x: 400, y: 0, width: 800, height: 450), active: whole)]
    let e = GlowGeometry.emitters(placed, in: size)
    let before = GlowGeometry.edges(placed.map { ($0.slot, $0.frame) }, in: size)
    #expect(e.count == 1 && e[0].sides == before[0].sides && e[0].slotSides == before[0].sides)
    #expect(e[0].picture == placed[0].frame)
}

@Test func aPillarboxedTileBesideAStripLightsOnIntoIt() {
    let size = CGSize(width: 1600, height: 450)
    let placed = [(slot: 1, frame: CGRect(x: 400, y: 0, width: 800, height: 450), active: pillarbox)]
    let e = GlowGeometry.emitters(placed, in: size)
    #expect(e[0].sides == [.left, .right] && e[0].slotSides == [.left, .right])
}

@Test func aNewAreaEasesInOverTheTransition() {
    let areas = ActiveAreas()
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buf)
    let frame = buf!
    CVPixelBufferLockBaseAddress(frame, [])
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(frame, plane)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane)
        for y in 0..<CVPixelBufferGetHeightOfPlane(frame, plane) {
            for x in 0..<stride {
                // black columns at both sides, mid grey between
                let bar = plane == 0 && (x < 8 || x >= 56)
                base[y * stride + x] = plane == 1 ? 128 : bar ? 16 : 120 + UInt8((x * 7 + y * 3) % 40)
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    let t0 = Date(timeIntervalSince1970: 0)
    for i in 0..<3 { areas.read(1, frame: frame, now: t0 + Double(i)) }
    let settled = areas.rects[1]!
    #expect(abs(settled.minX - 0.125) < 0.02 && abs(settled.width - 0.75) < 0.02, "\(settled)")
    let halfway = areas.current(1, at: t0 + 2 + ActiveAreas.transition / 2)
    #expect(abs(halfway.minX - 0.0625) < 0.01, "\(halfway)")
    #expect(areas.current(1, at: t0 + 3) == settled)
}

@MainActor @Test func lightFromCroppedBarsStaysInItsSlot() async throws {
    // a pillarboxed red picture in its slot, with neighbours' slots left and right of it
    let r = try #require(GlowRenderer(washSigma: 16, spillSigma: 8))
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ] as CFDictionary, &buf)
    let frame = buf!
    CVPixelBufferLockBaseAddress(frame, [])
    for (plane, bytes) in [(0, [UInt8(63)]), (1, [UInt8(102), 240])] {
        let base = CVPixelBufferGetBaseAddressOfPlane(frame, plane)!.assumingMemoryBound(to: UInt8.self)
        let n = CVPixelBufferGetBytesPerRowOfPlane(frame, plane) * CVPixelBufferGetHeightOfPlane(frame, plane)
        for i in 0..<n { base[i] = bytes[i % bytes.count] }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    let slot = CGRect(x: 100, y: 100, width: 160, height: 90), picture = slot.insetBy(dx: 20, dy: 0)
    let grown = { (s: Double) in picture.insetBy(dx: -picture.width * (s - 1) / 2, dy: -picture.height * (s - 1) / 2) }
    let item = GlowRenderer.Item(frame: frame, wash: grown(2.2), spill: grown(1.3), tile: picture, sides: [.left, .right],
                                 slot: (slot, []))
    let surface: IOSurface = await withCheckedContinuation { done in
        r.render([item], size: CGSize(width: 360, height: 300)) { done.resume(returning: $0) }
    }
    surface.lock(options: .readOnly, seed: nil)
    defer { surface.unlock(options: .readOnly, seed: nil) }
    func alpha(_ x: Int) -> Int { Int((surface.baseAddress + (299 - 145) * surface.bytesPerRow).load(fromByteOffset: x * 4 + 3, as: UInt8.self)) }
    // in the left bar, 10 px from the picture; in the neighbour's slot, 30 px past the slot's edge
    let bar = alpha(110), beyond = alpha(70)
    #expect(bar > 30, "the cropped bar glows: \(bar)")
    #expect(beyond < bar * 4 / 10, "the neighbour's slot gets little: \(beyond) vs \(bar)")
}

private func pixels(_ x: Double, _ y: Double, _ w: Double, _ h: Double, in size: CGSize) -> CGRect {
    CGRect(x: x / size.width, y: y / size.height, width: w / size.width, height: h / size.height)
}

private func near(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 1e-9 && abs(a.minY - b.minY) < 1e-9 && abs(a.width - b.width) < 1e-9 && abs(a.height - b.height) < 1e-9
}

@Test func bobRossSnapsToExactlyFourByThree() {
    // 1280×720; cropdetect finds the picture at 964×720 from x 158, a soft edge of 2 px a side
    let hd = CGSize(width: 1280, height: 720)
    let r = ActiveArea.snap(pixels(158, 0, 964, 720, in: hd), aspect: 16.0 / 9)
    #expect(near(r, pixels(160, 0, 960, 720, in: hd)), "\(r)")
}

@Test func sixteenByNineContentIsNotCropped() {
    #expect(ActiveArea.snap(ActiveAreas.whole, aspect: 16.0 / 9) == ActiveAreas.whole)
}

@Test func aScopeMovieSnapsToTwoThirtyNine() {
    // 2.39:1 in 1920×1080: 803 rows of picture, one row of soft edge
    let fhd = CGSize(width: 1920, height: 1080)
    let r = ActiveArea.snap(pixels(0, 138, 1920, 804, in: fhd), aspect: 16.0 / 9)
    let h = 1920 / 2.39
    #expect(near(r, pixels(0, (1080 - h) / 2, 1920, h, in: fhd)), "\(r)")
}

@Test func anOddShapeIsNotCropped() {
    let fhd = CGSize(width: 1920, height: 1080)
    #expect(ActiveArea.snap(pixels(150, 0, 1620, 1080, in: fhd), aspect: 16.0 / 9) == ActiveAreas.whole)
}

@Test func aSlightlyOffCentrePictureIsCentred() {
    let hd = CGSize(width: 1280, height: 720)
    let r = ActiveArea.snap(pixels(164, 0, 960, 720, in: hd), aspect: 16.0 / 9)
    #expect(near(r, pixels(160, 0, 960, 720, in: hd)), "\(r)")
}

@Test func aPictureWellOffCentreIsNotCropped() {
    // the standard shapes sit centred; one side's bar is too narrow for 4:3
    let hd = CGSize(width: 1280, height: 720)
    #expect(ActiveArea.snap(pixels(200, 0, 962, 720, in: hd), aspect: 16.0 / 9) == ActiveAreas.whole)
}

@Test func anSDPictureWiderThanFourByThreeCropsToIt() {
    // 720 SD samples scaled whole: picture 988 px wide from x 146, about 1.37:1
    let hd = CGSize(width: 1280, height: 720)
    let r = ActiveArea.snap(pixels(146, 0, 988, 720, in: hd), aspect: 16.0 / 9)
    #expect(near(r, pixels(160, 0, 960, 720, in: hd)), "\(r)")
}

@Test func darkPictureBesideTheBarsStillCropsToFourByThree() {
    // the bars found reach well into the picture, short of 1:1's
    let hd = CGSize(width: 1280, height: 720)
    let r = ActiveArea.snap(pixels(210, 0, 860, 720, in: hd), aspect: 16.0 / 9)
    #expect(near(r, pixels(160, 0, 960, 720, in: hd)), "\(r)")
}

/// A JPEG fixture's luma on the probe's grid, as `LumaGrid` samples a frame.
private func fixtureGrid(_ name: String) throws -> LumaGrid {
    let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name)")
    let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
    let w = image.width, h = image.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let cols = 320, rows = Int((Double(cols) * Double(h) / Double(w)).rounded())
    var v = [Float](repeating: 0, count: cols * rows)
    for r in 0..<rows {
        for c in 0..<cols {
            var sum: Float = 0
            for (fx, fy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                let x = min(w - 1, Int((Double(c) + fx) * Double(w) / Double(cols)))
                let y = min(h - 1, Int((Double(r) + fy) * Double(h) / Double(rows)))
                let i = (y * w + x) * 4
                sum += (0.2126 * Float(px[i]) + 0.7152 * Float(px[i + 1]) + 0.0722 * Float(px[i + 2])) / 255
            }
            v[r * cols + c] = sum / 4
        }
    }
    return LumaGrid(width: cols, height: rows, values: v)
}

@Test(arguments: ["bobross-backdrop.jpg", "bobross-easel.jpg"])
func realBobRossFramesCropToFourByThree(_ name: String) throws {
    // a studio's near-black backdrop, then a dark easel edge, right beside the bars
    let found = ActiveArea.detect(try fixtureGrid(name))
    let r = ActiveArea.snap(found, aspect: 16.0 / 9)
    #expect(near(r, pixels(160, 0, 960, 720, in: CGSize(width: 1280, height: 720))), "\(name): found \(found), snapped \(r)")
}

@Test func aBobRossFrameCropsToExactlyFourByThree() {
    // 1280×720 with black bars, a 2 px soft edge each side of a textured 4:3 picture at x 158
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buf)
    let frame = buf!
    CVPixelBufferLockBaseAddress(frame, [])
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(frame, plane)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane)
        for y in 0..<CVPixelBufferGetHeightOfPlane(frame, plane) {
            for x in 0..<stride {
                guard plane == 0 else { base[y * stride + x] = 128; continue }
                let inside = (158..<1122).contains(x), soft = (158..<160).contains(x) || (1120..<1122).contains(x)
                base[y * stride + x] = !inside ? 16 : soft ? 40 : 90 + UInt8((x * 13 + y * 7) % 60)
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    let areas = ActiveAreas()
    areas.snaps = true
    for i in 0..<3 { areas.read(1, frame: frame, now: Date(timeIntervalSince1970: Double(i))) }
    let r = try! #require(areas.rects[1])
    #expect(near(r, pixels(160, 0, 960, 720, in: CGSize(width: 1280, height: 720))), "\(r)")
}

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

/// The tiles of a layout as the app hands them to the renderer, each cropped one's slot and
/// picture on the canvas, and its bars in view points.
private func wallItems(_ size: CGSize, _ slots: [CGRect], _ active: [CGRect], _ frames: [CVPixelBuffer], only: Int? = nil)
    -> (items: [GlowRenderer.Item], own: [(item: Int, slot: CGRect, picture: CGRect)], bars: [(slot: CGRect, picture: CGRect)]) {
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: active[$0]) }
    var items: [GlowRenderer.Item] = [], own: [(item: Int, slot: CGRect, picture: CGRect)] = [], bars: [(slot: CGRect, picture: CGRect)] = []
    for e in GlowGeometry.emitters(placed, in: size) where only == nil || e.slot == only {
        let r = GlowGeometry.rects(for: e.picture, in: size)
        if e.picture != e.frame {
            own.append((items.count, GlowGeometry.onCanvas(e.frame, in: size), GlowGeometry.onCanvas(e.picture, in: size)))
            bars.append((e.frame, e.picture))
        }
        items.append(GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                       sides: e.sides, active: active[e.slot - 1], slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides)))
    }
    return (items, own, bars)
}

@MainActor private func draw(_ items: [GlowRenderer.Item], _ size: CGSize, own: [(item: Int, slot: CGRect, picture: CGRect)] = []) async throws -> IOSurface {
    let r = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                      spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    return await withCheckedContinuation { done in r.render(items, size: GlowGeometry.canvas(for: size), own: own) { done.resume(returning: $0) } }
}

/// Every canvas pixel as premultiplied 0–255 RGBA, and whether its centre lies in one of `bars`.
private func canvasPixels(_ s: IOSurface, bars: [(slot: CGRect, picture: CGRect)]) -> [(rgba: [Double], inBar: Bool)] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    var out: [(rgba: [Double], inBar: Bool)] = []
    for y in 0..<s.height {
        let row = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self)
        for x in 0..<s.width {
            let p = CGPoint(x: (Double(x) + 0.5) / k - m, y: (Double(y) + 0.5) / k - m)
            let inBar = bars.contains { $0.slot.insetBy(dx: -1, dy: -1).contains(p) && !$0.picture.insetBy(dx: 1, dy: 1).contains(p) }
            out.append(([2, 1, 0, 3].map { Double(row[x * 4 + $0]) }, inBar))
        }
    }
    return out
}

/// Four tiles in a column with strips left and right: dark blue third, cropped, bright yellow others.
private let column = (size: CGSize(width: 1000, height: 1480),
                      slots: (0..<4).map { CGRect(x: 180, y: 20 + Double($0) * 360, width: 640, height: 360) },
                      active: [whole, whole, pillarbox, whole])
private let yellow = solid(y: 200, cb: 40, cr: 150), darkBlue = solid(y: 70, cb: 170, cr: 112)

@MainActor @Test func outsideCroppedBarsTheGlowIsUnchanged() async throws {
    let w = wallItems(column.size, column.slots, column.active, [yellow, yellow, darkBlue, yellow])
    let now = try await draw(w.items, column.size, own: w.own), then = try await draw(w.items, column.size)
    for (a, b) in zip(canvasPixels(now, bars: w.bars), canvasPixels(then, bars: w.bars)) where !a.inBar {
        #expect(zip(a.rgba, b.rgba).allSatisfy { abs($0 - $1) <= 1 }, "outside the bars: \(a.rgba) vs \(b.rgba)")
    }
}

@MainActor @Test func croppedBarsKeepTheWallsLightnessInTheirTilesColour() async throws {
    let frames = [yellow, yellow, darkBlue, yellow]
    let w = wallItems(column.size, column.slots, column.active, frames)
    let alone = wallItems(column.size, column.slots, column.active, frames, only: 3)
    let now = try await draw(w.items, column.size, own: w.own), wall = try await draw(w.items, column.size)
    let mine = try await draw(alone.items, column.size)
    var checked = 0
    for ((a, b), c) in zip(zip(canvasPixels(now, bars: w.bars), canvasPixels(wall, bars: w.bars)), canvasPixels(mine, bars: w.bars))
        where a.inBar && b.rgba[3] > 40 && c.rgba[3] > 40 {
        let shown = oklab([a.rgba[2], a.rgba[1], a.rgba[0], a.rgba[3]]), shared = oklab([b.rgba[2], b.rgba[1], b.rgba[0], b.rgba[3]])
        let own = oklab([c.rgba[2], c.rgba[1], c.rgba[0], c.rgba[3]])
        func ab(_ v: SIMD3<Double>) -> SIMD2<Double> { SIMD2(v.y, v.z) }
        #expect(abs(shown.x - shared.x) <= 0.01 + 1.0 / 255, "the wall's lightness in the bar: \(shown) vs \(shared)")
        let off = simd_length(ab(shown) - ab(own)), neighbours = simd_length(ab(shared) - ab(own))
        #expect(off <= 0.05 * neighbours + 0.01, "the tile's own colour in the bar: \(shown) own \(own) wall \(shared)")
        checked += 1
    }
    #expect(checked > 20, "bar pixels checked: \(checked)")
}

@MainActor @Test func aLoneCroppedTilesBarsAreUnchanged() async throws {
    let size = CGSize(width: 1600, height: 360), slot = CGRect(x: 480, y: 0, width: 640, height: 360)
    let w = wallItems(size, [slot], [pillarbox], [darkBlue])
    let now = try await draw(w.items, size, own: w.own), then = try await draw(w.items, size)
    for (a, b) in zip(canvasPixels(now, bars: w.bars), canvasPixels(then, bars: w.bars)) {
        #expect(zip(a.rgba, b.rgba).allSatisfy { abs($0 - $1) <= 1 }, "\(a.inBar ? "in" : "outside") the bars: \(a.rgba) vs \(b.rgba)")
    }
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
