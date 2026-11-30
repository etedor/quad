import CoreVideo
import Metal
import MetalPerformanceShaders

/// Draws the ambient glow on the GPU: each lit tile's frame into two small canvases, the wash and
/// the spills, blurs both, and composes them into an IOSurface that a plain layer shows. A tile
/// lights only past its sides that face a strip, so none of its light shows behind or through a
/// neighbour; its light fades with distance from it, so near a small tile its own glow outweighs a
/// large tile's far-reaching wash; and overlapping pictures mix in Oklab with their mean chroma
/// kept, so two vivid hues meet as a hue between them where a linear mean turns them pale.
///
/// Core Image filters on the player layers would look the same, but make the window server blur
/// full-size video every frame, at about twice the power of this canvas of a few thousand pixels.
public final class GlowRenderer {
    public struct Item {
        public let frame: CVPixelBuffer
        // where the picture lands on each canvas, in canvas pixels, y up
        public let wash: CGRect
        public let spill: CGRect
        /// The tile itself on the canvas, which the light fades with distance from.
        public let tile: CGRect
        /// The tile's sides that face a strip (GlowGeometry.edges); past the others it gives no light.
        public let sides: Set<GlowGeometry.Side>
        /// The active picture inside any bars, in texture coordinates (GlowProbe); used with
        /// `Options.activeArea`.
        public let active: CGRect
        /// The frame's mean Oklab lightness (GlowProbe); with `Options.brightColour`, the glow is
        /// no lighter than this or the picture's own edge.
        public let meanL: Float?

