import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import ImageIO
import Testing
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

@MainActor private func render(_ r: GlowRenderer, _ items: [GlowRenderer.Item], _ size: CGSize,
                                bars: GlowRenderer.Bars? = nil) async -> IOSurface {
    await withCheckedContinuation { done in r.render(items, size: size, bars: bars) { done.resume(returning: $0) } }
}

/// The glow's colour at a view point, unpremultiplied 0–1 RGB, with alpha, on a canvas for a view
/// whose top-left lies at `origin`.
private func colour(_ s: IOSurface, at p: CGPoint, origin: CGPoint) -> (rgb: [Double], a: Double) {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    let x = Int(((p.x - origin.x + m) * k).rounded(.down)), y = Int(((p.y - origin.y + m) * k).rounded(.down))
    let px = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self) + x * 4
    let a = max(Double(px[3]), 1)
    return ([Double(px[2]) / a, Double(px[1]) / a, Double(px[0]) / a], Double(px[3]) / 255)
}

@MainActor @Test func croppedBarsGlowWithTheirOwnTileAlone() async throws {
    // two 4:3 pictures in adjacent 16:9 slots that fill the view: red left, blue right
    let size = CGSize(width: 1280, height: 360)
    let slots = [CGRect(x: 0, y: 0, width: 640, height: 360), CGRect(x: 640, y: 0, width: 640, height: 360)]
    let pictures = slots.map { GlowGeometry.cropped($0, active: pillarbox) }
    let frames = [solid(y: 63, cb: 102, cr: 240), solid(y: 32, cb: 240, cr: 118)]
    func blur() throws -> GlowRenderer {
        try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                  spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    }
    // the red tile's right bar, beside the blue tile's left bar
    let redBar = CGPoint(x: 620, y: 180), blueBar = CGPoint(x: 660, y: 180)

    // the shared canvas, as the strips use it: blue light reaches the red tile's bar
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: pillarbox) }
    let shared = GlowGeometry.emitters(placed, in: size).map { e in
        let r = GlowGeometry.rects(for: e.picture, in: size)
        return GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                 sides: e.sides, active: pillarbox, slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    }
    let wall = await render(try blur(), shared, GlowGeometry.canvas(for: size))
    let leak = colour(wall, at: redBar, origin: .zero)
    #expect(leak.rgb[2] > 0.15, "the shared canvas mixes blue into the red bar: \(leak)")

    // each tile's own bar glow
    for (i, other) in [(0, 2), (1, 0)] {
        let g = try #require(GlowGeometry.barGlow(slot: slots[i], picture: pictures[i], in: size))
        let item = GlowRenderer.Item(frame: frames[i], wash: g.wash, spill: g.spill, tile: g.tile, sides: g.sides, active: pillarbox)
        let own = await render(try blur(), [item], g.canvas)
        let c = colour(own, at: i == 0 ? redBar : blueBar, origin: slots[i].origin)
        #expect(c.a > 0.2, "tile \(i + 1)'s bar glows: \(c)")
        #expect(c.rgb[other] < 0.05, "tile \(i + 1)'s bar holds none of its neighbour's colour: \(c)")
    }
}

@MainActor @Test func aCroppedTilesGlowFallsOffAsOneAcrossItsSlotBorder() async throws {
    // one 4:3 picture in a slot with strips left and right: its own glow in the bar, the wall's
    // in the strip, sampled from the picture's right edge out past the slot's
    let size = CGSize(width: 1600, height: 360)
    let slot = CGRect(x: 480, y: 0, width: 640, height: 360), picture = GlowGeometry.cropped(slot, active: pillarbox)
    let frame = solid(y: 63, cb: 102, cr: 240)
    func blur() throws -> GlowRenderer {
        try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                  spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    }
    let e = GlowGeometry.emitters([(slot: 1, frame: slot, active: pillarbox)], in: size)[0]
    let r = GlowGeometry.rects(for: e.picture, in: size)
    let item = GlowRenderer.Item(frame: frame, wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                 sides: e.sides, active: pillarbox, slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    let wall = await render(try blur(), [item], GlowGeometry.canvas(for: size))
    let g = try #require(GlowGeometry.barGlow(slot: slot, picture: picture, in: size))
    let own = await render(try blur(), [GlowRenderer.Item(frame: frame, wash: g.wash, spill: g.spill, tile: g.tile, sides: g.sides, active: pillarbox)], g.canvas)
    // the bar as shown, before its dimming, then the strip
    let line = stride(from: picture.maxX, to: slot.maxX, by: 10).map { colour(own, at: CGPoint(x: $0, y: 180), origin: slot.origin).a }
        + stride(from: slot.maxX, through: slot.maxX + 200, by: 10).map { colour(wall, at: CGPoint(x: $0, y: 180), origin: .zero).a }
    #expect(zip(line, line.dropFirst()).allSatisfy { $1 <= $0 + 0.005 }, "the glow falls off outward: \(line)")
    let steps = zip(line, line.dropFirst()).map { $0 - $1 }
    let border = (slot.maxX - picture.maxX) / 10
    #expect(abs(steps[Int(border) - 1]) < 2 * steps.dropFirst(Int(border) - 3).prefix(5).filter { $0 >= 0 }.max()!,
            "no step where the bar meets the strip: \(line)")
}

