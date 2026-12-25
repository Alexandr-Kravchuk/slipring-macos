/// Draws the effect on the graphics card. The look is the original Slipring's.
import CoreVideo
import Metal
import MetalPerformanceShaders

private let shader = """
#include <metal_stdlib>
using namespace metal;

struct Look { float2 centre, pinch; float3 gain; /* blue, green, red */ float share, k; int kind, stage; };
constant float2 SIZE(1920, 1080);
constant float3 CORAL(1, .5, .55), WHITE(1, .98, .97);
constexpr sampler smooth(filter::linear, address::clamp_to_edge);

vertex float4 cover(uint i [[vertex_id]]) {
    return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
}

fragment float4 draw(float4 at [[position]], constant Look &look [[buffer(0)]],
                     texture2d<float> room [[texture(0)]], texture2d<float> live [[texture(1)]],
                     texture2d<float> person [[texture(2)]], texture2d<float> halo [[texture(3)]],
                     texture2d<float> bloom [[texture(4)]]) {
    float2 p = at.xy, uv = p / SIZE, centre = look.centre, from = uv;
    if (look.kind == 3) {                                              // shudder
        float e = exp(-look.k / 2.6) * cos(look.k * 1.5);
        from = (centre + (p - centre) * (1 + .011 * e) + float2(0, 3 * e)) / SIZE;
    }
    float3 empty = saturate(room.sample(smooth, from).rgb * look.gain.bgr), colour = empty;
    if (look.kind == 2) {                                              // fade
        colour = mix(live.sample(smooth, uv).rgb, empty, look.share);
    } else if (look.kind == 1 && look.stage == 0) {                    // body lights up
        float a = person.sample(smooth, uv).r, rim = max(halo.sample(smooth, uv).r - a, 0.);
        colour = mix(live.sample(smooth, uv).rgb, WHITE, a * .55) + rim * CORAL * 1.3;
    } else if (look.kind == 1 && look.stage == 3) {                    // glint
        float2 d = abs(p - centre);
        float star = exp(-d.x / 5 - d.y / 170) + exp(-d.y / 4 - d.x / 90) + exp(-dot(d, d) / 900);
        colour = empty + max(star - .004, 0.) * (WHITE * .8 + CORAL * .3);
    } else if (look.kind == 1) {                                       // white silhouette, then pinched
        float2 q = uv;
        if (look.stage == 2)
            q = float2(centre.x + (p.x - centre.x) / look.pinch.x, SIZE.y + (p.y - SIZE.y) / look.pinch.y) / SIZE;
        bool inside = all(q == saturate(q));
        float a = inside ? smoothstep(.1, .85, person.sample(smooth, q).r) : 0;
        float glow = inside ? bloom.sample(smooth, q).r : 0;
        colour = mix(empty, WHITE, a) + glow * CORAL * (look.stage == 1 ? .66 : .825);
    }
    return float4(saturate(colour), 1);
}
"""

/// Draws one output picture. Refuses live pixels for any shot that must not contain them.
protocol EffectDrawing: AnyObject {
    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture
}

/// An instance must only be used by one thread at a time.
final class Blink: EffectDrawing {
    /// Matches `Look` in the shader.
    private struct Look {
        var centre: SIMD2<Float>, pinch: SIMD2<Float>, gain: Gain
        var share: Float, k: Float, kind: Int32, stage: Int32
    }

    private static let pinch = SIMD2<Float>(0.34, 0.86)  // width and height of the pinched silhouette
    private static let middle = 0.42  // where the glint sits, from the top of the head to the bottom of the picture

    private let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState
    private let pool: PicturePool, cache: CVMetalTextureCache
    private let room: MTLTexture, person: MTLTexture, halo: MTLTexture, bloom: MTLTexture
    private let tight: MPSImageGaussianBlur, wide: MPSImageGaussianBlur
    private var shown: Photo?
    private var centre = SIMD2<Float>(Float(Full.width) / 2, Float(Full.height) * Float(Blink.middle))

