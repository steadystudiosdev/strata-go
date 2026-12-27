import CryptoKit
import Foundation
import Testing
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream made from a fixture voxel group (Tools/GoldenFixtures/build_voxels.sh).
struct ExpectedVoxels: Decodable {
    struct Mesh: Decodable {
        var subsample: Int
        var transparent0: Bool
        var error: String?
        var vertexCount: Int?
        var triangleCount: Int?
        var aabbMin: [Float]?
        var aabbMax: [Float]?
        var positionsSHA256: String?
        var trianglesSHA256: String?
    }
    var voxelCount: Int
    var voxelsSHA256: String?
    var materialCount: Int?
    var meshes: [Mesh]?
}

private func sha256(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private func littleEndianBytes<T: FixedWidthInteger>(_ values: [T]) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(values.count * MemoryLayout<T>.size)
    for v in values { withUnsafeBytes(of: v.littleEndian) { out += $0 } }
    return out
}

@Suite("Voxel meshes")
struct VoxelMeshTests {
    static let names = GoldenFixtures.voxelNames

    @Test("The fixture voxel groups are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 7)
    }

    @Test("Decompresses and meshes each group exactly as upstream", arguments: names)
    func matchesUpstream(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedVoxels.self, from: Data(try GoldenFixtures.voxels(name, extension: "json")))
        let voxels = try VoxelGroup.decompress(try GoldenFixtures.voxels(name))
        #expect(voxels.count == expected.voxelCount)
        let raw = littleEndianBytes(voxels.flatMap { [$0.position.x, $0.position.y, $0.position.z, $0.material] })
        #expect(sha256(raw) == expected.voxelsSHA256)

