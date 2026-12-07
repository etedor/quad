import Foundation
import IOSurface

/// A finished glow, half float RGBA, as 8-bit BGRA premultiplied, the way the tests read pixels.
func eightBit(_ s: IOSurface) -> IOSurface {
    let out = IOSurface(properties: [.width: s.width, .height: s.height, .bytesPerElement: 4,
                                     .pixelFormat: UInt32(0x4247_5241)])!  // 'BGRA'
    s.lock(options: .readOnly, seed: nil)
    out.lock(options: [], seed: nil)
    defer {
        out.unlock(options: [], seed: nil)
        s.unlock(options: .readOnly, seed: nil)
    }
    for y in 0..<s.height {
        let from = (s.baseAddress + y * s.bytesPerRow).assumingMemoryBound(to: Float16.self)
        let to = (out.baseAddress + y * out.bytesPerRow).assumingMemoryBound(to: UInt8.self)
        for x in 0..<s.width {
            func unorm(_ c: Int) -> UInt8 { UInt8((min(max(Float(from[x * 4 + c]), 0), 1) * 255).rounded()) }
            to[x * 4] = unorm(2)
            to[x * 4 + 1] = unorm(1)
            to[x * 4 + 2] = unorm(0)
            to[x * 4 + 3] = unorm(3)
        }
    }
    return out
}
