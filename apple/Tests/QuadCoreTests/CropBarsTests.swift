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
        r.render([item], size: CGSize(width: 360, height: 300)) { done.resume(returning: eightBit($0)) }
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

/// A 64×36 frame of textured picture between black columns 8 wide: a pillarbox.
private func pillarboxedFrame() -> CVPixelBuffer {
    var buf: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buf)
    let frame = buf!
    CVPixelBufferLockBaseAddress(frame, [])
    for plane in 0..<2 {
        let base = CVPixelBufferGetBaseAddressOfPlane(frame, plane)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, plane)
        for y in 0..<CVPixelBufferGetHeightOfPlane(frame, plane) {
            for x in 0..<stride {
                let bar = plane == 0 && (x < 8 || x >= 56)
                base[y * stride + x] = plane == 1 ? 128 : bar ? 16 : 120 + UInt8((x * 7 + y * 3) % 40)
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(frame, [])
    return frame
}

/// Reads the frame in the background as the wall does, once a simulated second, and waits for it.
@MainActor private func readAndWait(_ areas: ActiveAreas, _ frames: [(slot: Int, frame: CVPixelBuffer, count: Int)], at s: Double) async throws {
    areas.readInBackground(frames, now: Date(timeIntervalSince1970: s))
    while areas.reading { try await Task.sleep(for: .milliseconds(10)) }
}

@MainActor @Test func barsReadOffTheMainThreadSettleAsOnIt() async throws {
    // the once-a-second read measures frames on a queue of its own and settles on the main thread
    let frame = pillarboxedFrame()
    let background = ActiveAreas(), main = ActiveAreas()
    for i in 0..<3 {
        background.readInBackground([(slot: 1, frame: frame, count: i + 1)], now: Date(timeIntervalSince1970: Double(i)))
        // a read still running skips the next
        background.readInBackground([(slot: 1, frame: frame, count: i + 1)], now: Date(timeIntervalSince1970: Double(i)))
        while background.reading { try await Task.sleep(for: .milliseconds(10)) }
        main.read(1, frame: frame, now: Date(timeIntervalSince1970: Double(i)))
    }
    #expect(background.rects[1] == main.rects[1], "\(String(describing: background.rects[1])) vs \(String(describing: main.rects[1]))")
}

@MainActor @Test func aCropNeedsFreshFramesToStay() async throws {
    // the tile's video output stops handing over frames, and the last one it gave had bars: read
    // again and again, it must not hold the crop
    let frame = pillarboxedFrame(), areas = ActiveAreas()
    areas.snaps = true
    for i in 0..<3 { try await readAndWait(areas, [(1, frame, i + 1)], at: Double(i)) }
    let cropped = try #require(areas.rects[1])
    #expect(cropped.minX > 0.05, "fresh frames with bars crop: \(cropped)")
    for s in 3..<6 { try await readAndWait(areas, [(1, frame, 3)], at: Double(s)) }
    #expect(areas.rects[1] == cropped, "still cropped within the window")
    for s in 6..<10 { try await readAndWait(areas, [(1, frame, 3)], at: Double(s)) }
    #expect((areas.rects[1] ?? ActiveAreas.whole) == ActiveAreas.whole, "the same frame read on: \(String(describing: areas.rects[1]))")
}

@MainActor @Test func freshFramesWithBarsKeepTheCrop() async throws {
    let frame = pillarboxedFrame(), areas = ActiveAreas()
    areas.snaps = true
    for i in 0..<12 { try await readAndWait(areas, [(1, frame, i + 1)], at: Double(i)) }
    #expect((areas.rects[1]?.minX ?? 0) > 0.05, "\(String(describing: areas.rects[1]))")
}

@MainActor @Test func aSlotLeftOutOfTheReadsLosesItsCrop() async throws {
    // a tile with no frame at all drops out of the reads; its crop lapses as a stale one does
    let frame = pillarboxedFrame(), other = pillarboxedFrame(), areas = ActiveAreas()
    areas.snaps = true
    for i in 0..<3 { try await readAndWait(areas, [(1, frame, i + 1), (2, other, i + 1)], at: Double(i)) }
    #expect((areas.rects[1]?.minX ?? 0) > 0.05)
    for s in 3..<10 { try await readAndWait(areas, [(2, other, s + 1)], at: Double(s)) }
    #expect((areas.rects[1] ?? ActiveAreas.whole) == ActiveAreas.whole, "\(String(describing: areas.rects[1]))")
    #expect((areas.rects[2]?.minX ?? 0) > 0.05, "the slot still read keeps its crop")
}
