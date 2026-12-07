import AppKit
import AVFoundation
import SwiftUI
import CoreVideo
import ImageIO
import Metal
import QuadCore
import QuartzCore
import Testing
@testable import Quad

/// A 64×36 video-range frame: `at(x, y)` gives each pixel's (y, cb, cr), y from the top.
private func frame(_ at: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CVPixelBuffer {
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
                if plane == 0 { base[y * stride + x] = c.0 } else { base[y * stride + 2 * x] = c.1; base[y * stride + 2 * x + 1] = c.2 }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(b, [])
    return b
}

/// The owner's wall: 2×2 at 440 × 450, bobross top-right cropped to 4:3, jeukes bottom-left dark
/// with a bright blue top-left, panduh and psyer dark grey.
private let size = CGSize(width: 440, height: 450)
private let slots = [CGRect(x: 0, y: 101, width: 220, height: 124), CGRect(x: 220, y: 101, width: 220, height: 124),
                     CGRect(x: 0, y: 225, width: 220, height: 124), CGRect(x: 220, y: 225, width: 220, height: 124)]
private let whole = CGRect(x: 0, y: 0, width: 1, height: 1), fourByThree = CGRect(x: 0.125, y: 0, width: 0.75, height: 1)
private let active = [whole, fourByThree, whole, whole]
private let frames = [frame { _, _ in (60, 128, 128) }, frame { _, _ in (110, 128, 128) },
                      frame { x, y in x < 24 && y < 14 ? (60, 230, 100) : (50, 128, 128) }, frame { _, _ in (60, 128, 128) }]

/// The glow view as the wall shows it, drawn by Core Animation itself into a texture: RGBA bytes,
/// rows from the top.
@MainActor private func composite(skip: Int? = nil) async throws -> (bytes: [UInt8], width: Int) {
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: active[$0]) }
    var items: [GlowRenderer.Item] = [], own: [Int: (slot: Int, bars: [CGRect])] = [:]
    for e in GlowGeometry.emitters(placed, in: size) where e.slot != skip {
        let r = GlowGeometry.rects(for: e.picture, in: size)
        if e.picture != e.frame { own[items.count] = (e.slot, GlowGeometry.bars(slot: e.frame, picture: e.picture)) }
        items.append(GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                       sides: e.sides, active: active[e.slot - 1], slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides)))
    }
    let renderer = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                             spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    let (wall, mine): (IOSurface, [Int: IOSurface]) = await withCheckedContinuation { done in
        renderer.render(items, size: GlowGeometry.canvas(for: size), own: Array(own.keys)) { done.resume(returning: ($0, $1)) }
    }
    let feed = GlowFeed()
    feed.update([], tiles: [], size: size, cropBars: true)
    let view = GlowNSView(feed: feed)
    view.frame = CGRect(origin: .zero, size: size)
    view.layout()
    view.show(wall: wall, own: own.compactMap { i, o in mine[i].map { (o.slot, o.bars, $0) } })
    let root = try #require(view.layer)
    root.backgroundColor = CGColor(gray: 0, alpha: 1)
    let device = try #require(MTLCreateSystemDefaultDevice())
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
    d.usage = [.renderTarget, .shaderRead]
    d.storageMode = .shared
    let texture = try #require(device.makeTexture(descriptor: d))
    let ca = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    ca.layer = root
    ca.bounds = root.bounds
    CATransaction.flush()
    ca.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
    ca.addUpdate(root.bounds)
    ca.render()
    ca.endFrame()
    // CARenderer draws on a queue of its own
    try await Task.sleep(for: .milliseconds(300))
    var bgra = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
    texture.getBytes(&bgra, bytesPerRow: Int(size.width) * 4, from: MTLRegionMake2D(0, 0, Int(size.width), Int(size.height)), mipmapLevel: 0)
    // the texture's rows run up from the bottom, as the layer's y does
    let w = Int(size.width), h = Int(size.height)
    var rgba = [UInt8](repeating: 0, count: bgra.count)
    for y in 0..<h {
        for x in 0..<w {
            let from = ((h - 1 - y) * w + x) * 4, to = (y * w + x) * 4
            rgba[to] = bgra[from + 2]; rgba[to + 1] = bgra[from + 1]; rgba[to + 2] = bgra[from]; rgba[to + 3] = bgra[from + 3]
        }
    }
    return (rgba, w)
}

private func pixel(_ s: (bytes: [UInt8], width: Int), _ x: Int, _ y: Int) -> [Int] {
    let i = (y * s.width + x) * 4
    return (0..<4).map { Int(s.bytes[i + $0]) }
}

