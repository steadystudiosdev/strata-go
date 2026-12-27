import CoreGraphics
import Foundation
import RealityKit
import simd
import SubstrataProtocol

/// Draws a world's rain or snow (`PrecipitationField`) as camera-facing squares in one mesh,
/// rewritten each frame, with RealityKit's plain unlit material. Upstream draws each particle
/// as a soft round blob, `(1 - r²)²` from its centre, and fades it between its start and end
/// opacity over its life. An unlit material has one opacity for the whole mesh, so the fade
/// is in the picture: a row of blobs, each fainter than the last, and each square shows the
/// one for its age.
///
/// Not drawn the upstream way, yet: the sun and sky's light on each particle (the colour is
/// the particle's own, unlit), a change of colour over its life (the start colour throughout),
/// and the image a world can give its particles (`ParticleParams.textureURL`).
@MainActor
public final class PrecipitationRenderer {
    public let entity = Entity()
    public let params: ParticleParams
    public private(set) var field: PrecipitationField
    /// Particles drawn, out of `field.count`.
    public private(set) var drawn = 0
    private let mesh: LowLevelMesh
    var lowLevelMeshForTesting: LowLevelMesh? { mesh }
    private let maxRadius: Float
    /// How many times the world's particle size each is drawn (`PrecipitationBudget.sizeScale`).
    public let sizeScale: Float
    /// Steps the particles and writes the mesh on the GPU (`PrecipitationGPU`). Without it
    /// (no Metal, or `useGPU: false`), the main thread does both with `field`, as at first.
    let gpu: PrecipitationGPU?
    /// Whether the GPU moves the particles on.
    public var onGPU: Bool { gpu != nil }

    /// Fade levels in the picture, from full opacity to none.
    nonisolated static let fadeLevels = 16
    nonisolated static let cellSize = 32
    nonisolated static let stride = 20 // float3 position, float2 uv

    /// Each flake is drawn as an octagon round its blob, not a square, and the blob is cut off
    /// where it is all but clear. Snow's cost on the phone is the blended pixels: a run with
    /// flakes half the world's size cost nothing, at 1.75 times it cost 1.5 to 4 fps. A
    /// square's corners are clear and the blob's outer rim is barely there, so this draws 60%
    /// of the pixels a square does with the flake looking the same.
    ///
    /// The blob's falloff reaches nothing at `edge` (in blob radii) instead of 1.
    nonisolated static let edge: Float = 0.85
    /// The octagon's corners, in blob radii: its sides touch the circle of radius `edge`.
    nonisolated static let octagon: [SIMD2<Float>] = (0..<8).map { j in
        let angle = (Float(j) + 0.5) * .pi / 4
        return SIMD2(cos(angle), sin(angle)) * (edge / cos(.pi / 8))
    }
    nonisolated static let verticesPerFlake = 8
    nonisolated static let indicesPerFlake = 18 // a fan of six triangles

