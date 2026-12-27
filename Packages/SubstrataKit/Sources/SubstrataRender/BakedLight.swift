import Foundation
import simd

/// Light worked out once per triangle and drawn with RealityKit's own unlit material, which
/// is the only material that stays cheap on a throttled phone (shader graph and custom
/// materials cost far more per pixel, whatever they work out).
///
/// The unlit material has one colour for a whole part, so each of an object's parts is as
/// bright as its triangles face the sun on average. The mesh is untouched and stays shared,
/// and nothing more is drawn, but a part's sunny and shaded sides look alike. (Cutting meshes
/// by light told sides apart but tripled what was drawn, and was slower than the lit
/// materials on device.)
///
/// Used while the phone is warm (`AdaptiveRenderScale`); `-SubstrataBakedLight YES` always.
public enum BakedLight {
    /// One part of a mesh: the material it draws, and its step of light.
    public struct Part: Sendable, Hashable {
        public var material: Int
        public var level: Int
    }

    /// Each of a mesh's parts with its shade.
    public struct Layout: Sendable, Equatable {
        public var parts: [Part]
        /// How many parts the mesh has.
        public var partsBefore: Int
        /// How many steps `Part.level` counts in.
        public var levels: Int
    }

    /// How many shades a part can have, the first being "turned away". Few, so parts share materials.
    public static let shades = 9

    /// What the light is multiplied by. At 1 an unlit surface comes out darker than the lit
    /// ground beside it; at 3 white surfaces were blown out on device.
    /// `-SubstrataBakedLightGain`.
    public static let gain: Float = {
        let d = UserDefaults.standard
        return d.object(forKey: "SubstrataBakedLightGain") == nil ? 1.8 : min(max(d.float(forKey: "SubstrataBakedLightGain"), 0), 1000)
    }()

    /// The step for a surface facing the sun by `facing` (the cosine, 0 to 1).
    public static func level(facing: Float, levels: Int) -> Int {
        guard facing > 0.02, levels > 1 else { return 0 }
        return min(levels - 1, max(1, Int((facing * Float(levels - 1)).rounded(.up))))
    }

    /// The facing a step stands for: the middle of its range.
    public static func facing(level: Int, levels: Int) -> Float {
        guard level > 0, levels > 1 else { return 0 }
        return (Float(level) - 0.5) / Float(levels - 1)
    }

    /// How much light comes from the sky whichever way a surface faces, and how much more a
    /// surface square on to the sun gets: as the far chunks' baked light (`ChunkMesh`).
    public static let sky: Float = 0.45
    public static let sun: Float = 0.75

    /// How bright a step is: the sky's share plus the sun's.
    public static func light(level: Int, levels: Int, sky: Float, sun: Float, gain: Float) -> Float {
        (sky + sun * facing(level: level, levels: levels)) * gain
    }

    /// One shade for each of `mesh`'s materials, with the mesh left as it is: how squarely the
    /// material's triangles face the sun on average, weighted by their size as placed, in
    /// `shades` steps. `towardsSun` is the way to the sun in the mesh's own coordinates (the
    /// object's rotation undone), and `scale` the object's scale, which tilts the normals of a
    /// stretched object.
    public static func shade(_ mesh: MeshData, towardsSun: SIMD3<Float>, scale: SIMD3<Float>, shades: Int = BakedLight.shades) -> Layout {
        let sunLength = simd_length(towardsSun)
        let sun = sunLength > 1e-6 ? towardsSun / sunLength : SIMD3<Float>(0, 0, 1)
        let inverseScale = SIMD3<Float>(1 / (abs(scale.x) < 1e-6 ? 1e-6 : scale.x),
                                        1 / (abs(scale.y) < 1e-6 ? 1e-6 : scale.y),
                                        1 / (abs(scale.z) < 1e-6 ? 1e-6 : scale.z))
        let materialCount = max(mesh.materialCount, 1)
        var facingSum = [Float](repeating: 0, count: materialCount)
        var areaSum = [Float](repeating: 0, count: materialCount)
        let hasNormals = mesh.normals.count == mesh.positions.count
        for part in mesh.parts {
            let material = min(max(part.materialIndex, 0), materialCount - 1)
            var i = part.indexStart
            let end = min(part.indexStart + part.indexCount, mesh.indices.count)
            while i + 2 < end {
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                i += 3
                let geometric = simd_cross(mesh.positions[b] - mesh.positions[a], mesh.positions[c] - mesh.positions[a])
                let area = simd_length(simd_cross((mesh.positions[b] - mesh.positions[a]) * scale, (mesh.positions[c] - mesh.positions[a]) * scale))
                guard area.isFinite, area > 0 else { continue }
                var normal = SIMD3<Float>.zero
                if hasNormals { normal = mesh.normals[a] + mesh.normals[b] + mesh.normals[c] }
                if simd_length_squared(normal) < 1e-12 { normal = geometric }
                normal *= inverseScale
                let length = simd_length(normal)
                let facing = length > 1e-20 ? simd_dot(normal / length, sun) : 0
                facingSum[material] += max(0, facing.isFinite ? facing : 0) * area
                areaSum[material] += area
            }
        }
        let parts = (0..<materialCount).map { m in
            Part(material: m, level: level(facing: areaSum[m] > 0 ? facingSum[m] / areaSum[m] : 0, levels: shades))
        }
        return Layout(parts: parts, partsBefore: mesh.parts.count, levels: shades)
    }
}