@MainActor @Test func theWallShowsNoNeighboursLightInACroppedTilesBars() async throws {
    let with = try await composite(), without = try await composite(skip: 3)
    if let path = ProcessInfo.processInfo.environment["REAL_PNG"] {
        var bytes = with.bytes
        let ctx = CGContext(data: &bytes, width: with.width, height: Int(size.height),
                            bitsPerComponent: 8, bytesPerRow: with.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
    }
    // jeukes's share of the glow in bobross's left bar, x 220–247.5, y 101–225
    var worst = 0.0, at = (0, 0)
    for y in stride(from: 104, to: 224, by: 4) {
        for x in stride(from: 222, to: 247, by: 3) {
            let a = pixel(with, x, y), b = pixel(without, x, y)
            let share = Double(zip(a.prefix(3), b.prefix(3)).map { abs($0 - $1) }.max()!) / Double(max(a.prefix(3).max()!, 1))
            if share > worst { worst = share; at = (x, y) }
        }
    }
    print("REAL worst share \(worst) at \(at): with \(pixel(with, at.0, at.1)) without \(pixel(without, at.0, at.1))")
    #expect(worst < 0.05, "jeukes's light in bobross's left bar, on the real composite: \(worst) at \(at)")
}

@MainActor @Test func theBarsDimEvenlyToTheirEdges() throws {
    // a 4:3 picture in a 220 × 124 slot over white: bars 27.5 pt wide, each one even shade
    let view = CroppedVideo(active: fourByThree) { PlayerLayerView(player: AVPlayer()) }.frame(width: 220, height: 124).background(.white)
    let r = ImageRenderer(content: view)
    r.scale = 1
    r.colorMode = .nonLinear
    let image = try #require(r.cgImage)
    var px = [UInt8](repeating: 0, count: 220 * 124 * 4)
    let ctx = CGContext(data: &px, width: 220, height: 124, bitsPerComponent: 8, bytesPerRow: 220 * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 220, height: 124))
    func grey(_ x: Int, _ y: Int) -> Int { Int(px[(y * 220 + x) * 4]) }
    let shade = Int((255 * CroppedVideoDefaults.barGlow).rounded())
    for y in [0, 62, 123] {
        for x in Array(0...26) + Array(193...219) {
            #expect(abs(grey(x, y) - shade) <= 1, "the bar at x \(x), y \(y): \(grey(x, y)), want \(shade)")
        }
    }
}

@MainActor @Test func theGlowsFadesDitherRatherThanBand() async throws {
    // 1 large and 3 small at 1920 × 1080, dim pictures: in 8 bits the strips' fades fell into
    // bands of one value hundreds of points long; from a float glow Core Animation dithers them
    let size = CGSize(width: 1920, height: 1080)
    let slots = [CGRect(x: 0, y: 135, width: 1440, height: 810), CGRect(x: 1440, y: 0, width: 480, height: 270),
                 CGRect(x: 1440, y: 270, width: 480, height: 270), CGRect(x: 1440, y: 540, width: 480, height: 270)]
    let frames = [frame { _, _ in (60, 140, 120) }, frame { _, _ in (80, 110, 150) }, frame { _, _ in (45, 128, 128) }, frame { _, _ in (70, 150, 110) }]
    let placed = slots.indices.map { (slot: $0 + 1, frame: slots[$0], active: whole) }
    let items = GlowGeometry.emitters(placed, in: size).map { e in
        let r = GlowGeometry.rects(for: e.picture, in: size)
        return GlowRenderer.Item(frame: frames[e.slot - 1], wash: r.wash, spill: r.spill, tile: GlowGeometry.onCanvas(e.picture, in: size),
                                 sides: e.sides, active: whole, slot: (GlowGeometry.onCanvas(e.frame, in: size), e.slotSides))
    }
    let renderer = try #require(GlowRenderer(washSigma: Float(GlowGeometry.washBlur * GlowGeometry.pxPerPt),
                                             spillSigma: Float(GlowGeometry.spillBlur * GlowGeometry.pxPerPt)))
    let wall: IOSurface = await withCheckedContinuation { done in
        renderer.render(items, size: GlowGeometry.canvas(for: size)) { done.resume(returning: $0) }
    }
    let feed = GlowFeed()
    feed.update([], tiles: [], size: size, cropBars: true)
    let view = GlowNSView(feed: feed)
    view.frame = CGRect(origin: .zero, size: size)
    view.layout()
    view.show(wall: wall, own: [])
    let root = try #require(view.layer)
    root.backgroundColor = CGColor(gray: 0, alpha: 1)
    let device = try #require(MTLCreateSystemDefaultDevice())
    let w = Int(size.width), h = Int(size.height)
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    d.usage = [.renderTarget, .shaderRead]
    d.storageMode = .shared
    let texture = try #require(device.makeTexture(descriptor: d))
    let ca = CARenderer(mtlTexture: texture, options: [kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    ca.layer = root
    ca.bounds = root.bounds
    CATransaction.flush()
    ca.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
    ca.addUpdate(root.bounds)
    ca.render()
    ca.endFrame()
    try await Task.sleep(for: .milliseconds(300))
    var bgra = [UInt8](repeating: 0, count: w * h * 4)
    texture.getBytes(&bgra, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    // the longest run of one value along a row through each strip; rows run up from the bottom
    func longestRun(_ y: Int) -> Int {
        let row = (0..<1440).map { x in let i = ((h - 1 - y) * w + x) * 4; return [bgra[i], bgra[i + 1], bgra[i + 2]] }
        var best = 1, run = 1
        for i in 1..<row.count { run = row[i] == row[i - 1] ? run + 1 : 1; best = max(best, run) }
        return best
    }
    let top = longestRun(67), bottom = longestRun(1012)
    #expect(top < 40 && bottom < 40, "bands along the strips: top \(top) pt, bottom \(bottom) pt")
}
