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
        /// The active picture inside any bars, in texture coordinates (GlowProbe): its edge is the
        /// edge the glow starts from.
        public let active: CGRect
        /// With bars cropped, the slot the picture sits in, on the canvas, and its sides that face
        /// a strip (GlowGeometry.emitters): past its other sides the light stops.
        public let slot: (rect: CGRect, sides: Set<GlowGeometry.Side>)?

        public init(frame: CVPixelBuffer, wash: CGRect, spill: CGRect, tile: CGRect, sides: Set<GlowGeometry.Side>,
                    active: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                    slot: (rect: CGRect, sides: Set<GlowGeometry.Side>)? = nil) {
            self.frame = frame
            self.wash = wash
            self.spill = spill
            self.tile = tile
            self.sides = sides
            self.active = active
            self.slot = slot
        }
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let picture: MTLRenderPipelineState
    private let compose: MTLRenderPipelineState
    private let composeOwn: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let washBlur: MPSImageGaussianBlur
    private let spillBlur: MPSImageGaussianBlur
    private let washSigma: Float
    private let spillSigma: Float
    private var canvases: Canvases?
    // one set for each cropped tile's own light
    private var ownSets: [Canvases] = []
    /// The most cropped tiles whose bars show their own light.
    public static let maxOwn = 4
    private var pool: (size: CGSize, pool: CVPixelBufferPool)?
    // CA may still show the previous surfaces; holding them stops the pool handing them out again
    private var recent: [CVPixelBuffer] = []
    private var busy = false

    private struct Canvases {
        let size: CGSize
        let wash, spill, washOut, spillOut: MTLTexture
        // each picture's weighted chroma, for the perceptual mix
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
        guard let cache = c, let picture = pipe("placed", "picture", [.rgba16Float, .r16Float], adding: true),
              let compose = pipe("full", "compose", [.bgra8Unorm]),
              let composeOwn = pipe("full", "composeOwn", [.bgra8Unorm]) else { return nil }
        self.device = device
        self.queue = queue
        self.picture = picture
        self.compose = compose
        self.composeOwn = composeOwn
        self.cache = cache
        washBlur = MPSImageGaussianBlur(device: device, sigma: washSigma)
        spillBlur = MPSImageGaussianBlur(device: device, sigma: spillSigma)
        self.washSigma = washSigma
        self.spillSigma = spillSigma
    }

    /// Renders `items` onto a canvas of `size` pixels and hands the result to `done` on the main
    /// queue. Skips the frame while the previous one is still on the GPU.
    ///
    /// `own` lists cropped tiles, by index into `items`, with their slot and picture on the canvas:
    /// in the bars between them the glow keeps the wall's lightness but takes the colour of that
    /// tile's light alone, the wall's light less its neighbours', so no neighbour's hue shows there.
    public func render(_ items: [Item], size: CGSize, own: [(item: Int, slot: CGRect, picture: CGRect)] = [],
                       done: @escaping (IOSurface) -> Void) {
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
        guard glow(cmd, planes, c, size) else { return }
        // each cropped tile's own share of that light, drawn and blurred the same way: the passes
        // are linear, so the wall's canvas is the sum of the tiles' and its bars can show their
        // tile's alone
        let own = own.filter { o in planes.contains { $0.2.frame === items[o.item].frame } }.prefix(Self.maxOwn)
        let mine = ownCanvases(size, count: own.count)
        for (k, o) in own.enumerated() {
            guard let one = planes.first(where: { $0.2.frame === items[o.item].frame }),
                  glow(cmd, [one], mine[k], size) else { return }
        }
        guard let outTex = plane(out, 0, .bgra8Unorm) else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = outTex
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        if own.isEmpty {
            enc.setRenderPipelineState(compose)
            enc.setFragmentTexture(c.washOut, index: 0)
            enc.setFragmentTexture(c.spillOut, index: 1)
            enc.setFragmentTexture(c.washChromaOut, index: 2)
            enc.setFragmentTexture(c.spillChromaOut, index: 3)
        } else {
            enc.setRenderPipelineState(composeOwn)
            let sets = [c] + mine.prefix(own.count)
            for k in 0...Self.maxOwn {
                let set = sets[min(k, sets.count - 1)]
                enc.setFragmentTexture(set.washOut, index: k)
                enc.setFragmentTexture(set.spillOut, index: 5 + k)
                enc.setFragmentTexture(set.washChromaOut, index: 10 + k)
                enc.setFragmentTexture(set.spillChromaOut, index: 15 + k)
            }
            var u = OwnBars(slots: (.zero, .zero, .zero, .zero), pictures: (.zero, .zero, .zero, .zero),
                            opts: SIMD4(Float(own.count), 0, Float(size.width), Float(size.height)))
            func v(_ r: CGRect) -> SIMD4<Float> { SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY)) }
            withUnsafeMutableBytes(of: &u.slots) { raw in
                for (k, o) in own.enumerated() { raw.bindMemory(to: SIMD4<Float>.self)[k] = v(o.slot) }
            }
            withUnsafeMutableBytes(of: &u.pictures) { raw in
                for (k, o) in own.enumerated() { raw.bindMemory(to: SIMD4<Float>.self)[k] = v(o.picture) }
            }
            enc.setFragmentBytes(&u, length: MemoryLayout<OwnBars>.stride, index: 0)
        }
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

    /// The blurred wash for `items` alone, as RGBA floats in rows from the canvas's bottom: tests
    /// check that the wall's is the sum of its tiles'.
    func blurredWash(_ items: [Item], size: CGSize) async -> [Float] {
        guard let c = makeCanvases(size), let cmd = queue.makeCommandBuffer() else { return [] }
        var held: [CVMetalTexture] = []
        func plane(_ buf: CVPixelBuffer, _ i: Int, _ format: MTLPixelFormat) -> MTLTexture? {
            var t: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buf, nil, format,
                                                      CVPixelBufferGetWidthOfPlane(buf, i), CVPixelBufferGetHeightOfPlane(buf, i), i, &t)
            guard let t else { return nil }
            held.append(t)
            return CVMetalTextureGetTexture(t)
        }
        let planes = items.compactMap { item -> (MTLTexture, MTLTexture, Item)? in
            guard let y = plane(item.frame, 0, .r8Unorm), let cbcr = plane(item.frame, 1, .rg8Unorm) else { return nil }
            return (y, cbcr, item)
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.width), height: Int(size.height), mipmapped: false)
        d.storageMode = .shared
        guard glow(cmd, planes, c, size), let copy = device.makeTexture(descriptor: d), let blit = cmd.makeBlitCommandEncoder() else { return [] }
        blit.copy(from: c.washOut, to: copy)
        blit.endEncoding()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            cmd.addCompletedHandler { _ in done.resume() }
            cmd.commit()
        }
        _ = held
        var half = [Float16](repeating: 0, count: Int(size.width) * Int(size.height) * 4)
        half.withUnsafeMutableBytes { raw in
            copy.getBytes(raw.baseAddress!, bytesPerRow: Int(size.width) * 8,
                          from: MTLRegionMake2D(0, 0, Int(size.width), Int(size.height)), mipmapLevel: 0)
        }
        return half.map { Float($0) }
    }

    /// Draws the pictures onto a set's wash and spill canvases and blurs them into its outputs.
    private func glow(_ cmd: MTLCommandBuffer, _ planes: [(MTLTexture, MTLTexture, Item)], _ c: Canvases, _ size: CGSize) -> Bool {
        for (target, chroma, rect, sigma) in [(c.wash, c.washChroma, \Item.wash, washSigma),
                                             (c.spill, c.spillChroma, \Item.spill, spillSigma)] {
            let pass = MTLRenderPassDescriptor()
            for (i, t) in [target, chroma].enumerated() {
                pass.colorAttachments[i].texture = t
                pass.colorAttachments[i].loadAction = .clear
                pass.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                pass.colorAttachments[i].storeAction = .store
            }
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return false }
            enc.setRenderPipelineState(picture)
            for (y, cbcr, item) in planes {
                let r = item[keyPath: rect], t = item.tile
                func emits(_ side: GlowGeometry.Side) -> Float { item.sides.contains(side) ? 1 : 0 }
                let a = item.active
                let slot = item.slot?.rect ?? t
                func slotEmits(_ side: GlowGeometry.Side) -> Float { item.slot.map { $0.sides.contains(side) ? 1 : 0 } ?? 1 }
                var q = Quad(
                    box: SIMD4(Float(r.minX), Float(r.minY), Float(r.maxX), Float(r.maxY)),
                    tile: SIMD4(Float(t.minX), Float(t.minY), Float(t.maxX), Float(t.maxY)),
                    // a y-up canvas puts the view's top side at the tile's maxY
                    emit: SIMD4(emits(.top), emits(.bottom), emits(.left), emits(.right)),
                    // the falloff and the feather past an unlit side follow the canvas's blur
                    opts: SIMD4(sigma, sigma, Float(size.width), Float(size.height)),
                    active: SIMD4(Float(a.minX), Float(a.minY), Float(a.maxX), Float(a.maxY)),
                    slot: SIMD4(Float(slot.minX), Float(slot.minY), Float(slot.maxX), Float(slot.maxY)),
                    slotEmit: SIMD4(slotEmits(.top), slotEmits(.bottom), slotEmits(.left), slotEmits(.right)),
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
        return true
    }

    private func ownCanvases(_ size: CGSize, count: Int) -> [Canvases] {
        if ownSets.first?.size != size { ownSets = [] }
        while ownSets.count < count, let c = makeCanvases(size) { ownSets.append(c) }
        return ownSets
    }

    private func canvases(_ size: CGSize) -> Canvases? {
        if let c = canvases, c.size == size { return c }
        canvases = makeCanvases(size)
        return canvases
    }

    private func makeCanvases(_ size: CGSize) -> Canvases? {
        // half floats: the blur's long dim tails band in 8 bits
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(size.width), height: Int(size.height), mipmapped: false
        )
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        let one = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: Int(size.width), height: Int(size.height), mipmapped: false
        )
        one.usage = d.usage
        one.storageMode = .private
        guard let a = device.makeTexture(descriptor: d), let b = device.makeTexture(descriptor: d),
              let e = device.makeTexture(descriptor: d), let f = device.makeTexture(descriptor: d),
              let g = device.makeTexture(descriptor: one), let h = device.makeTexture(descriptor: one),
              let i = device.makeTexture(descriptor: one), let j = device.makeTexture(descriptor: one) else { return nil }
        return Canvases(size: size, wash: a, spill: b, washOut: e, spillOut: f,
                        washChroma: g, spillChroma: h, washChromaOut: i, spillChromaOut: j)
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

    /// The cropped tiles' slots and pictures on the canvas, y up, and their count and the canvas
    /// size.
    private struct OwnBars {
        var slots: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var pictures: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
        var opts: SIMD4<Float>
    }

    /// One picture on a canvas, in canvas pixels, y up. opts: falloff sigma, feather past an
    /// unlit side, canvas width and height. active: the part of the picture drawn, in texture
    /// coordinates. slot, slotEmit: the slot the picture sits in and its sides that face a strip.
    private struct Quad {
        var box: SIMD4<Float>
        var tile: SIMD4<Float>
        var emit: SIMD4<Float>
        var opts: SIMD4<Float>
        var active: SIMD4<Float>
        var slot: SIMD4<Float>
        var slotEmit: SIMD4<Float>
        var step: SIMD2<Float>
    }

    // Pictures are 8-bit video-range BT.709 4:2:0, as Twitch sends. Each canvas pixel averages a
    // 4x4 grid of bilinear taps across its footprint. Averaging and blurring run in linear light,
    // as Core Image's do.
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Quad { float4 box; float4 tile; float4 emit; float4 opts; float4 active; float4 slot; float4 slotEmit; float2 step; };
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
    struct Picture { float4 colour [[color(0)]]; float chroma [[color(1)]]; };
    // a picture's weight fades as a Gaussian in the distance from the tile, and out past each side
    // that faces no strip, over the canvas's blur sigma, so the blur leaves no hard line. The fade
    // covers only the side's own span, where a neighbour or the view's edge lies: beside the
    // column, the strip past a tile's corner stays lit, so neighbours' glows overlap there
    static float occlude(float w, float2 p, float4 r, float4 emit, float f) {
        // how far inside the rect's horizontal and vertical spans a point is, 0 to 1 over f
        float inX = smoothstep(r.x - f, r.x, p.x) * (1 - smoothstep(r.z, r.z + f, p.x));
        float inY = smoothstep(r.y - f, r.y, p.y) * (1 - smoothstep(r.w, r.w + f, p.y));
        if (emit.x < 0.5) w *= 1 - smoothstep(0.0, f, p.y - r.w) * inX;
        if (emit.y < 0.5) w *= 1 - smoothstep(0.0, f, r.y - p.y) * inX;
        if (emit.z < 0.5) w *= 1 - smoothstep(0.0, f, r.x - p.x) * inY;
        if (emit.w < 0.5) w *= 1 - smoothstep(0.0, f, p.x - r.z) * inY;
        return w;
    }
    // with bars cropped, the slot's sides that face no strip stop the light the same way, so a
    // picture lights its own bars but not a neighbour's slot
    fragment Picture picture(VOut in [[stage_in]], texture2d<float> y [[texture(0)]],
                             texture2d<float> c [[texture(1)]], constant Quad& q [[buffer(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 p = in.p;
        float2 out = max(max(q.tile.xy - p, p - q.tile.zw), 0.0);
        float w = exp(-dot(out, out) / (2 * q.opts.x * q.opts.x));
        w = occlude(w, p, q.tile, q.emit, q.opts.y);
        w = occlude(w, p, q.slot, q.slotEmit, q.opts.y);
        float2 uv = mix(q.active.xy, q.active.zw, in.uv);
        float3 sum = 0;
        for (int i = 0; i < 4; i++)
            for (int j = 0; j < 4; j++)
                sum += toLinear(saturate(rgb(y, c, s, uv + (float2(i, j) - 1.5) * q.step)));
        float3 lab = toOklab(sum / 16);
        return { float4(lab * w, w), length(lab.yz) * w };
    }
    vertex VOut full(uint vid [[vertex_id]]) {
        float2 c = float2(vid & 1, vid >> 1);
        VOut o;
        o.pos = float4(c * 2 - 1, 0, 1);
        o.uv = float2(c.x, 1 - c.y);
        o.p = 0;
        return o;
    }
    // summed weighted Oklab pictures in, premultiplied sRGB out: alpha sums the weights, so
    // rgb / a is the weighted mean, and coverage tops out at one where they overlap. The mean's
    // chroma goes back toward the pictures' mean chroma as far as their hues agree: similar hues
    // keep their vividness, while near-opposite ones, whose mean hue is unstable, settle to a
    // soft neutral instead of a vivid, unrelated hue
    static float4 encode(float4 p, float chroma) {
        if (p.a <= 0) return 0;
        float a = min(p.a, 1.0);
        float3 lab = p.rgb / p.a;
        float hue = length(lab.yz), mean = chroma / p.a;
        float agree = mean > 1e-4 ? saturate(hue / mean) : 1;
        float want = mix(hue, mean, agree * agree);
        if (hue > 1e-4) lab.yz *= want / hue;
        return float4(toSRGB(saturate(fromOklab(lab))) * a, a);
    }
    fragment float4 compose(VOut in [[stage_in]], texture2d<float> wash [[texture(0)]],
                            texture2d<float> spill [[texture(1)]], texture2d<float> washChroma [[texture(2)]],
                            texture2d<float> spillChroma [[texture(3)]]) {
        constexpr sampler s(filter::linear);
        float4 w = encode(wash.sample(s, in.uv), washChroma.sample(s, in.uv).r) * 0.32;
        float4 p = encode(spill.sample(s, in.uv), spillChroma.sample(s, in.uv).r) * 0.64;
        return p + w * (1 - p.a);
    }
    // the wall's glow; in a cropped tile's bars, between its slot and its picture, its lightness
    // with the colour of that tile's own light, so no neighbour's hue shows there. Where the
    // tile's own light is too faint to have a colour, the wall's stays. opts: count, -, canvas
    // width and height
    struct OwnBars { float4 slots[4]; float4 pictures[4]; float4 opts; };
    fragment float4 composeOwn(VOut in [[stage_in]], array<texture2d<float>, 5> wash [[texture(0)]],
                               array<texture2d<float>, 5> spill [[texture(5)]], array<texture2d<float>, 5> washChroma [[texture(10)]],
                               array<texture2d<float>, 5> spillChroma [[texture(15)]], constant OwnBars& o [[buffer(0)]]) {
        constexpr sampler s(filter::linear);
        float2 p = float2(in.uv.x, 1 - in.uv.y) * o.opts.zw;
        int k = 0;
        for (int i = 0; i < int(o.opts.x); i++) {
            float4 slot = o.slots[i], picture = o.pictures[i];
            bool inSlot = all(p >= slot.xy) && all(p <= slot.zw);
            bool inPicture = all(p > picture.xy) && all(p < picture.zw);
            if (inSlot && !inPicture) { k = i + 1; break; }
        }
        float4 w = encode(wash[0].sample(s, in.uv), washChroma[0].sample(s, in.uv).r) * 0.32;
        float4 q = encode(spill[0].sample(s, in.uv), spillChroma[0].sample(s, in.uv).r) * 0.64;
        float4 wall = q + w * (1 - q.a);
        if (k == 0 || wall.a <= 0) return wall;
        float4 ow = encode(wash[k].sample(s, in.uv), washChroma[k].sample(s, in.uv).r) * 0.32;
        float4 oq = encode(spill[k].sample(s, in.uv), spillChroma[k].sample(s, in.uv).r) * 0.64;
        float4 own = oq + ow * (1 - oq.a);
        float3 lab = toOklab(toLinear(wall.rgb / wall.a));
        float3 mine = own.a > 0 ? toOklab(toLinear(own.rgb / own.a)) : lab;
        lab.yz = mix(lab.yz, mine.yz, smoothstep(0.01, 0.05, own.a));
        return float4(toSRGB(saturate(fromOklab(lab))) * wall.a, wall.a);
    }
    """
}