/// Premultiplied 0–255 BGRA at a view point on a canvas whose view's top-left is `origin`: the
/// colour on screen, over the window's black.
private func onScreen(_ s: IOSurface, at p: CGPoint, origin: CGPoint) -> [Double] {
    s.lock(options: .readOnly, seed: nil)
    defer { s.unlock(options: .readOnly, seed: nil) }
    let k = GlowGeometry.pxPerPt, m = GlowGeometry.margin
    let x = Int(((p.x - origin.x + m) * k).rounded(.down)), y = Int(((p.y - origin.y + m) * k).rounded(.down))
    let px = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: UInt8.self) + x * 4
    return [Double(px[2]), Double(px[1]), Double(px[0])]
}

@MainActor @Test func aCroppedTilesBarsMeetTheStripWithoutASeam() async throws {
    // four tiles in a column with strips left and right; the third, dark blue, is cropped to 4:3,
    // between bright yellow neighbours
    let size = CGSize(width: 1000, height: 1480)
    let slots = (0..<4).map { CGRect(x: 180, y: 20 + Double($0) * 360, width: 640, height: 360) }
    let active = [whole, whole, pillarbox, whole]
    let yellow = solid(y: 200, cb: 40, cr: 150), blue = solid(y: 70, cb: 170, cr: 112)
    let frames = [yellow, yellow, blue, yellow]
    func blur() throws -> GlowRenderer {
        try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                  spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    }
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: active[$0]) }
    let items = GlowGeometry.emitters(placed, in: size).map { e in
        let r = GlowGeometry.rects(for: e.picture, in: size)
        return GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                 sides: e.sides, active: active[e.slot - 1], slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    }
    let wall = await render(try blur(), items, GlowGeometry.canvas(for: size))
    let e3 = try #require(GlowGeometry.emitters(placed, in: size).first { $0.slot == 3 })
    let g = try #require(GlowGeometry.barGlow(slot: e3.frame, picture: e3.picture, in: size))
    let bars = GlowRenderer.Bars(wall: wall, offset: g.offset, slot: g.slotOnCanvas, strips: e3.slotSides,
                                 band: 40 * GlowGeometry.pxPerPt, dim: 0.65)
    let own = await render(try blur(), [GlowRenderer.Item(frame: blue, wash: g.wash, spill: g.spill, tile: g.tile, sides: g.sides, active: pillarbox)],
                           g.canvas, bars: bars)
    // a row through the middle of the third tile, from the picture's right edge to the view's
    for y in [e3.frame.midY, e3.frame.minY + 40, e3.frame.maxY - 40] {
        let xs = Array(stride(from: e3.picture.maxX, to: size.width, by: 10))
        let row: [[Double]] = xs.map { x -> [Double] in
            let p = CGPoint(x: x, y: y)
            return x < e3.frame.maxX ? onScreen(own, at: p, origin: e3.frame.origin) : onScreen(wall, at: p, origin: .zero)
        }
        let grey: [Double] = row.map { c -> Double in 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2] }
        let steps = zip(grey, grey.dropFirst()).map { abs($1 - $0) }
        for i in steps.indices {
            let around = [i > 0 ? steps[i - 1] : 0, i + 1 < steps.count ? steps[i + 1] : 0].max()!
            #expect(steps[i] <= 2 * around + 2, "a step at x \(xs[i]) on row \(y): \(grey.map { Int($0) })")
        }
        // by the picture, outside the band, the bar holds the tile's blue, not its neighbours' yellow
        let near = row[1]
        #expect(near[0] < 0.25 * max(near[2], 1), "the bar by the picture is the tile's own colour: \(near)")
    }
}
