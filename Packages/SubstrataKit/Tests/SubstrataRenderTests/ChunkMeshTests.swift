import Testing
import simd
@testable import SubstrataAssets
import SubstrataProtocol
@testable import SubstrataRender

@Suite("LOD chunk meshes")
struct ChunkMeshTests {
    /// Two triangles: an opaque one in material 0 and a transparent one in material 1.
    static var mesh: BatchedMesh {
        var m = BatchedMesh()
        m.attributes = [
            .init(type: .position, componentType: .float, offset: 0),
            .init(type: .matIndex, componentType: .uint32, offset: 12),
        ]
        var w = BinaryWriter()
        let verts: [(SIMD3<Float>, UInt32)] = [
            (SIMD3(0, 0, 0), 0), (SIMD3(1, 0, 0), 0), (SIMD3(0, 1, 0), 0),
            (SIMD3(0, 0, 1), 1), (SIMD3(1, 0, 1), 1), (SIMD3(0, 1, 1), 1),
        ]
        for (p, mat) in verts {
            w.writeFloat(p.x); w.writeFloat(p.y); w.writeFloat(p.z)
            w.writeUInt32(mat)
        }
        m.vertexData = w.bytes
        m.indexType = .uint32
        var iw = BinaryWriter()
        for i in 0..<6 { iw.writeUInt32(UInt32(i)) }
        m.indexData = iw.bytes
        m.batches = [.init(indicesStart: 0, numIndices: 3, materialIndex: 0),
                     .init(indicesStart: 3, numIndices: 3, materialIndex: 1)]
        m.aabbMin = .zero
        m.aabbMax = SIMD3(1, 1, 1)
        return m
    }

    /// Two 2 x 2 images with a 1 x 1 mip each, as BasisTexture decodes an array to `.rgba8`.
    static var texture: GPUTexture {
        let level0: [UInt8] = Array(repeating: [255, 255, 255, 255], count: 8).flatMap { $0 }
        let level1: [UInt8] = [255, 0, 0, 255, /* image 1: */ 188, 188, 188, 255]
        return GPUTexture(format: .rgba8, width: 2, height: 2, depth: 2, arrayImageCount: 2, frameCount: 1,
                          frameDuration: nil, hasAlpha: false,
                          levels: [.init(offset: 0, size: 32), .init(offset: 32, size: 8)],
                          frameSize: 40, data: level0 + level1)
    }

    @Test func texturedMaterialsTakeTheirLayersAverageColour() {
        let red = LODChunk.Material(linearColour: SIMD3(1, 1, 1), flags: 2, arrayImageIndex: 0)
        let grey = LODChunk.Material(linearColour: SIMD3(0.5, 1, 1), flags: 2, arrayImageIndex: 1)
        let plain = LODChunk.Material(linearColour: SIMD3(0.1, 0.2, 0.3), flags: 0, arrayImageIndex: 1)
        let outOfRange = LODChunk.Material(linearColour: SIMD3(0.4, 0.4, 0.4), flags: 2, arrayImageIndex: 9)
        let c = ChunkMesh.colours(of: [red, grey, plain, outOfRange], texture: Self.texture)
        #expect(c[0] == SIMD3(1, 0, 0))
        // sRGB 188 is about 0.5 linear.
        #expect(abs(c[1].x - 0.25) < 0.01 && abs(c[1].y - 0.5) < 0.01)
        #expect(c[2] == SIMD3(0.1, 0.2, 0.3))
        #expect(c[3] == SIMD3(0.4, 0.4, 0.4))
        // Before the texture loads, plain colours.
        #expect(ChunkMesh.colours(of: [red], texture: nil) == [SIMD3(1, 1, 1)])
    }

