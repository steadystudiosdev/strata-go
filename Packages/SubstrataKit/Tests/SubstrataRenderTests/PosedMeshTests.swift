import Testing
import simd
import SubstrataProtocol
@testable import SubstrataAssets
@testable import SubstrataRender

/// Skinned object models are drawn as their skeleton places them, not from the raw vertices.
@Suite("Posed object meshes")
struct PosedMeshTests {
    /// A 100-unit triangle on one joint whose root bone scales by 0.01, as Blender exports in
    /// centimetres: 1 m across once posed. Billboards made like this drew 100 times too big.
    static func mesh(rootScale: Float = 0.01) throws -> BatchedMesh {
        var m = BatchedMesh()
        m.attributes = [
            .init(type: .position, componentType: .float, offset: 0),
            .init(type: .joints, componentType: .uint16, offset: 12),
            .init(type: .weights, componentType: .float, offset: 20),
        ]
        var w = BinaryWriter()
        for p in [SIMD3<Float>(0, 0, 0), SIMD3(100, 0, 0), SIMD3(0, 100, 0)] {
            w.writeFloat(p.x); w.writeFloat(p.y); w.writeFloat(p.z)
            for _ in 0..<4 { w.writeInteger(UInt16(0)) }
            w.writeFloat(1); w.writeFloat(0); w.writeFloat(0); w.writeFloat(0)
        }
        m.vertexData = w.bytes
        m.indexType = .uint16
        var iw = BinaryWriter()
        for i in 0..<3 { iw.writeInteger(UInt16(i)) }
        m.indexData = iw.bytes
        m.batches = [.init(indicesStart: 0, numIndices: 3, materialIndex: 0)]
        m.aabbMin = .zero
        m.aabbMax = SIMD3(100, 100, 0)
        var animation = AnimationData()
        animation.nodes = [.init(translation: SIMD4(0, 0, 5, 0), scale: SIMD4(rootScale, rootScale, rootScale, 0), name: "root")]
        animation.sortedNodes = [0]
        animation.jointNodes = [0]
        return try BatchedMesh.decode(try m.encode(animation: animation))
    }

    @Test func skinnedModelsTakeTheirSkeletonsScale() throws {
        let mesh = try Self.mesh()
        #expect(mesh.animationData != nil)
        let raw = try MeshData(mesh)
        #expect(raw.boundsMax.x == 100)
        let posed = try MeshData.posed(mesh)
        #expect(abs(posed.boundsMax.x - 1) < 1e-5)
        #expect(abs(posed.boundsMax.y - 1) < 1e-5)
        #expect(abs(posed.boundsMin.z - 5) < 1e-5)
        #expect(posed.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-4 })
    }

    @Test func plainModelsAreUnchanged() throws {
        var plain = try Self.mesh()
        plain.animationData = nil
        #expect(try MeshData.posed(plain) == MeshData(plain))
    }
}
