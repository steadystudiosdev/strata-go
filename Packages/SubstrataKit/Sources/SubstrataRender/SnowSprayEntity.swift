import Foundation
import RealityKit
import simd
import SubstrataWorld

/// Draws `SnowSpray` for the snowboard we ride: soft camera-facing flakes in one mesh, written
/// each frame, with the fading blobs and octagons of the falling snow (`PrecipitationRenderer`).
/// Switched off while nothing is in the air.
@MainActor
public final class SnowSprayEntity {
    public let entity = Entity()
    public private(set) var spray = SnowSpray()
    private let mesh: LowLevelMesh
    /// Flakes the mesh draws now, in steps of `block`: the spare ones have no size.
    private var drawn = 0
    private static let block = 100
    private var onSnow: Bool?

    /// How opaque a fresh flake is.
    static let opacity: Float = 0.85

    public init() throws {
        let most = SnowSpray.most
        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexAttributes = [
            LowLevelMesh.Attribute(semantic: .position, format: .float3, offset: 0),
            LowLevelMesh.Attribute(semantic: .uv0, format: .float2, offset: 12),
        ]
        descriptor.vertexLayouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: PrecipitationRenderer.stride)]
        descriptor.vertexCapacity = most * PrecipitationRenderer.verticesPerFlake
        descriptor.indexCapacity = most * PrecipitationRenderer.indicesPerFlake
        descriptor.indexType = .uint32
        mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableIndices { raw in
            let indices = raw.bindMemory(to: UInt32.self)
            for i in 0 ..< most {
                let v = UInt32(i * PrecipitationRenderer.verticesPerFlake)
                let k = i * PrecipitationRenderer.indicesPerFlake
                for t in 0 ..< 6 {
                    indices[k + t * 3] = v
                    indices[k + t * 3 + 1] = v + UInt32(t + 1)
                    indices[k + t * 3 + 2] = v + UInt32(t + 2)
                }
            }
        }
        entity.name = "snow spray"
        entity.components.set(ModelComponent(mesh: try MeshResource(from: mesh), materials: [try Self.material(onSnow: true)]))
        onSnow = true
        entity.isEnabled = false
    }

    /// Moves the flakes on by `delta` seconds and adds what `board` throws up, with the scene's
    /// origin at `origin`. `right` and `up` are the camera's, in the scene.
    public func update(_ delta: Double, board: SnowboardMotion, onSnow: Bool, origin: SIMD3<Double>, right: SIMD3<Float>, up: SIMD3<Float>) {
        if onSnow != self.onSnow, let material = try? Self.material(onSnow: onSnow) {
            self.onSnow = onSnow
            entity.components[ModelComponent.self]?.materials = [material]
        }
        spray.step(Float(delta), sprays: board.spray(onSnow: onSnow), origin: origin)
        entity.isEnabled = !spray.flakes.isEmpty
        guard entity.isEnabled else { return }
        let middle = SIMD3<Float>(SceneSpace.toScene(board.position - origin))
        entity.position = middle
        let blocks = (spray.flakes.count + Self.block - 1) / Self.block
        let count = min(blocks * Self.block, SnowSpray.most)
        if count != drawn {
            drawn = count
            // Wide enough for flakes left behind at speed.
            let reach = SIMD3<Float>(repeating: 40)
            mesh.parts.replaceAll([LowLevelMesh.Part(indexOffset: 0, indexCount: count * PrecipitationRenderer.indicesPerFlake,
                                                     topology: .triangle, materialIndex: 0, bounds: BoundingBox(min: -reach, max: reach))])
        }
        let flakes = spray.flakes
        let octagon = PrecipitationRenderer.octagon
        let levels = Float(PrecipitationRenderer.fadeLevels)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let out = raw.bindMemory(to: Float.self)
            for i in 0 ..< count {
                let flake = i < flakes.count ? flakes[i] : nil
                let p = flake.map { SceneSpace.toScene($0.position) - middle } ?? .zero
                let age = flake?.age ?? 1
                let r = flake == nil ? 0 : SnowSpray.startRadius + (SnowSpray.endRadius - SnowSpray.startRadius) * age
                let level = min(max((age * (levels - 1)).rounded(), 0), levels - 1)
                let a = right * r, b = up * r
                var k = i * PrecipitationRenderer.verticesPerFlake * 5
                for o in octagon {
                    let c = p + a * o.x + b * o.y
                    out[k] = c.x; out[k + 1] = c.y; out[k + 2] = c.z
                    out[k + 3] = (level + 0.5 + 0.5 * o.x) / levels
                    out[k + 4] = 0.5 - 0.5 * o.y
                    k += 5
                }
            }
        }
    }

    /// Snow as white as the snow on the ground, or upstream's light dirt where there is none.
    private static func material(onSnow: Bool) throws -> UnlitMaterial {
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: RealityMesh.color(onSnow ? SnowCover.colour : SIMD3(0.81, 0.76, 0.69)))
        m.blending = .transparent(opacity: .init(scale: opacity, texture: .init(try PrecipitationRenderer.fadeTexture())))
        m.faceCulling = .none
        return m
    }
}