    static var possible: Bool {
        MTLCreateSystemDefaultDevice().map(MPSSupportsMTLDevice) ?? false
    }

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), MPSSupportsMTLDevice(device), let queue = device.makeCommandQueue() else {
            throw SetupError("This Mac has no graphics card that Slipring can draw with.")
        }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: shader, options: nil)
        let plan = MTLRenderPipelineDescriptor()
        plan.vertexFunction = library.makeFunction(name: "cover")
        plan.fragmentFunction = library.makeFunction(name: "draw")
        plan.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: plan)
        pool = try PicturePool()
        var made: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &made)
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) -> MTLTexture? {
            let form = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            form.usage = [.shaderRead, .shaderWrite]
            return device.makeTexture(descriptor: form)
        }
        guard let made, let room = texture(.bgra8Unorm, Full.width, Full.height),
              let person = texture(.r8Unorm, Outline.width, Outline.height),
              let halo = texture(.r8Unorm, Outline.width, Outline.height),
              let bloom = texture(.r8Unorm, Outline.width, Outline.height)
        else { throw PictureError(description: "No graphics memory") }
        cache = made
        (self.room, self.person, self.halo, self.bloom) = (room, person, halo, bloom)
        tight = MPSImageGaussianBlur(device: device, sigma: 5.5)
        wide = MPSImageGaussianBlur(device: device, sigma: 14)
    }

    func render(_ shot: Shot, room: Room, live: Picture?, outline: Outline?) throws -> Picture {
        guard (live != nil) == shot.needsLive else {
            throw PictureError(description: "\(shot) \(shot.needsLive ? "needs" : "must not be given") a live picture")
        }
        if shot.kind == .live, let live { return live }
        guard let commands = queue.makeCommandBuffer() else { throw PictureError(description: "The graphics card is not answering") }
        if shown !== room.photo {
            room.photo.pixels.withUnsafeBytes {
                self.room.replace(region: MTLRegionMake2D(0, 0, Full.width, Full.height), mipmapLevel: 0,
                                  withBytes: $0.baseAddress!, bytesPerRow: Full.rowBytes)
            }
            shown = room.photo
        }
        if let outline { load(outline, commands) }

        let picture = try pool.next()
        let target = try texture(of: picture), camera = try live.map(texture(of:))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = CVMetalTextureGetTexture(target)
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw PictureError(description: "The graphics card is not answering")
        }
        let kind: Int32 = switch shot.kind {
        case .live, .room: 0
        case .blink: 1
        case .fade: 2
        case .shudder: 3
        }
        var look = Look(centre: centre, pinch: Self.pinch, gain: room.gain, share: Float(shot.step + 1) / Float(Shot.fadeSteps + 1),
                        k: Float(shot.step), kind: kind, stage: Int32(shot.step))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&look, length: MemoryLayout<Look>.stride, index: 0)
        let textures = [self.room, camera.flatMap(CVMetalTextureGetTexture) ?? self.room, person, halo, bloom]
        encoder.setFragmentTextures(textures, range: 0..<textures.count)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        return picture
    }

    private func texture(of picture: Picture) throws -> CVMetalTexture {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, picture, nil, .bgra8Unorm, Full.width, Full.height, 0, &made)
        guard let made else { throw PictureError(description: "The graphics card cannot use this picture") }
        return made
    }

    private func load(_ outline: Outline, _ commands: MTLCommandBuffer) {
        outline.values.withUnsafeBytes {
            person.replace(region: MTLRegionMake2D(0, 0, Outline.width, Outline.height), mipmapLevel: 0,
                           withBytes: $0.baseAddress!, bytesPerRow: Outline.width)
        }
        tight.encode(commandBuffer: commands, sourceTexture: person, destinationTexture: halo)
        wide.encode(commandBuffer: commands, sourceTexture: person, destinationTexture: bloom)

        guard let first = outline.values.firstIndex(where: { $0 > 127 }) else { return }
        let top = first / Outline.width, scale = Double(Full.width / Outline.width)
        var sum = 0, count = 0
        for y in 0..<Outline.height / 2 {  // the upper half: the head decides, not an arm
            for x in 0..<Outline.width where outline.values[y * Outline.width + x] > 127 {
                sum += x
                count += 1
            }
        }
        let x = count > 0 ? scale * (Double(sum) / Double(count) + 0.5) : Double(Full.width) / 2
        let y = scale * Double(top)
        centre = SIMD2(Float(x), Float(y + (Double(Full.height) - y) * Self.middle))
    }
}