    /// Upstream leaves the array index unset when a material has no texture: it can be any
    /// float, NaN included. That crashed the app on the main world.
    @Test func ignoresGarbageIndicesAndFlags() {
        let garbage: [Float] = [.nan, .infinity, -.infinity, 1e30, -1e30, -1]
        for g in garbage {
            let untextured = LODChunk.Material(linearColour: SIMD3(0.1, 0.2, 0.3), flags: 0, arrayImageIndex: g)
            let textured = LODChunk.Material(linearColour: SIMD3(0.1, 0.2, 0.3), flags: 2, arrayImageIndex: g)
            let oddFlags = LODChunk.Material(linearColour: SIMD3(0.1, 0.2, 0.3), flags: g, arrayImageIndex: 0)
            let c = ChunkMesh.colours(of: [untextured, textured, oddFlags], texture: Self.texture)
            #expect(c.allSatisfy { $0 == SIMD3(0.1, 0.2, 0.3) }, "\(g)")
        }
        let nanColour = LODChunk.Material(linearColour: SIMD3(.nan, 0, 0))
        #expect(ChunkMesh.colours(of: [nanColour], texture: nil) == [SIMD3(repeating: 0.8)])
    }

    @Test func verticesTakeTheirMaterialsColour() throws {
        let colours: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 0, 1)]
        let data = try ChunkMesh.meshData(Self.mesh, materialColours: colours)
        #expect(data.vertexCount == 6)
        #expect(data.colours == [colours[0], colours[0], colours[0], colours[1], colours[1], colours[1]])
        #expect(data.coloursAreLinear)
        // One draw: transparent triangles go in with the opaque ones.
        #expect(data.parts.count == 1)
        #expect(data.parts[0].materialIndex == 0 && data.parts[0].indexCount == 6)
    }

    @Test func refusesMissingMaterials() {
        #expect(throws: ChunkMesh.BuildError.materialOutOfRange(1, count: 1)) {
            try ChunkMesh.meshData(Self.mesh, materialColours: [SIMD3(1, 1, 1)])
        }
        var plain = Self.mesh
        plain.attributes.removeLast()
        #expect(throws: (any Error).self) { try ChunkMesh.meshData(plain, materialColours: [SIMD3(1, 1, 1)]) }
    }

    @Test func mergesChunksOneAfterAnother() throws {
        let a = try ChunkMesh.meshData(Self.mesh, materialColours: [SIMD3(1, 0, 0), SIMD3(0, 0, 1)])
        var b = a
        b.positions = b.positions.map { $0 + SIMD3(10, 0, 0) }
        b.boundsMin += SIMD3(10, 0, 0)
        b.boundsMax += SIMD3(10, 0, 0)
        let (merged, ranges) = ChunkMesh.merge([a, b])
        #expect(merged.vertexCount == 12)
        #expect(ranges == [0 ..< 6, 6 ..< 12])
        #expect(Array(merged.indices[6...]) == a.indices.map { $0 + 6 })
        #expect(merged.colours?.count == 12)
        #expect(merged.parts.count == 1 && merged.parts[0].indexCount == 12)
        #expect(merged.boundsMin.x == 0 && merged.boundsMax.x == 11)
    }

    @Test func drawsNeighbouringChunksAsOneSpan() {
        let ranges = [0 ..< 6, 6 ..< 9, 9 ..< 15, 15 ..< 15, 15 ..< 30]
        #expect(ChunkMesh.runs([true, true, true, true, true], ranges) == [0 ..< 30])
        #expect(ChunkMesh.runs([true, false, true, true, true], ranges) == [0 ..< 6, 9 ..< 30])
        #expect(ChunkMesh.runs([false, false, false, false, false], ranges) == [])
    }

    @Test func bakedLightFollowsTheSun() throws {
        // Both triangles face up (+z).
        var data = try ChunkMesh.meshData(Self.mesh, materialColours: [SIMD3(1, 1, 1), SIMD3(0.5, 0.5, 0.5)])
        data.normals = Array(repeating: SIMD3(0, 0, 1), count: data.vertexCount)
        var lit = data, shaded = data
        ChunkMesh.bakeLight(&lit, towardsSun: SIMD3(0, 0, 2))
        ChunkMesh.bakeLight(&shaded, towardsSun: SIMD3(0, 0, -1))
        let full = ChunkMesh.bakedSky + ChunkMesh.bakedSun
        #expect(abs(lit.colours![0].x - full) < 1e-5)
        #expect(abs(lit.colours![3].x - 0.5 * full) < 1e-5)
        #expect(abs(shaded.colours![0].x - ChunkMesh.bakedSky) < 1e-5)
    }

    /// A 40 x 40 grid of small squares, flat, 1 m apart: 3,200 triangles that a coarse mesh
    /// can cover with far fewer.
    static var grid: MeshData {
        var data = MeshData()
        let n = 40
        for y in 0...n {
            for x in 0...n {
                data.positions.append(SIMD3(Float(x), Float(y), 0))
                data.normals.append(SIMD3(0, 0, 1))
                data.uvs.append(.zero)
            }
        }
        data.colours = data.positions.map { SIMD3($0.x / Float(n), $0.y / Float(n), 0.5) }
        data.coloursAreLinear = true
        for y in 0..<n {
            for x in 0..<n {
                let a = UInt32(y * (n + 1) + x), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                data.indices += [a, b, d, a, d, c]
            }
        }
        data.parts = [.init(indexStart: 0, indexCount: data.indices.count, materialIndex: 0)]
        (data.boundsMin, data.boundsMax) = MeshData.bounds(data.positions)
        return data
    }

    @Test func coarseTrianglesAreFewerAndUseTheSameVertices() throws {
        let grid = Self.grid
        let coarse = try #require(ChunkMesh.coarseIndices(grid, keep: 0.2, maxError: 4))
        #expect(coarse.count >= 3 && coarse.count % 3 == 0)
        #expect(coarse.count <= grid.indices.count * 8 / 10)
        #expect(coarse.allSatisfy { Int($0) < grid.vertexCount })
    }

    @Test func smallMeshesAreNotThinned() throws {
        let small = try ChunkMesh.meshData(Self.mesh, materialColours: [SIMD3(1, 0, 0), SIMD3(0, 0, 1)])
        #expect(ChunkMesh.coarseIndices(small, keep: 0.2, maxError: 1.5) == nil)
        #expect(ChunkMesh.coarseIndices(Self.grid, keep: 1, maxError: 1.5) == nil)
    }

    /// A group's coarse triangles go after all its full ones, each chunk's pointing at that
    /// chunk's own vertices; a chunk too small to thin keeps its full span.
    @Test func coarseTrianglesFollowTheFullOnesChunkByChunk() throws {
        let small = try ChunkMesh.meshData(Self.mesh, materialColours: [SIMD3(1, 0, 0), SIMD3(0, 0, 1)])
        let meshes = [Self.grid, small, Self.grid]
        let (full, ranges) = ChunkMesh.merge(meshes)
        var merged = full
        let fullCount = merged.indices.count
        let vertices = merged.vertexCount
        let coarse = ChunkMesh.appendCoarse(to: &merged, of: meshes, ranges: ranges, keep: 0.2, maxError: 4)
        #expect(coarse.count == 3)
        #expect(merged.vertexCount == vertices)
        #expect(merged.parts == [.init(indexStart: 0, indexCount: fullCount, materialIndex: 0)])
        #expect(coarse[1] == ranges[1])
        #expect(coarse[0].lowerBound == fullCount && coarse[0].upperBound == coarse[2].lowerBound)
        #expect(coarse[2].upperBound == merged.indices.count)
        #expect(coarse[0].count < ranges[0].count && coarse[0].count == coarse[2].count)
        // Each chunk's coarse triangles stay within its own vertices.
        let firstOfThird = UInt32(Self.grid.vertexCount + small.vertexCount)
        #expect(merged.indices[coarse[0]].allSatisfy { $0 < UInt32(Self.grid.vertexCount) })
        #expect(merged.indices[coarse[2]].allSatisfy { $0 >= firstOfThird && Int($0) < vertices })
    }

    @Test func spansAreJoinedInOrder() {
        #expect(ChunkMesh.joined([20 ..< 30, 0 ..< 6, 6 ..< 9, 40 ..< 40]) == [0 ..< 9, 20 ..< 30])
        #expect(ChunkMesh.joined([]) == [])
    }
}
