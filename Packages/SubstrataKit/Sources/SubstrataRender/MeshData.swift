import simd
import SubstrataAssets

/// A triangle mesh ready to hand to the GPU: one vertex buffer of position, normal and
/// texture coordinates (and lightmap coordinates when the mesh has them), 32-bit indices, and a part per material. Coordinates are the mesh's own
/// (Substrata, Z up); `SceneSpace` places it.
public struct MeshData: Sendable, Equatable {
    public struct Part: Sendable, Equatable {
        public var indexStart: Int
        public var indexCount: Int
        public var materialIndex: Int
    }

    public var positions: [SIMD3<Float>] = []
    public var normals: [SIMD3<Float>] = []
    public var uvs: [SIMD2<Float>] = []
    /// Lightmap texture coordinates, for meshes that have them.
    public var lightmapUVs: [SIMD2<Float>]?
    /// Vertex colours as stored (sRGB, 0 to 1), for meshes that have them.
    public var colours: [SIMD3<Float>]?
    /// True when `colours` are plain numbers for a shader to use as they are (the ground's
    /// blend weights), not sRGB colours to make linear.
    public var coloursAreLinear = false
    public var indices: [UInt32] = []
    public var parts: [Part] = []
    public var boundsMin: SIMD3<Float> = .zero
    public var boundsMax: SIMD3<Float> = .zero

    public init() {}

    public var vertexCount: Int { positions.count }
    public var triangleCount: Int { indices.count / 3 }
    /// One more than the highest material index a part uses.
    public var materialCount: Int { (parts.map(\.materialIndex).max() ?? -1) + 1 }

    public enum BuildError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "mesh: \(why)"
            }
        }
    }

    /// From a decoded `.bmesh`. Meshes without normals get smooth ones, and meshes without
    /// texture coordinates get zeros.
    public init(_ mesh: BatchedMesh) throws {
        try mesh.validate()
        positions = mesh.positions()
        indices = mesh.indices()
        guard indices.count % 3 == 0 else { throw BuildError.invalid("index count is not a multiple of 3") }
        guard indices.allSatisfy({ Int($0) < positions.count }) else { throw BuildError.invalid("index out of range") }
        normals = mesh.normals() ?? Self.smoothNormals(positions: positions, indices: indices)
        uvs = mesh.uv0() ?? Array(repeating: .zero, count: positions.count)
        lightmapUVs = mesh.uv1()
        if let l = lightmapUVs, l.count != positions.count { lightmapUVs = nil }
        colours = mesh.colours()
        if let c = colours, c.count != positions.count { colours = nil }
        parts = mesh.batches.compactMap { b in
            guard b.numIndices > 0 else { return nil }
            return Part(indexStart: Int(b.indicesStart), indexCount: Int(b.numIndices), materialIndex: Int(b.materialIndex))
        }
        guard parts.allSatisfy({ $0.indexStart + $0.indexCount <= indices.count }) else {
            throw BuildError.invalid("batch out of range")
        }
        (indices, parts) = Self.onePartPerMaterial(indices: indices, parts: parts)
        (boundsMin, boundsMax) = Self.bounds(positions)
    }

    /// Regroups the indices so each material is one part. Each part is a draw call, and some
    /// uploads split their triangles into thousands of batches over a handful of materials:
    /// the "bad apple" chip layout near the McDonald's has 3,773 batches and 14 materials at
    /// level 1, and alone took the phone from 60 to 40 fps whenever it was in view. Triangles
    /// keep their order within a material.
    static func onePartPerMaterial(indices: [UInt32], parts: [Part]) -> ([UInt32], [Part]) {
        let materials = Set(parts.map(\.materialIndex))
        guard parts.count > materials.count else { return (indices, parts) }
        var merged: [UInt32] = []
        merged.reserveCapacity(parts.reduce(0) { $0 + $1.indexCount })
        var result: [Part] = []
        let byMaterial = Dictionary(grouping: parts, by: \.materialIndex)
        for material in byMaterial.keys.sorted() {
            let start = merged.count
            for part in byMaterial[material]! {
                merged.append(contentsOf: indices[part.indexStart ..< part.indexStart + part.indexCount])
            }
            result.append(Part(indexStart: start, indexCount: merged.count - start, materialIndex: material))
        }
        return (merged, result)
    }

    /// From a meshed voxel group. Voxel faces are flat, so each triangle gets its own three
    /// vertices with the face normal; triangles are grouped by material. `lightmapUVs`, when
    /// given, has three per triangle in `voxels.triangles` order
    /// (`LightmapUnwrap.voxelLightmapUVs`).
    public init(_ voxels: VoxelMesh, lightmapUVs voxelLightmapUVs: [SIMD2<Float>]? = nil) {
        let lightmapped = voxelLightmapUVs?.count == voxels.triangles.count * 3
        if lightmapped { lightmapUVs = [] }
        let byMaterial = Dictionary(grouping: voxels.triangles.indices, by: { voxels.triangles[$0].material })
        positions.reserveCapacity(voxels.triangles.count * 3)
        for material in byMaterial.keys.sorted() {
            let start = indices.count
            for t in byMaterial[material]! {
                let (a, b, c) = voxels.triangles[t].indices
                let pa = voxels.positions[Int(a)], pb = voxels.positions[Int(b)], pc = voxels.positions[Int(c)]
                let n = simd_normalize(simd_cross(pb - pa, pc - pa))
                let normal = n.x.isFinite ? n : SIMD3<Float>(0, 0, 1)
                for (i, p) in [pa, pb, pc].enumerated() {
                    if lightmapped { lightmapUVs!.append(voxelLightmapUVs![t * 3 + i]) }
                    indices.append(UInt32(positions.count))
                    positions.append(p)
                    normals.append(normal)
                    uvs.append(Self.planarUV(p, normal: normal))
                }
            }
            parts.append(Part(indexStart: start, indexCount: indices.count - start, materialIndex: Int(material)))
        }
        (boundsMin, boundsMax) = Self.bounds(positions)
    }

    /// Texture coordinates for a voxel face, as upstream's shader makes them for voxels
    /// (GENERATE_PLANAR_UVS in phong_frag_shader): the object-space position on the plane of
    /// the face's main axis, mirrored on some faces so textures read the same way round.
    static func planarUV(_ p: SIMD3<Float>, normal n: SIMD3<Float>) -> SIMD2<Float> {
        let a = abs(n)
        if a.x > a.y && a.x > a.z {
            return SIMD2(n.x < 0 ? -p.y : p.y, p.z)
        } else if a.y > a.x && a.y > a.z {
            return SIMD2(n.y > 0 ? -p.x : p.x, p.z)
        } else {
            return SIMD2(n.z < 0 ? -p.x : p.x, p.y)
        }
    }

    static func bounds(_ positions: [SIMD3<Float>]) -> (SIMD3<Float>, SIMD3<Float>) {
        guard var lo = positions.first else { return (.zero, .zero) }
        var hi = lo
        for p in positions {
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        return (lo, hi)
    }

    /// Area-weighted vertex normals.
    static func smoothNormals(positions: [SIMD3<Float>], indices: [UInt32]) -> [SIMD3<Float>] {
        var sums = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = Int(indices[t]), b = Int(indices[t + 1]), c = Int(indices[t + 2])
            let n = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            sums[a] += n
            sums[b] += n
            sums[c] += n
        }
        return sums.map { s in
            let l = simd_length(s)
            return l > 0 ? s / l : SIMD3(0, 0, 1)
        }
    }
}
