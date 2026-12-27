import simd
import SubstrataAssets
import SubstrataProtocol

/// Turns a server LOD chunk (one 128 m square merged into one model) into a mesh to draw from
/// afar.
///
/// Upstream draws a chunk with a shader that looks up each vertex's material in a table and
/// samples the chunk's texture array. RealityKit can't sample texture arrays, and a chunk can
/// use hundreds of materials, so each vertex instead gets its material's colour, times the
/// average colour of its texture. From 150 m away that is close to what the 64 x 64 textures
/// show, and the whole chunk is one part with a single vertex-colour material.
public enum ChunkMesh {
    public enum BuildError: Error, Equatable, CustomStringConvertible {
        case noMaterialIndices
        case materialOutOfRange(UInt32, count: Int)
        case unusableTexture(String, levels: Int, depth: Int)

        public var description: String {
            switch self {
            case .noMaterialIndices: "chunk mesh: no material index per vertex"
            case let .materialOutOfRange(i, count): "chunk mesh: material \(i) of \(count)"
            case let .unusableTexture(format, levels, depth): "chunk texture: no colours from \(format), \(levels) levels, depth \(depth)"
            }
        }
    }

    /// Each material's linear colour, with its texture's average colour mixed in.
    /// `texture` is the chunk's combined texture array decoded as `.rgba8`, or nil while it
    /// hasn't loaded (or failed): then materials show their plain colour.
    public static func colours(of materials: [LODChunk.Material], texture: GPUTexture?) -> [SIMD3<Float>] {
        let averages = texture.map(layerAverages) ?? []
        return materials.map { m in
            // Upstream leaves the index unset (any bits, NaN included) when there's no texture,
            // and converting such a float to an integer traps: check it is a usable number first.
            let c = m.linearColour
            let colour = c.x.isFinite && c.y.isFinite && c.z.isFinite ? c : SIMD3(repeating: 0.8)
            guard m.hasTexture, m.arrayImageIndex.isFinite, m.arrayImageIndex >= 0,
                  m.arrayImageIndex < Float(averages.count) else { return colour }
            return colour * averages[Int(m.arrayImageIndex)]
        }
    }

    /// The average linear colour of each image of an `.rgba8` texture array, from its smallest
    /// mip level (a few pixels, already averaged by the server's mip filter).
    static func layerAverages(_ texture: GPUTexture) -> [SIMD3<Float>] {
        guard texture.format == .rgba8, let level = texture.levels.last else { return [] }
        let images = max(1, texture.depth)
        let imageSize = level.size / images
        let pixels = imageSize / 4
        guard pixels > 0, level.offset + level.size <= texture.data.count else { return [] }
        return (0..<images).map { im in
            var sum = SIMD3<Float>.zero
            let start = level.offset + im * imageSize
            for p in 0..<pixels {
                let o = start + p * 4
                sum += SIMD3(Float(texture.data[o]), Float(texture.data[o + 1]), Float(texture.data[o + 2])) / 255
            }
            let srgb = sum / Float(pixels)
            return SIMD3(linear(srgb.x), linear(srgb.y), linear(srgb.z))
        }
    }

