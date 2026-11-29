import CoreVideo
import Metal
import MetalPerformanceShaders

/// The edge glow: each side of a tile that faces an empty strip (GlowGeometry.edges) lights the
/// strip with the band of the picture along that side, carried straight out and fading with
/// distance, so the nearest tile's colour leads and two tiles mix only where their sides meet.
/// The colours are weighed and mixed in Oklab, and the mix keeps the sides' mean chroma, so two
/// vivid hues meet as a vivid hue between them; a plain mean in Oklab, as in linear RGB, cancels
/// chroma between distant hues and greys the seam. Two small half-float canvases, two blurs.
public final class EdgeGlowRenderer {
    public struct Item {
        public let frame: CVPixelBuffer
        /// The tile on the canvas, in canvas pixels, y up.
        public let tile: CGRect
        public let sides: Set<GlowGeometry.Side>

        public init(frame: CVPixelBuffer, tile: CGRect, sides: Set<GlowGeometry.Side>) {
            self.frame = frame
            self.tile = tile
            self.sides = sides
        }
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let edge: MTLRenderPipelineState
    private let compose: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private var blur: MPSImageGaussianBlur

    /// The edge glow's look, in view points where it's a length. The defaults are the first
    /// trial's, which fixed the dominance, the occlusion and the grey seams.
    public struct Tuning: Equatable {
        /// Opacity right at a side, 0–1.
        public var strength: Float = 0.75
        /// Chroma against the sides' own; 1 keeps it.
        public var chroma: Float = 1
        /// The Gaussian sigma of the fade out from a side.
        public var falloff: Float = 110
        /// The Gaussian sigma of the final softening.
        public var softness: Float = 40
        /// The stretch of the side a point takes its colour from: this much, plus `spreadSlope`
        /// times its distance from the side.
        public var spread: Float = 5
        public var spreadSlope: Float = 0
        /// Noise against visible steps in dim gradients, in 8-bit steps; 0 is none.
        public var dither: Float = 0
        public init() {}
    }

    public var tuning: Tuning {
        didSet {
            if tuning.softness != oldValue.softness {
                blur = MPSImageGaussianBlur(device: device, sigma: px(tuning.softness))
            }
        }
    }

    private func px(_ pt: Float) -> Float { pt * Float(GlowGeometry.pxPerPt) }
    private var canvas: Canvas?
    private var pool: (size: CGSize, pool: CVPixelBufferPool)?
    // CA may still show the previous surfaces; holding them stops the pool handing them out again
    private var recent: [CVPixelBuffer] = []
    private var busy = false

