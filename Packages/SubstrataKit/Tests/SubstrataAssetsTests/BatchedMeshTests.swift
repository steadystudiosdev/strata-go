import CryptoKit
import Foundation
import Testing
import simd
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream `BatchedMesh::readFromData` decoded from a fixture mesh
/// (Tools/GoldenFixtures/build_bmesh.sh).
struct ExpectedMesh: Decodable {
    struct Attribute: Decodable { var type: UInt32; var componentType: UInt32; var offset: Int }
    struct Batch: Decodable { var indicesStart: UInt32; var numIndices: UInt32; var materialIndex: UInt32 }

    var ok: Bool
    var attributes: [Attribute]?
    var batches: [Batch]?
    var indexType: UInt32?
    var indexDataSize: Int?
    var indexDataSHA256: String?
    var vertexDataSize: Int?
    var vertexDataSHA256: String?
    var aabbMin: [Double]?
    var aabbMax: [Double]?
    var uv0Scale: Double?
    var uv1Scale: Double?
    var hasAnimation: Bool?
    /// Whether upstream `checkValidAndSanitiseMesh` accepted it.
    var valid: Bool?
}

private func sha256(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@Suite("BatchedMesh (.bmesh)")
struct BatchedMeshTests {
    static let names = GoldenFixtures.meshNames

    @Test("The fixture meshes are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 19)
    }

    @Test("Decodes each mesh exactly as upstream", arguments: names)
    func matchesUpstream(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedMesh.self, from: Data(try GoldenFixtures.mesh(name, extension: "json")))
        let bytes = try GoldenFixtures.mesh(name)

        guard expected.ok else {
            // Upstream rejected this one. The geometry may still decode here when the fault is in
            // the animation data (which we keep undecoded for now), but it must not crash.
            _ = try? BatchedMesh.decode(bytes)
            return
        }

        let mesh = try BatchedMesh.decode(bytes)
        #expect(mesh.attributes.map(\.type.rawValue) == expected.attributes?.map(\.type))
        #expect(mesh.attributes.map(\.componentType.rawValue) == expected.attributes?.map(\.componentType))
        #expect(mesh.attributes.map(\.offset) == expected.attributes?.map(\.offset))
        #expect(mesh.batches.map(\.indicesStart) == expected.batches?.map(\.indicesStart))
        #expect(mesh.batches.map(\.numIndices) == expected.batches?.map(\.numIndices))
        #expect(mesh.batches.map(\.materialIndex) == expected.batches?.map(\.materialIndex))
        #expect(mesh.indexType.rawValue == expected.indexType)
        #expect(mesh.indexData.count == expected.indexDataSize)
        #expect(sha256(mesh.indexData) == expected.indexDataSHA256)
        #expect(mesh.vertexData.count == expected.vertexDataSize)
        #expect(sha256(mesh.vertexData) == expected.vertexDataSHA256)
        #expect([mesh.aabbMin.x, mesh.aabbMin.y, mesh.aabbMin.z] == expected.aabbMin?.map { Float($0) })
        #expect([mesh.aabbMax.x, mesh.aabbMax.y, mesh.aabbMax.z] == expected.aabbMax?.map { Float($0) })
        #expect(mesh.uv0Scale == expected.uv0Scale.map { Float($0) })
        #expect(mesh.uv1Scale == expected.uv1Scale.map { Float($0) })
        #expect((mesh.animationData != nil) == expected.hasAnimation)

        // Joint indices are checked against the animation data, which isn't decoded yet, so
        // only the geometry checks run here.
        if expected.valid == true {
            try mesh.validate()
        } else if mesh.attribute(.joints) == nil {
            #expect(throws: BatchedMesh.ValidationError.self) { try mesh.validate() }
        }
    }

    @Test("Float views of a quantised mesh stay inside its bounds")
    func quantisedAttributes() throws {
        let mesh = try BatchedMesh.decode(try GoldenFixtures.mesh("xbot"))
        #expect(mesh.attribute(.position)?.componentType == .uint16)
        #expect(mesh.attribute(.normal)?.componentType == .oct16)

        let positions = mesh.positions()
        #expect(positions.count == mesh.vertexCount)
        let slack: Float = 1e-4
        for p in positions {
            #expect(all(p .>= mesh.aabbMin - slack) && all(p .<= mesh.aabbMax + slack))
        }
        let normals = try #require(mesh.normals())
        #expect(normals.allSatisfy { abs(simd_length($0) - 1) < 1e-3 })
        #expect(try #require(mesh.uv0()).count == mesh.vertexCount)
        #expect(mesh.indices().allSatisfy { Int($0) < mesh.vertexCount })
    }

    @Test("Float views of the plain cube")
    func cubeAttributes() throws {
        let mesh = try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315"))
        let positions = mesh.positions()
        #expect(positions.count == 24)
        // A cube's corners are all at the same distance from its centre.
        let centre = (mesh.aabbMin + mesh.aabbMax) / 2
        let radii = positions.map { simd_length($0 - centre) }
        #expect(radii.allSatisfy { abs($0 - radii[0]) < 1e-4 })
        let normals = try #require(mesh.normals())
        // Packed normals keep 10 bits, so axis-aligned faces come back within a degree or so.
        #expect(normals.allSatisfy { n in [n.x, n.y, n.z].contains { abs(abs($0) - 1) < 0.01 } })
        #expect(mesh.indices().count == 36)
    }

    @Test("An uncompressed mesh reads straight through")
    func uncompressed() throws {
        // Upstream writes only compressed meshes now, but readFromData still takes plain ones.
        var bytes: [UInt8] = []
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        func f32(_ v: Float) { u32(v.bitPattern) }
        u32(BatchedMesh.magicNumber); u32(3); u32(60); u32(0) // magic, version, header size, flags
        u32(1); u32(1); u32(BatchedMesh.ComponentType.uint8.rawValue) // attributes, batches, index type
        u32(3); u32(36) // index bytes, vertex bytes
        [0, 0, 0, 1, 1, 0].forEach(f32) // AABB
        f32(1); f32(1) // uv scales
        u32(0); u32(0) // position, float
        u32(0); u32(3); u32(7) // batch
        bytes += [0, 1, 2]
        [0, 0, 0, 1, 0, 0, 0, 1, 0].forEach(f32)

        let mesh = try BatchedMesh.decode(bytes)
        #expect(mesh.indexType == .uint16)
        #expect(mesh.indices() == [0, 1, 2])
        #expect(mesh.positions() == [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)])
        #expect(mesh.batches == [BatchedMesh.Batch(indicesStart: 0, numIndices: 3, materialIndex: 7)])
        #expect(mesh.animationData == nil)
        try mesh.validate()
    }

    @Test("Bad input is rejected, not crashed on")
    func badInput() throws {
        let cube = try GoldenFixtures.mesh("Cube_obj_11907297875084081315")
        #expect(throws: BatchedMesh.DecodeError.self) { try BatchedMesh.decode([]) }
        #expect(throws: BatchedMesh.DecodeError.self) { try BatchedMesh.decode(Array(repeating: 0, count: 60)) }
        // Every truncation of a real mesh fails cleanly.
        for length in 0..<cube.count {
            #expect(throws: (any Error).self) { try BatchedMesh.decode(Array(cube[0..<length])) }
        }
        // Flipping bytes must never crash (it may still decode).
        for i in stride(from: 0, to: cube.count, by: 3) {
            var damaged = cube
            damaged[i] ^= 0xA5
            if let mesh = try? BatchedMesh.decode(damaged) { _ = try? mesh.validate() }
        }
    }

    @Test("An index past the last vertex fails validation")
    func outOfRangeIndex() throws {
        var mesh = try BatchedMesh.decode(try GoldenFixtures.mesh("uint32_indices"))
        mesh.indexData.storeUInt32(99, at: 0)
        #expect(throws: BatchedMesh.ValidationError.self) { try mesh.validate() }
    }

    @Test("Half floats round to nearest even, like a C++ cast")
    func halfFloats() {
        #expect(HalfFloat.bits(from: 0) == 0)
        #expect(HalfFloat.bits(from: 1) == 0x3C00)
        #expect(HalfFloat.bits(from: -2) == 0xC000)
        #expect(HalfFloat.bits(from: 65504) == 0x7BFF)
        #expect(HalfFloat.bits(from: 65520) == 0x7C00) // Rounds up to infinity.
        #expect(HalfFloat.bits(from: 0x1p-24) == 0x0001) // Smallest subnormal.
        #expect(HalfFloat.bits(from: 0x1p-25) == 0) // Halfway to zero: ties to even.
        #expect(HalfFloat.bits(from: 1 + 0x1p-11) == 0x3C00) // Halfway: ties to even.
        #expect(HalfFloat.bits(from: 1 + 0x1p-11 + 0x1p-20) == 0x3C01)
        for bits: UInt16 in [0x0001, 0x03FF, 0x0400, 0x3555, 0x7BFF, 0xBC00] {
            #expect(HalfFloat.bits(from: HalfFloat.float(fromBits: bits)) == bits)
        }
    }

    @Test("The octahedral filter matches meshoptimizer's scalar version")
    func octFilter() {
        // Expected values from meshoptimizer's scalar C (MESHOPTIMIZER_NO_SIMD).
        var data: [UInt8] = [0, 0, 127, 0, UInt8(bitPattern: -127), 0, 0, 0, 64, 64, 127, 0]
        BatchedMesh.decodeFilterOct8(&data, count: 3)
        #expect(Array(data[0..<3]) == [0, 0, 127])
        #expect(Array(data[4..<7]) == [0, UInt8(bitPattern: -90), UInt8(bitPattern: -90)])
        #expect(Array(data[8..<11]) == [90, 90, UInt8(bitPattern: -1)])
    }

    @Test("Packed normals come back as unit vectors")
    func normalPacking() {
        let up = BatchedMesh.packNormalWithW(SIMD4(0, 0, 1, 0))
        #expect(simd_distance(BatchedMesh.unpackNormal(up), SIMD3(0, 0, 1)) < 1e-6)
        let down = BatchedMesh.packNormalWithW(SIMD4(0, -1, 0, 0))
        #expect(simd_distance(BatchedMesh.unpackNormal(down), SIMD3(0, -1, 0)) < 1e-6)
        // oct16 with u = 0, v = 0 is +z; u = 127 (high byte), v = 0 is +x.
        #expect(simd_distance(BatchedMesh.decodeOct16(0x0000), SIMD3(0, 0, 1)) < 1e-6)
        #expect(simd_distance(BatchedMesh.decodeOct16(0x7F00), SIMD3(1, 0, 0)) < 1e-6)
    }
}
