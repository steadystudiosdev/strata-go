import CryptoKit
import Foundation
import Testing
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream's UVUnwrapper laid out for a fixture voxel group (Tools/GoldenFixtures/build_unwrap.sh).
private struct ExpectedUnwrap: Decodable {
    struct Case: Decodable {
        var transform: String
        var position: [Double]
        var axis: [Float]
        var angle: Float
        var scale: [Float]
        var sideRes: Int
        var patches: Int
        var triangleCount: Int
        var matrixBits: [UInt32]
        var uvsSHA256: String
        var firstUVBits: [UInt32]
    }
    var cases: [Case]
}

private func sha256(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@Suite("Lightmap unwrapping")
struct LightmapUnwrapTests {
    static let names = GoldenFixtures.unwrapNames

    @Test("The fixture voxel groups are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 10)
    }

    @Test("Lays out lightmap UVs exactly as upstream", arguments: names)
    func matchesUpstream(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedUnwrap.self, from: Data(try GoldenFixtures.unwrap(name, extension: "json")))
        let voxels = try VoxelGroup.decompress(try GoldenFixtures.unwrap(name))
        let mesh = try VoxelMesh.build(voxels)
        for c in expected.cases {
            let m = LightmapUnwrap.obToWorld(position: SIMD3(c.position[0], c.position[1], c.position[2]),
                                             axis: SIMD3(c.axis[0], c.axis[1], c.axis[2]), angle: c.angle,
                                             scale: SIMD3(c.scale[0], c.scale[1], c.scale[2]))
            #expect(m.elements.map(\.bitPattern) == c.matrixBits, "\(c.transform) matrix")
            let sideRes = LightmapUnwrap.sideResolution(boundsMin: mesh.boundsMin, boundsMax: mesh.boundsMax, obToWorld: m)
            #expect(sideRes == c.sideRes, "\(c.transform) side res")
            #expect(mesh.triangles.count == c.triangleCount)

            let result = LightmapUnwrap.unwrap(positions: mesh.positions, triangles: mesh.triangles.map(\.indices),
                                               obToWorld: m, normedMargin: 2 / Float(c.sideRes))
            #expect(result.patchCount == c.patches, "\(c.transform) patches")
            let bits = result.uvs.flatMap { [$0.x.bitPattern, $0.y.bitPattern] }
            #expect(Array(bits.prefix(c.firstUVBits.count)) == c.firstUVBits, "\(c.transform) first UVs")
            var bytes: [UInt8] = []
            bytes.reserveCapacity(bits.count * 4)
            for b in bits { withUnsafeBytes(of: b.littleEndian) { bytes += $0 } }
            #expect(sha256(bytes) == c.uvsSHA256, "\(c.transform) UVs")
        }
    }

    @Test("Sorts like MSVC's std::sort")
    func msvcSortSorts() {
        var state: UInt32 = 1
        for n in stride(from: 0, to: 3000, by: 37) {
            var values: [Int] = (0..<n).map { _ in
                state = state &* 1664525 &+ 1013904223
                return Int(state >> 8) % 50
            }
            MSVCSort.sort(&values) { $0 > $1 }
            #expect(values == values.sorted(by: >))
        }
    }
}