    public init(params: ParticleParams, centre: SIMD3<Float>, sizeScale: Float = PrecipitationBudget.sizeScale,
                useGPU: Bool = true) throws {
        self.sizeScale = max(sizeScale, 0)
        self.params = params
        let plan = PrecipitationBudget.plan(params)
        field = PrecipitationField(motion: .init(params), count: plan.count, halfWidth: plan.halfWidth, centre: centre)
        maxRadius = max(params.startRadius, params.endRadius) * self.sizeScale
        let n = field.count
        gpu = useGPU ? try? PrecipitationGPU(field: field) : nil

        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexAttributes = [
            LowLevelMesh.Attribute(semantic: .position, format: .float3, offset: 0),
            LowLevelMesh.Attribute(semantic: .uv0, format: .float2, offset: 12),
        ]
        descriptor.vertexLayouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: Self.stride)]
        descriptor.vertexCapacity = max(n * Self.verticesPerFlake, Self.verticesPerFlake)
        descriptor.indexCapacity = max(n * Self.indicesPerFlake, Self.indicesPerFlake)
        descriptor.indexType = .uint32
        mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableIndices { raw in
            let indices = raw.bindMemory(to: UInt32.self)
            for i in 0..<n {
                let v = UInt32(i * Self.verticesPerFlake)
                let k = i * Self.indicesPerFlake
                for t in 0..<6 {
                    indices[k + t * 3] = v
                    indices[k + t * 3 + 1] = v + UInt32(t + 1)
                    indices[k + t * 3 + 2] = v + UInt32(t + 2)
                }
            }
        }
        drawn = n
        setPart(count: n)

        let resource = try MeshResource(from: mesh)
        entity.components.set(ModelComponent(mesh: resource, materials: [try Self.material(for: params)]))
        entity.name = "precipitation"
        entity.position = centre
    }

    /// Moves the particles on by `delta` seconds round the camera at `camera` (in the space of
    /// the entity's parent), turns them to face it, and draws `share` of them (the phone's
    /// warm-weather thinning, `PrecipitationBudget.warmShare`).
    public func update(_ delta: Float, camera: SIMD3<Float>, orientation: simd_quatf, share: Float = 1) {
        entity.position = camera
        let want = min(field.count, Int((Float(field.count) * min(max(share, 0), 1)).rounded()))
        if want != drawn {
            drawn = want
            setPart(count: want)
        }
        let right = orientation.act(SIMD3(1, 0, 0))
        let up = orientation.act(SIMD3(0, 1, 0))
        let startRadius = params.startRadius * sizeScale, endRadius = params.endRadius * sizeScale
        let (alphaStart, alphaEnd) = Self.relativeAlphas(params)
        if let gpu {
            let dt = PrecipitationField.clampedDelta(delta)
            let motion = field.motion
            gpu.step(mesh: mesh, uniforms: .init(
                centreDelta: SIMD4(camera, dt),
                velocitySpread: SIMD4(motion.velocity, motion.velocitySpread),
                acceleration: SIMD4(motion.acceleration, 0),
                lives: SIMD4(motion.minLife, motion.maxLife, field.halfWidth, exp(-motion.drag * dt)),
                rightStart: SIMD4(right, startRadius),
                upEnd: SIMD4(up, endRadius),
                fade: SIMD4(alphaStart, alphaEnd, Float(Self.fadeLevels), 0),
                count: UInt32(field.count)))
            return
        }
        field.step(delta, centre: camera)
        guard drawn > 0 else { return }
        let levels = Float(Self.fadeLevels)
        let lastLevel = Self.fadeLevels - 1
        let n = drawn
        let field = field
        let octagon = Self.octagon
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let out = raw.bindMemory(to: Float.self)
            field.positions.withUnsafeBufferPointer { pos in
                field.ages.withUnsafeBufferPointer { ages in
                    for i in 0..<n {
                        let age = ages[i]
                        let r = startRadius + (endRadius - startRadius) * age
                        let alpha = alphaStart + (alphaEnd - alphaStart) * age
                        let level = min(max(Int(((1 - alpha) * Float(lastLevel)).rounded()), 0), lastLevel)
                        let p = pos[i] - camera
                        let a = right * r, b = up * r
                        var k = i * 40
                        for o in octagon {
                            let c = p + a * o.x + b * o.y
                            out[k] = c.x; out[k + 1] = c.y; out[k + 2] = c.z
                            out[k + 3] = (Float(level) + 0.5 + 0.5 * o.x) / levels
                            out[k + 4] = 0.5 - 0.5 * o.y
                            k += 5
                        }
                    }
                }
            }
        }
    }

    private func setPart(count: Int) {
        let reach = field.halfWidth + maxRadius + 0.1
        let bounds = BoundingBox(min: SIMD3(repeating: -reach), max: SIMD3(repeating: reach))
        mesh.parts.replaceAll(count > 0
            ? [LowLevelMesh.Part(indexOffset: 0, indexCount: count * Self.indicesPerFlake, topology: .triangle, materialIndex: 0, bounds: bounds)]
            : [])
    }

    /// Start and end opacity as shares of the brighter one, which is the material's opacity.
    nonisolated static func relativeAlphas(_ p: ParticleParams) -> (Float, Float) {
        let top = max(p.startAlpha, p.endAlpha)
        guard top > 0 else { return (1, 1) } // Emission only: drawn at full strength.
        return (p.startAlpha / top, p.endAlpha / top)
    }

    static func material(for p: ParticleParams) throws -> UnlitMaterial {
        let top = max(p.startAlpha, p.endAlpha)
        // Particles with no opacity only glow (sparks); show them in their glow's colour.
        let colour = top > 0 ? p.startAlbedo : p.startEmissionColour
        // Without tone mapping, so white snow draws white, as the sky dome does.
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: RealityMesh.color(colour))
        m.blending = .transparent(opacity: .init(scale: top > 0 ? top : 1, texture: .init(try fadeTexture())))
        m.faceCulling = .none
        return m
    }

    private static var cachedFadeTexture: TextureResource?

    /// The row of fading blobs, with the opacity in every channel, not premultiplied.
    ///
    /// RealityKit takes an opacity picture's red channel. Given premultiplied pixels (the
    /// first version), it divided the colour by the alpha on loading, so red came out 1
    /// wherever a blob had any opacity at all: on the phone every flake drew as a solid
    /// white disc with a hard edge, and none of them faded.
    static func fadeTexture() throws -> TextureResource {
        if let cachedFadeTexture { return cachedFadeTexture }
        let pixels = fadePixels()
        let width = cellSize * fadeLevels, height = cellSize
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw PrecipitationError.notAnImage }
        let texture = try TextureResource.generate(from: image, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll))
        cachedFadeTexture = texture
        return texture
    }

    /// RGBA bytes of the fade picture: `fadeLevels` cells side by side, cell `i` at opacity
    /// `1 - i / (fadeLevels - 1)`, each a blob of upstream's `(1 - r²)²` falloff, lowered
    /// slightly so that it reaches nothing at `edge`, where the octagon cuts it off.
    nonisolated static func fadePixels() -> [UInt8] {
        let width = cellSize * fadeLevels, height = cellSize
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for level in 0..<fadeLevels {
            let opacity = 1 - Float(level) / Float(fadeLevels - 1)
            for y in 0..<cellSize {
                for x in 0..<cellSize {
                    let cx = (Float(x) + 0.5) / Float(cellSize) * 2 - 1
                    let cy = (Float(y) + 0.5) / Float(cellSize) * 2 - 1
                    let falloff = max(0, 1 - (cx * cx + cy * cy))
                    let cut = (1 - edge * edge) * (1 - edge * edge)
                    let shape = max(0, (falloff * falloff - cut) / (1 - cut))
                    let value = UInt8((shape * opacity * 255).rounded())
                    let i = (y * width + level * cellSize + x) * 4
                    pixels[i] = value; pixels[i + 1] = value; pixels[i + 2] = value; pixels[i + 3] = value
                }
            }
        }
        return pixels
    }

    enum PrecipitationError: Error { case notAnImage }
}
