import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import QuadCore

/// A frame of light, even picture (luma `level`, 0–1) in `format`, `width` × `height`, every
/// plane-0 byte past the picture's width left zero; `dark` rows at the bottom are black, as a
/// decoder's padding rows can be, and `clean` attaches a clean aperture of the picture alone.
private func frame(_ format: OSType, width: Int = 1920, height: Int = 1080, level: Double = 0.78,
                   dark: Int = 0, clean: Int? = nil, alignment: Int? = nil) -> CVPixelBuffer {
    var attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
    if let alignment { attrs[kCVPixelBufferBytesPerRowAlignmentKey as String] = alignment }
    var b: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, format, attrs as CFDictionary, &b)
    let f = b!
    let ten = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    let full = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
    CVPixelBufferLockBaseAddress(f, [])
    let base = CVPixelBufferGetBaseAddressOfPlane(f, 0)!, stride = CVPixelBufferGetBytesPerRowOfPlane(f, 0)
    memset(base, 0, stride * CVPixelBufferGetHeightOfPlane(f, 0))
    for y in 0..<(height - dark) {
        for x in 0..<width {
            if ten {
                let v10 = UInt16(full ? level * 1023 : 64 + level * 876)
                base.storeBytes(of: (v10 << 6).littleEndian, toByteOffset: y * stride + 2 * x, as: UInt16.self)
            } else {
                base.storeBytes(of: UInt8(full ? level * 255 : 16 + level * 219), toByteOffset: y * stride + x, as: UInt8.self)
            }
        }
    }
    let chroma = CVPixelBufferGetBaseAddressOfPlane(f, 1)!
    memset(chroma, ten ? 0x80 : 128, CVPixelBufferGetBytesPerRowOfPlane(f, 1) * CVPixelBufferGetHeightOfPlane(f, 1))
    CVPixelBufferUnlockBaseAddress(f, [])
    if let clean {
        CVBufferSetAttachment(f, kCVImageBufferCleanApertureKey, [
            kCVImageBufferCleanApertureWidthKey: width, kCVImageBufferCleanApertureHeightKey: clean,
            kCVImageBufferCleanApertureHorizontalOffsetKey: 0, kCVImageBufferCleanApertureVerticalOffsetKey: -(height - clean) / 2,
        ] as CFDictionary, .shouldPropagate)
    }
    return f
}

/// What the probe makes of a frame: the grid's mean, and the area it would crop to.
private func probe(_ f: CVPixelBuffer) throws -> (mean: Float, crop: CGRect) {
    let g = try #require(LumaGrid(f))
    let found = ActiveArea.detect(g)
    return (g.values.reduce(0, +) / Float(g.values.count),
            ActiveArea.snap(found, aspect: Double(CVPixelBufferGetWidth(f)) / Double(CVPixelBufferGetHeight(f))))
}

@Test func lumaGridReadsEveryFormatTheOutputCanGive() throws {
    for (name, format) in [("420v", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), ("420f", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange),
                           ("x420", kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange), ("xf20", kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)] {
        let p = try probe(frame(format))
        #expect(abs(p.mean - 0.78) < 0.02, "\(name): mean \(p.mean)")
        #expect(p.crop == ActiveAreas.whole, "\(name): crops \(p.crop)")
    }
}

@Test func lumaGridSkipsRowPaddingBeyondTheWidth() throws {
    let p = try probe(frame(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, width: 1000, height: 562, alignment: 512))
    #expect(abs(p.mean - 0.78) < 0.02 && p.crop == ActiveAreas.whole, "\(p)")
}

@Test func lumaGridReadsOnlyTheCleanAperture() throws {
    // a decoder's 1088 rows, 8 of them black padding below a 1080-row picture
    let p = try probe(frame(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, height: 1088, dark: 8, clean: 1080))
    #expect(abs(p.mean - 0.78) < 0.02 && p.crop == ActiveAreas.whole, "\(p)")
}