    public init?(tuning: Tuning = Tuning()) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        var c: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &c)
        func pipe(_ v: String, _ f: String, _ formats: [MTLPixelFormat], adding: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            for (i, format) in formats.enumerated() {
                d.colorAttachments[i].pixelFormat = format
                if adding, let a = d.colorAttachments[i] {
                    a.isBlendingEnabled = true
                    a.sourceRGBBlendFactor = .one
                    a.sourceAlphaBlendFactor = .one
                    a.destinationRGBBlendFactor = .one
                    a.destinationAlphaBlendFactor = .one
                }
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        // each side adds its weighted Oklab colour, its weight and its weighted chroma; compose
        // divides them by the weight
        guard let cache = c, let edge = pipe("side", "light", [.rgba16Float, .r16Float], adding: true),
              // 16 bits a channel: the glow's wide, dim gradients show steps in 8
              let compose = pipe("full", "compose", [.rgba16Unorm]) else { return nil }
        self.device = device
        self.queue = queue
        self.edge = edge
        self.compose = compose
        self.cache = cache
        self.tuning = tuning
        blur = MPSImageGaussianBlur(device: device, sigma: tuning.softness * Float(GlowGeometry.pxPerPt))
    }

    /// Renders `items` onto a canvas of `size` pixels and hands the result to `done` on the main
    /// queue. Skips the frame while the previous one is still on the GPU.
    public func render(_ items: [Item], size: CGSize, done: @escaping (IOSurface) -> Void) {
        guard !busy, size.width >= 1, size.height >= 1, let c = canvas(size), let out = output(size),
              let cmd = queue.makeCommandBuffer() else { return }
        var held: [CVMetalTexture] = []
        func plane(_ buf: CVPixelBuffer, _ i: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            var t: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, buf, nil, format,
                CVPixelBufferGetWidthOfPlane(buf, i), CVPixelBufferGetHeightOfPlane(buf, i), i, &t
            )
            guard let t else { return nil }
            held.append(t)
            return CVMetalTextureGetTexture(t)
        }
        let pass = MTLRenderPassDescriptor()
        for (i, target) in [c.light, c.chroma].enumerated() {
            pass.colorAttachments[i].texture = target
            pass.colorAttachments[i].loadAction = .clear
            pass.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[i].storeAction = .store
        }
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(edge)
        for item in items {
            guard CVPixelBufferGetPlaneCount(item.frame) == 2,
                  let y = plane(item.frame, 0, .r8Unorm), let cbcr = plane(item.frame, 1, .rg8Unorm) else { continue }
            enc.setFragmentTexture(y, index: 0)
            enc.setFragmentTexture(cbcr, index: 1)
            for side in item.sides {
                var e = Self.edge(side, of: item.tile, canvas: size, falloff: px(tuning.falloff),
                                  spread: px(tuning.spread), spreadSlope: tuning.spreadSlope)
                enc.setVertexBytes(&e, length: MemoryLayout<Edge>.stride, index: 0)
                enc.setFragmentBytes(&e, length: MemoryLayout<Edge>.stride, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        enc.endEncoding()
        blur.encode(commandBuffer: cmd, sourceTexture: c.light, destinationTexture: c.soft)
        blur.encode(commandBuffer: cmd, sourceTexture: c.chroma, destinationTexture: c.softChroma)
        guard let outTex = plane(out, 0, .rgba16Unorm) else { return }
        let fin = MTLRenderPassDescriptor()
        fin.colorAttachments[0].texture = outTex
        fin.colorAttachments[0].loadAction = .dontCare
        fin.colorAttachments[0].storeAction = .store
        guard let comp = cmd.makeRenderCommandEncoder(descriptor: fin) else { return }
        comp.setRenderPipelineState(compose)
        comp.setFragmentTexture(c.soft, index: 0)
        comp.setFragmentTexture(c.softChroma, index: 1)
        var look = SIMD4<Float>(tuning.strength, tuning.chroma, tuning.dither, 0)
        comp.setFragmentBytes(&look, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        comp.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        comp.endEncoding()
        busy = true
        recent.append(out)
        if recent.count > 3 { recent.removeFirst() }
        let frames = items.map(\.frame)
        cmd.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                _ = (held, frames)
                self?.busy = false
                if let s = CVPixelBufferGetIOSurface(out)?.takeUnretainedValue() { done(s) }
            }
        }
        cmd.commit()
    }

    /// One lit side, in canvas pixels, y up: where it starts, the unit vectors along it and out of
    /// the tile, its length, the tile, and how far the light reaches out and past its ends.
    private struct Edge {
        var origin: SIMD2<Float>
        var along: SIMD2<Float>
        var normal: SIMD2<Float>
        var length: Float
        var sigma: Float
        var tile: SIMD4<Float>
        var depth: Float
        var reach: Float
        var canvas: SIMD2<Float>
        var spread: Float
        var spreadSlope: Float
    }

    private static func edge(_ side: GlowGeometry.Side, of t: CGRect, canvas: CGSize, falloff: Float,
                             spread: Float, spreadSlope: Float) -> Edge {
        // on a y-up canvas the view's top side is the tile's maxY
        let (o, a, n): (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>) = switch side {
        case .top: (SIMD2(t.minX, t.maxY), SIMD2(1, 0), SIMD2(0, 1))
        case .bottom: (SIMD2(t.minX, t.minY), SIMD2(1, 0), SIMD2(0, -1))
        case .left: (SIMD2(t.minX, t.minY), SIMD2(0, 1), SIMD2(-1, 0))
        case .right: (SIMD2(t.maxX, t.minY), SIMD2(0, 1), SIMD2(1, 0))
        }
        let length = side == .top || side == .bottom ? t.width : t.height
        let across = side == .top || side == .bottom ? t.height : t.width
        return Edge(
            origin: SIMD2<Float>(o), along: SIMD2<Float>(a), normal: SIMD2<Float>(n),
            length: Float(length), sigma: falloff,
            tile: SIMD4(Float(t.minX), Float(t.minY), Float(t.maxX), Float(t.maxY)),
            // the band of the picture along the side: its outer eighth
            depth: Float(across * 0.125),
            reach: falloff * 3.5,
            canvas: SIMD2(Float(canvas.width), Float(canvas.height)),
            spread: spread, spreadSlope: spreadSlope
        )
    }

    private struct Canvas {
        let size: CGSize
        let light, soft, chroma, softChroma: MTLTexture
    }

    private func canvas(_ size: CGSize) -> Canvas? {
        if let c = canvas, c.size == size { return c }
        // half floats: the fade's long dim tails band in 8 bits
        func texture(_ format: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: Int(size.width), height: Int(size.height), mipmapped: false
            )
            d.usage = [.renderTarget, .shaderRead, .shaderWrite]
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        guard let a = texture(.rgba16Float), let b = texture(.rgba16Float),
              let cc = texture(.r16Float), let d = texture(.r16Float) else { return nil }
        canvas = Canvas(size: size, light: a, soft: b, chroma: cc, softChroma: d)
        return canvas
    }

    private func output(_ size: CGSize) -> CVPixelBuffer? {
        if pool?.size != size {
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_64RGBALE,
                kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ] as CFDictionary, &p)
            guard let p else { return nil }
            pool = (size, p)
            recent = []
        }
        var buf: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!.pool, &buf)
        return buf
    }

    // Pictures are 8-bit video-range BT.709 4:2:0, as Twitch sends. A side's colour at each point
    // averages taps across the picture's band along that side, in linear light; the strip's
    // weighting and mixing run in Oklab (Björn Ottosson's matrices).
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Edge {
        float2 origin; float2 along; float2 normal;
        float length; float sigma; float4 tile; float depth; float reach; float2 canvas;
        float spread; float spreadSlope;
    };
    struct VOut { float4 pos [[position]]; float2 p; };
    vertex VOut side(uint vid [[vertex_id]], constant Edge& e [[buffer(0)]]) {
        float t = (vid & 1) ? e.length + e.reach : -e.reach;
        float d = (vid >> 1) ? e.reach : 0;
        float2 p = e.origin + e.along * t + e.normal * d;
        VOut o;
        o.pos = float4(p / e.canvas * 2 - 1, 0, 1);
        o.p = p;
        return o;
    }
    static float3 toLinear(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    static float3 toSRGB(float3 c) { return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
    static float3 rgb(texture2d<float> y, texture2d<float> c, sampler s, float2 uv) {
        float Y = (y.sample(s, uv).r - 16.0 / 255) * (255.0 / 219);
        float2 C = (c.sample(s, uv).rg - 128.0 / 255) * (255.0 / 224);
        return float3(Y + 1.5748 * C.y, Y - 0.1873 * C.x - 0.4681 * C.y, Y + 1.8556 * C.x);
    }
    static float cubeRoot(float x) { return sign(x) * pow(abs(x), 1.0 / 3); }
    static float3 toOklab(float3 c) {
        float l = cubeRoot(0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b);
        float m = cubeRoot(0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b);
        float s = cubeRoot(0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b);
        return float3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
    }
    static float3 fromOklab(float3 c) {
        float l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z;
        float m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z;
        float s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z;
        l = l * l * l; m = m * m * m; s = s * s * s;
        return float3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                      -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
    }
    // the side's light at a strip point: its weight fades as a Gaussian in the distance out from
    // the side and past its ends, so corners take both sides; the colour is the picture's band
    // where the point's line meets the side
    struct Light { float4 lab [[color(0)]]; float chroma [[color(1)]]; };
    fragment Light light(VOut in [[stage_in]], texture2d<float> y [[texture(0)]],
                         texture2d<float> c [[texture(1)]], constant Edge& e [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 q = in.p - e.origin;
        float t = dot(q, e.along), d = max(dot(q, e.normal), 0.0);
        float past = max(max(-t, t - e.length), 0.0);
        float w = exp(-(d * d + past * past) / (2 * e.sigma * e.sigma));
        float2 tileSize = e.tile.zw - e.tile.xy;
        // the stretch of the side a point takes its colour from widens with its distance, as light
        // spreads: carried straight out, the side's detail streaked the strip
        float spread = e.spread + e.spreadSlope * d;
        float3 sum = 0;
        for (int i = 0; i < 4; i++) {
            for (int j = -3; j <= 3; j++) {
                float along = clamp(t + j / 3.0 * spread, 0.0, e.length);
                float2 pt = e.origin + e.along * along - e.normal * ((i + 0.5) / 4 * e.depth);
                float2 uv = float2((pt.x - e.tile.x) / tileSize.x, 1 - (pt.y - e.tile.y) / tileSize.y);
                sum += toLinear(saturate(rgb(y, c, s, uv)));
            }
        }
        float3 lab = toOklab(sum / 28);
        return { float4(lab * w, w), length(lab.yz) * w };
    }
    vertex VOut full(uint vid [[vertex_id]]) {
        float2 c = float2(vid & 1, vid >> 1);
        VOut o;
        o.pos = float4(c * 2 - 1, 0, 1);
        o.p = float2(c.x, 1 - c.y);
        return o;
    }
    // weighted Oklab in, premultiplied sRGB out: the weights' sum is the light's strength, and
    // the colour is the weighted mean, so the nearest side leads. The mean's hue is kept and its
    // chroma set back to the sides' mean chroma, which a plain mean loses between distant hues
    // look: strength, chroma, dither
    fragment float4 compose(VOut in [[stage_in]], texture2d<float> soft [[texture(0)]],
                            texture2d<float> chroma [[texture(1)]], constant float4& look [[buffer(0)]]) {
        constexpr sampler s(filter::linear);
        float4 v = soft.sample(s, in.p);
        if (v.a <= 1e-4) return 0;
        float3 lab = v.rgb / v.a;
        float hue = length(lab.yz), want = chroma.sample(s, in.p).r / v.a;
        if (hue > 1e-4) lab.yz *= look.y * want / hue;
        float3 colour = toSRGB(saturate(fromOklab(lab)));
        float a = look.x * min(v.a, 1.0);
        // interleaved gradient noise, in 8-bit steps: it breaks up the steps a display shows in a
        // slow, dim gradient
        float n = fract(52.9829189 * fract(dot(in.pos.xy, float2(0.06711056, 0.00583715)))) - 0.5;
        return float4(saturate(colour * a + n * look.z / 255), a);
    }
    """
}