        public init(frame: CVPixelBuffer, wash: CGRect, spill: CGRect, tile: CGRect, sides: Set<GlowGeometry.Side>,
                    active: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), meanL: Float? = nil) {
            self.frame = frame
            self.wash = wash
            self.spill = spill
            self.tile = tile
            self.sides = sides
            self.active = active
            self.meanL = meanL
        }
    }

    /// Trial changes to the look, off by default.
    public struct Options: Equatable {
        /// Draws only the active picture, so bars inside the stream don't darken the glow's edge.
        public var activeArea = false
        /// Weights each pixel's colour by its lightness and chroma, so a dark edge takes its colour
        /// from the picture nearby; the glow's strength still follows the picture's coverage.
        public var brightColour = false
        /// Weights colour by chroma far more strongly, so grey and near-grey count for little
        /// and vivid pixels lead; where none are vivid, Bright Colour's weights take over.
        public var vividColour = false

        public init(activeArea: Bool = false, brightColour: Bool = false, vividColour: Bool = false) {
            self.activeArea = activeArea
            self.brightColour = brightColour
            self.vividColour = vividColour
        }
    }

    public var options = Options()

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let picture: MTLRenderPipelineState
    private let compose: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let washBlur: MPSImageGaussianBlur
    private let spillBlur: MPSImageGaussianBlur
    private let washSigma: Float
    private let spillSigma: Float
    private var canvases: Canvases?
    private var pool: (size: CGSize, pool: CVPixelBufferPool)?
    // CA may still show the previous surfaces; holding them stops the pool handing them out again
    private var recent: [CVPixelBuffer] = []
    private var busy = false

    private struct Canvases {
        let size: CGSize
        let wash, spill, washOut, spillOut: MTLTexture
        // each picture's weighted chroma, for the perceptual mix, and its colour weight
        let washChroma, spillChroma, washChromaOut, spillChromaOut: MTLTexture
    }

    /// Blur radii are Gaussian sigmas in canvas pixels.
    public init?(washSigma: Float, spillSigma: Float) {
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
        // pictures add up, so where two tiles' pictures overlap the glow takes the mean of both
        guard let cache = c, let picture = pipe("placed", "picture", [.rgba16Float, .rg16Float], adding: true),
              let compose = pipe("full", "compose", [.bgra8Unorm]) else { return nil }
        self.device = device
        self.queue = queue
        self.picture = picture
        self.compose = compose
        self.cache = cache
        washBlur = MPSImageGaussianBlur(device: device, sigma: washSigma)
        spillBlur = MPSImageGaussianBlur(device: device, sigma: spillSigma)
        self.washSigma = washSigma
        self.spillSigma = spillSigma
    }

    /// Renders `items` onto a canvas of `size` pixels and hands the result to `done` on the main
    /// queue. Skips the frame while the previous one is still on the GPU.
    public func render(_ items: [Item], size: CGSize, done: @escaping (IOSurface) -> Void) {
        guard !busy, size.width >= 1, size.height >= 1, let c = canvases(size), let out = output(size),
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
        let planes = items.compactMap { item -> (MTLTexture, MTLTexture, Item)? in
            guard CVPixelBufferGetPlaneCount(item.frame) == 2,
                  let y = plane(item.frame, 0, .r8Unorm), let cbcr = plane(item.frame, 1, .rg8Unorm) else { return nil }
            return (y, cbcr, item)
        }
        for (target, chroma, rect, sigma) in [(c.wash, c.washChroma, \Item.wash, washSigma),
                                             (c.spill, c.spillChroma, \Item.spill, spillSigma)] {
            let pass = MTLRenderPassDescriptor()
            for (i, t) in [target, chroma].enumerated() {
                pass.colorAttachments[i].texture = t
                pass.colorAttachments[i].loadAction = .clear
                pass.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pass.colorAttachments[i].storeAction = .store
            }
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            enc.setRenderPipelineState(picture)
            for (y, cbcr, item) in planes {
                let r = item[keyPath: rect], t = item.tile
                func emits(_ side: GlowGeometry.Side) -> Float { item.sides.contains(side) ? 1 : 0 }
                let a = options.activeArea ? item.active : CGRect(x: 0, y: 0, width: 1, height: 1)
                var q = Quad(
                    box: SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY)),
                    tile: SIMD4(Float(t.minX), Float(t.minY), Float(t.maxX), Float(t.maxY)),
                    // a y-up canvas puts the view's top side at the tile's maxY
                    emit: SIMD4(emits(.top), emits(.bottom), emits(.left), emits(.right)),
                    // the falloff and the feather past an unlit side follow the canvas's blur
                    opts: SIMD4(sigma, sigma, Float(size.width), Float(size.height)),
                    active: SIMD4(Float(a.minX), Float(a.minY), Float(a.maxX), Float(a.maxY)),
                    bright: SIMD4(options.brightColour ? 1 : 0, item.meanL ?? 1, options.vividColour ? 1 : 0, 0),
                    step: SIMD2(Float(a.width / (4 * max(r.width, 1))), Float(a.height / (4 * max(r.height, 1))))
                )
                enc.setVertexBytes(&q, length: MemoryLayout<Quad>.stride, index: 0)
                enc.setFragmentBytes(&q, length: MemoryLayout<Quad>.stride, index: 0)
                enc.setFragmentTexture(y, index: 0)
                enc.setFragmentTexture(cbcr, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            enc.endEncoding()
        }
        washBlur.encode(commandBuffer: cmd, sourceTexture: c.wash, destinationTexture: c.washOut)
        spillBlur.encode(commandBuffer: cmd, sourceTexture: c.spill, destinationTexture: c.spillOut)
        washBlur.encode(commandBuffer: cmd, sourceTexture: c.washChroma, destinationTexture: c.washChromaOut)
        spillBlur.encode(commandBuffer: cmd, sourceTexture: c.spillChroma, destinationTexture: c.spillChromaOut)
        guard let outTex = plane(out, 0, .bgra8Unorm) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = outTex
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(compose)
        enc.setFragmentTexture(c.washOut, index: 0)
        enc.setFragmentTexture(c.spillOut, index: 1)
        enc.setFragmentTexture(c.washChromaOut, index: 2)
        enc.setFragmentTexture(c.spillChromaOut, index: 3)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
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

    private func canvases(_ size: CGSize) -> Canvases? {
        if let c = canvases, c.size == size { return c }
        // half floats: the blur's long dim tails band in 8 bits
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(size.width), height: Int(size.height), mipmapped: false
        )
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        let one = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: Int(size.width), height: Int(size.height), mipmapped: false
        )
        one.usage = d.usage
        one.storageMode = .private
        guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d),
              let e = device.makeTexture(descriptor: d), let f = device.makeTexture(descriptor: d),
              let g = device.makeTexture(descriptor: one), let h = device.makeTexture(descriptor: one),
              let i = device.makeTexture(descriptor: one), let j = device.makeTexture(descriptor: one) else { return nil }
        canvases = Canvases(size: size, wash: a, spill: b, washOut: e, spillOut: f,
                            washChroma: g, spillChroma: h, washChromaOut: i, spillChromaOut: j)
        return canvases
    }

    private func output(_ size: CGSize) -> CVPixelBuffer? {
        if pool?.size != size {
            var p: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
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

    /// One picture on a canvas, in canvas pixels, y up. opts: falloff sigma, feather past an
    /// unlit side, canvas width and height. active: the picture's part to draw, in texture
    /// coordinates. bright: bright colour on, the frame's mean lightness, vivid colour on.
    private struct Quad {
        var box: SIMD4<Float>
        var tile: SIMD4<Float>
        var emit: SIMD4<Float>
        var opts: SIMD4<Float>
        var active: SIMD4<Float>
        var bright: SIMD4<Float>
        var step: SIMD2<Float>
    }

    // Pictures are 8-bit video-range BT.709 4:2:0, as Twitch sends. Each canvas pixel averages a
    // 4x4 grid of bilinear taps across its footprint. Averaging and blurring run in linear light,
    // as Core Image's do.
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 box; float4 tile; float4 emit; float4 opts; float4 active; float4 bright; float2 step; };
    struct VOut { float4 pos [[position]]; float2 uv; float2 p; };
    // "quad" is reserved in Metal
    vertex VOut placed(uint vid [[vertex_id]], constant Quad& q [[buffer(0)]]) {
        float2 c = float2(vid & 1, vid >> 1);
        float2 p = mix(q.box.xy, q.box.zw, c);
        VOut o;
        o.pos = float4(p / q.opts.zw * 2 - 1, 0, 1);
        o.uv = float2(c.x, 1 - c.y);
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
    // Oklab, Björn Ottosson's matrices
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
    // colour: Oklab times colour weight times coverage, and coverage. chroma: chroma times colour
    // weight times coverage, and colour weight times coverage. Without bright colour the colour
    // weight is one
    struct Picture { float4 colour [[color(0)]]; float2 chroma [[color(1)]]; };
    // a picture's weight fades as a Gaussian in the distance from the tile, and out past each side
    // that faces no strip, over the canvas's blur sigma, so the blur leaves no hard line. The fade
    // covers only the side's own span, where a neighbour or the view's edge lies: beside the
    // column, the strip past a tile's corner stays lit, so neighbours' glows overlap there
    fragment Picture picture(VOut in [[stage_in]], texture2d<float> y [[texture(0)]],
                             texture2d<float> c [[texture(1)]], constant Quad& q [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 p = in.p;
        float2 out = max(max(q.tile.xy - p, p - q.tile.zw), 0.0);
        float w = exp(-dot(out, out) / (2 * q.opts.x * q.opts.x));
        float f = q.opts.y;
        // how far inside the tile's horizontal and vertical spans a point is, 0 to 1 over f
        float inX = smoothstep(q.tile.x - f, q.tile.x, p.x) * (1 - smoothstep(q.tile.z, q.tile.z + f, p.x));
        float inY = smoothstep(q.tile.y - f, q.tile.y, p.y) * (1 - smoothstep(q.tile.w, q.tile.w + f, p.y));
        if (q.emit.x < 0.5) w *= 1 - smoothstep(0.0, f, p.y - q.tile.w) * inX;
        if (q.emit.y < 0.5) w *= 1 - smoothstep(0.0, f, q.tile.y - p.y) * inX;
        if (q.emit.z < 0.5) w *= 1 - smoothstep(0.0, f, q.tile.x - p.x) * inY;
        if (q.emit.w < 0.5) w *= 1 - smoothstep(0.0, f, p.x - q.tile.z) * inY;
        float2 uv = mix(q.active.xy, q.active.zw, in.uv);
        if (q.bright.x < 0.5 && q.bright.z < 0.5) {
            float3 sum = 0;
            for (int i = 0; i < 4; i++)
                for (int j = 0; j < 4; j++)
                    sum += toLinear(saturate(rgb(y, c, s, uv + (float2(i, j) - 1.5) * q.step)));
            float3 lab = toOklab(sum / 16);
            return { float4(lab * w, w), float2(length(lab.yz), 1) * w };
        }
        // each tap's say in the colour: dark taps almost none, vivid ones more. The weight travels
        // through the blur in its own channel, so the colour there is the weighted mean, pulled
        // from lit picture nearby, while coverage alone sets the glow's strength
        float3 lin = 0, labSum = 0;
        float chromaSum = 0, weight = 0;
        for (int i = 0; i < 4; i++)
            for (int j = 0; j < 4; j++) {
                float3 t = toLinear(saturate(rgb(y, c, s, uv + (float2(i, j) - 1.5) * q.step)));
                float3 lab = toOklab(t);
                float chroma = length(lab.yz);
                float lit = smoothstep(0.02, 0.15, lab.x);
                float k = 0.02 + lit * (1 + chroma);
                // vivid: grey barely counts; a twentieth of the bright weight keeps a band with
                // nothing vivid in it on its bright colour rather than noise
                if (q.bright.z > 0.5) {
                    float v = smoothstep(0.02, 0.12, chroma);
                    k = lit * v * v + 0.05 * k;
                }
                lin += t;
                labSum += lab * k;
                chromaSum += chroma * k;
                weight += k;
            }
        float3 lab = labSum / weight;
        float chroma = chromaSum / weight;
        // no lighter than the frame's mean or this part of it, so a dark scene stays dim, tinted
        float cap = max(toOklab(lin / 16).x, q.bright.y);
        if (lab.x > cap) {
            float r = cap / lab.x;
            lab *= r;
            chroma *= r;
        }
        float k = weight / 16;
        return { float4(lab * k * w, w), float2(chroma, 1) * k * w };
    }
    vertex VOut full(uint vid [[vertex_id]]) {
        float2 c = float2(vid & 1, vid >> 1);
        VOut o;
        o.pos = float4(c * 2 - 1, 0, 1);
        o.uv = float2(c.x, 1 - c.y);
        o.p = 0;
        return o;
    }
    // summed weighted Oklab pictures in, premultiplied sRGB out: alpha sums the coverage, which
    // tops out at one where pictures overlap, and the chroma texture's second channel sums the
    // colour weights, so rgb over it is the weighted mean. The mean's
    // chroma goes back toward the pictures' mean chroma as far as their hues agree: similar hues
    // keep their vividness, while near-opposite ones, whose mean hue is unstable, settle to a
    // soft neutral instead of a vivid, unrelated hue
    static float4 encode(float4 p, float2 chroma) {
        if (p.a <= 0 || chroma.y <= 0) return 0;
        float a = min(p.a, 1.0);
        float3 lab = p.rgb / chroma.y;
        float hue = length(lab.yz), mean = chroma.x / chroma.y;
        float agree = mean > 1e-4 ? saturate(hue / mean) : 1;
        float want = mix(hue, mean, agree * agree);
        if (hue > 1e-4) lab.yz *= want / hue;
        return float4(toSRGB(saturate(fromOklab(lab))) * a, a);
    }
    fragment float4 compose(VOut in [[stage_in]], texture2d<float> wash [[texture(0)]],
                            texture2d<float> spill [[texture(1)]], texture2d<float> washChroma [[texture(2)]],
                            texture2d<float> spillChroma [[texture(3)]]) {
        constexpr sampler s(filter::linear);
        float4 w = encode(wash.sample(s, in.uv), washChroma.sample(s, in.uv).rg) * 0.32;
        float4 p = encode(spill.sample(s, in.uv), spillChroma.sample(s, in.uv).rg) * 0.64;
        return p + w * (1 - p.a);
    }
    """
}