        for case_ in expected.meshes ?? [] {
            let transparent = case_.transparent0 ? [true] : []
            if let error = case_.error {
                #expect(throws: VoxelMesh.BuildError.self, "upstream: \(error)") {
                    try VoxelMesh.build(voxels, subsample: case_.subsample, transparentMaterials: transparent)
                }
                continue
            }
            let mesh = try VoxelMesh.build(voxels, subsample: case_.subsample, transparentMaterials: transparent)
            #expect(mesh.positions.count == case_.vertexCount, "subsample \(case_.subsample)")
            #expect(mesh.triangles.count == case_.triangleCount, "subsample \(case_.subsample)")
            #expect([mesh.boundsMin.x, mesh.boundsMin.y, mesh.boundsMin.z] == case_.aabbMin)
            #expect([mesh.boundsMax.x, mesh.boundsMax.y, mesh.boundsMax.z] == case_.aabbMax)
            let positions = littleEndianBytes(mesh.positions.flatMap { [$0.x.bitPattern, $0.y.bitPattern, $0.z.bitPattern] })
            #expect(sha256(positions) == case_.positionsSHA256, "subsample \(case_.subsample), transparent \(case_.transparent0)")
            let triangles = littleEndianBytes(mesh.triangles.flatMap { [$0.indices.0, $0.indices.1, $0.indices.2, $0.material] })
            #expect(sha256(triangles) == case_.trianglesSHA256, "subsample \(case_.subsample), transparent \(case_.transparent0)")
        }
    }

    // Upstream VoxelMeshBuilding::test().

    @Test func singleVoxel() throws {
        var mesh = try VoxelMesh.build([Voxel(.zero, material: 0)])
        #expect(mesh.materialCount == 1)
        #expect(mesh.triangles.count == 12)
        #expect(mesh.boundsMin == .zero && mesh.boundsMax == SIMD3(1, 1, 1))
        mesh = try VoxelMesh.build([Voxel(.zero, material: 0)], subsample: 4)
        #expect(mesh.triangles.count == 12)
        #expect(mesh.boundsMin == .zero && mesh.boundsMax == SIMD3(1, 1, 1))

        mesh = try VoxelMesh.build([Voxel(SIMD3(1, 2, 3), material: 0)])
        #expect(mesh.triangles.count == 12)
        #expect(mesh.boundsMin == SIMD3(1, 2, 3) && mesh.boundsMax == SIMD3(2, 3, 4))
    }

    @Test func separatedVoxels() throws {
        let voxels = [
            Voxel(SIMD3(0, 0, 0), material: 0), Voxel(SIMD3(10, 0, 1), material: 1),
            Voxel(SIMD3(20, 0, 1), material: 0), Voxel(SIMD3(30, 0, 1), material: 1),
            Voxel(SIMD3(40, 0, 1), material: 0), Voxel(SIMD3(50, 0, 1), material: 1),
        ]
        var mesh = try VoxelMesh.build(voxels)
        #expect(mesh.materialCount == 2)
        #expect(mesh.triangles.count == 6 * 6 * 2)
        #expect(mesh.boundsMin == .zero && mesh.boundsMax == SIMD3(51, 1, 2))
        mesh = try VoxelMesh.build(voxels, subsample: 4)
        #expect(mesh.triangles.count == 6 * 6 * 2)
        #expect(mesh.boundsMax == SIMD3(Float(50 / 4 + 1), 1, Float(2 / 4 + 1)))
    }

    @Test func adjacentVoxelsMerge() throws {
        // Same material: one box, 6 quads.
        var mesh = try VoxelMesh.build([Voxel(SIMD3(0, 0, 0), material: 0), Voxel(SIMD3(1, 0, 0), material: 0)])
        #expect(mesh.triangles.count == 12)
        // Different opaque materials: the shared face is hidden; each end and side is its own quad.
        mesh = try VoxelMesh.build([Voxel(SIMD3(0, 0, 0), material: 0), Voxel(SIMD3(1, 0, 0), material: 1)])
        #expect(mesh.triangles.count == 20)
        // Material 1 transparent: material 0 keeps its face towards it.
        mesh = try VoxelMesh.build([Voxel(SIMD3(0, 0, 0), material: 0), Voxel(SIMD3(1, 0, 0), material: 1)],
                                   transparentMaterials: [false, true])
        #expect(mesh.triangles.count == 22)
    }

    @Test func badInput() {
        #expect(throws: VoxelMesh.BuildError.self) { try VoxelMesh.build([]) }
        #expect(throws: VoxelMesh.BuildError.self) { try VoxelMesh.build([Voxel(.zero, material: -1)]) }
        #expect(throws: VoxelMesh.BuildError.self) { try VoxelMesh.build([Voxel(.zero, material: 255)]) }
        #expect(throws: VoxelMesh.BuildError.self) { try VoxelMesh.build([Voxel(SIMD3(40_000, 0, 0), material: 0)]) }
        #expect(throws: VoxelMesh.BuildError.self) {
            // 60001 x 60001 cells: too many.
            try VoxelMesh.build([Voxel(SIMD3(-30_000, -30_000, 0), material: 0), Voxel(SIMD3(30_000, 30_000, 0), material: 0)])
        }
        #expect(throws: VoxelGroup.DecodeError.self) { try VoxelGroup.decompress([]) }
        #expect(throws: VoxelGroup.DecodeError.self) { try VoxelGroup.decompress([1, 2, 3, 4, 5]) }
    }

    @Test func truncatedGroupsAreRejected() throws {
        let good = try GoldenFixtures.voxels("ob_153529_voxeldata")
        for length in 0..<good.count {
            #expect(throws: VoxelGroup.DecodeError.self) { try VoxelGroup.decompress(Array(good[0..<length])) }
        }
    }

    @Test func lodSubsampling() {
        #expect(VoxelMesh.subsample(forLODLevel: 0, voxelCount: 1000) == 1)
        #expect(VoxelMesh.subsample(forLODLevel: 1, voxelCount: 1000) == 2)
        #expect(VoxelMesh.subsample(forLODLevel: 2, voxelCount: 1000) == 4)
        #expect(VoxelMesh.subsample(forLODLevel: 2, voxelCount: 256) == 1)
        #expect(VoxelMesh.subsample(forLODLevel: -1, voxelCount: 1000) == 1)
    }
}