    static func linear(_ c: Float) -> Float {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    /// The chunk's mesh with each vertex coloured by its material (`colours(of:texture:)`).
    /// It is one part, opaque, with the transparent triangles drawn opaque too.
    public static func meshData(_ mesh: BatchedMesh, materialColours: [SIMD3<Float>]) throws -> MeshData {
        guard let indices = mesh.materialIndices() else { throw BuildError.noMaterialIndices }
        var data = try MeshData(mesh)
        guard indices.count == data.vertexCount else { throw BuildError.noMaterialIndices }
        var colours: [SIMD3<Float>] = []
        colours.reserveCapacity(indices.count)
        for i in indices {
            guard Int(i) < materialColours.count else {
                throw BuildError.materialOutOfRange(i, count: materialColours.count)
            }
            colours.append(materialColours[Int(i)])
        }
        data.colours = colours
        data.coloursAreLinear = true
        // The chunk is drawn from far away only; texture coordinates and lightmaps aren't used.
        data.lightmapUVs = nil
        // One part: the transparent triangles (glass, mostly) are drawn opaque. Each part is a
        // draw call, and transparent ones are sorted every frame; with the whole world on
        // screen the phone spent its frame preparing the ~250 chunk draw calls, not drawing
        // triangles. From 150 m away the glass reads as its tint either way.
        if !data.indices.isEmpty {
            data.parts = [MeshData.Part(indexStart: 0, indexCount: data.indices.count, materialIndex: 0)]
        }
        return data
    }

    /// Several chunk meshes as one, each chunk's triangles kept together: `ranges[i]` is the
    /// span of `meshes[i]` in the merged indices. One part covers them all.
    public static func merge(_ meshes: [MeshData]) -> (mesh: MeshData, ranges: [Range<Int>]) {
        var merged = MeshData()
        merged.coloursAreLinear = true
        var colours: [SIMD3<Float>] = []
        var ranges: [Range<Int>] = []
        let vertices = meshes.reduce(0) { $0 + $1.vertexCount }
        merged.positions.reserveCapacity(vertices)
        merged.normals.reserveCapacity(vertices)
        merged.uvs.reserveCapacity(vertices)
        colours.reserveCapacity(vertices)
        merged.indices.reserveCapacity(meshes.reduce(0) { $0 + $1.indices.count })
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for m in meshes {
            let base = UInt32(merged.positions.count), start = merged.indices.count
            merged.positions += m.positions
            merged.normals += m.normals
            merged.uvs += m.uvs
            colours += m.colours ?? Array(repeating: SIMD3(repeating: 0.8), count: m.vertexCount)
            merged.indices += m.indices.map { $0 + base }
            ranges.append(start ..< merged.indices.count)
            if m.vertexCount > 0 { lo = simd_min(lo, m.boundsMin); hi = simd_max(hi, m.boundsMax) }
        }
        merged.colours = colours
        if !merged.indices.isEmpty {
            merged.parts = [MeshData.Part(indexStart: 0, indexCount: merged.indices.count, materialIndex: 0)]
            merged.boundsMin = lo
            merged.boundsMax = hi
        }
        return (merged, ranges)
    }

    /// The index spans to draw when only the chunks marked in `shown` are: neighbouring spans
    /// joined, so a group with every chunk shown is one draw.
    public static func runs(_ shown: [Bool], _ ranges: [Range<Int>]) -> [Range<Int>] {
        joined(zip(shown, ranges).filter { $0.0 }.map { $0.1 })
    }

    /// Index spans in order, with neighbouring ones joined into one draw.
    public static func joined(_ spans: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for r in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) where !r.isEmpty {
            if let last = result.last, last.upperBound == r.lowerBound {
                result[result.count - 1] = last.lowerBound ..< r.upperBound
            } else {
                result.append(r)
            }
        }
        return result
    }

    /// How much of the light on a baked chunk comes from the sky, whichever way it faces, and
    /// how much more a face square on to the sun gets.
    static let bakedSky: Float = 0.45
    static let bakedSun: Float = 0.75

    /// Mixes the light into the vertex colours, for drawing the chunk unlit: the sky on every
    /// face, plus the sun by how much the face is turned to it. `towardsSun` is in the mesh's
    /// space (the world, Z up). No shadows or reflections; from 150 m away it reads the same.
    public static func bakeLight(_ data: inout MeshData, towardsSun: SIMD3<Float>) {
        guard var colours = data.colours, colours.count == data.normals.count else { return }
        let length = simd_length(towardsSun)
        let sun = length > 1e-6 && length.isFinite ? towardsSun / length : SIMD3<Float>(0, 0, 1)
        for i in colours.indices {
            let facing = max(0, simd_dot(data.normals[i], sun))
            colours[i] *= bakedSky + bakedSun * (facing.isFinite ? facing : 0)
        }
        data.colours = colours
    }

    /// The triangles of a coarser chunk for drawing from a long way off, over the mesh's own
    /// vertices: about `keep` of its triangles, no vertex moved more than `maxError` metres.
    /// Nil when little would be saved.
    public static func coarseIndices(_ mesh: MeshData, keep: Float, maxError: Float) -> [UInt32]? {
        guard mesh.indices.count >= 300, keep > 0, keep < 1, maxError > 0 else { return nil }
        let target = Int(Float(mesh.indices.count) * keep)
        let indices = MeshSimplify.sloppy(positions: mesh.positions, indices: mesh.indices,
                                          targetIndexCount: target, maxError: maxError)
        guard indices.count >= 3, indices.count * 10 <= mesh.indices.count * 8 else { return nil }
        return indices
    }

    /// Adds each chunk's coarse triangles to the end of `merged`'s indices (`merged` and
    /// `ranges` as `merge(meshes)` gave them), and returns each chunk's span of them. They use
    /// the vertices already there, so a chunk costs no more vertices for having both. A chunk
    /// too small to thin gets its full span back. `merged.parts` still covers the full
    /// triangles only.
    public static func appendCoarse(to merged: inout MeshData, of meshes: [MeshData], ranges: [Range<Int>],
                                    keep: Float, maxError: Float) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var base: UInt32 = 0
        for (m, full) in zip(meshes, ranges) {
            if let thin = coarseIndices(m, keep: keep, maxError: maxError) {
                let start = merged.indices.count
                merged.indices += thin.map { $0 + base }
                result.append(start ..< merged.indices.count)
            } else {
                result.append(full)
            }
            base += UInt32(m.vertexCount)
        }
        return result
    }
}
