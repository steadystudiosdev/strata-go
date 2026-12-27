import Foundation
import Testing
import simd
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream made of each file (Tools/GoldenFixtures/dump_gltf.cpp): a GLB or VRM file
/// loaded by glare-core `FormatDecoderGLTF`, sanitised, and for VRM turned round, as the
/// desktop client does before uploading an avatar.
private struct ExpectedImport: Decodable {
    struct Image: Decodable, Equatable {
        var name: String
        var `extension`: String
    }
    struct Material: Decodable {
        var colour: [String]
        var alpha: String
        var roughness: String
        var metallic: String
        var emissive: [String]
        var doubleSided: Bool
        var colourTexture: Image?
        var metallicRoughnessTexture: Image?
        var emissiveTexture: Image?
        var normalTexture: Image?
    }
    var ok: Bool
    var materials: [Material]?
}

private struct ExpectedBones: Decodable {
    var vrmBones: [String: Int]?
}

private func hex(_ f: Float) -> String { String(format: "%08x", f.bitPattern) }

@Suite("glTF import")
struct GLTFImportTests {
    static let names = ["meebit_09842_t_solid", "RiggedSimple", "CesiumMan", "Fox", "BoxTextured", "BoxVertexColors",
                        "BoxInterleaved", "OrientationTest", "BoxAnimated"]

    @Test func everyFixtureIsListed() {
        #expect(GoldenFixtures.gltfNames == Self.names.sorted())
    }

    /// The mesh matches upstream's: same layout, batches and indices to the byte, and the same
    /// vertices (to the last bit where upstream's maths allows it; see `vertexDifferences`).
    /// The Meebit is left out: upstream's mesh of it can't be published here.
    @Test(arguments: names.filter { $0 != "meebit_09842_t_solid" })
    func meshMatchesUpstream(name: String) throws {
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf(name, extension: "glb"))
        let expected = try BatchedMesh.decode(try GoldenFixtures.gltf(name, extension: "bmesh"))
        let mesh = imported.mesh
        #expect(mesh.attributes == expected.attributes)
        #expect(mesh.batches == expected.batches)
        #expect(mesh.indexType == expected.indexType)
        #expect(mesh.indexData == expected.indexData)
        #expect(mesh.aabbMin == expected.aabbMin)
        #expect(mesh.aabbMax == expected.aabbMax)
        #expect(mesh.vertexData.count == expected.vertexData.count)
        guard mesh.attributes == expected.attributes, mesh.vertexData.count == expected.vertexData.count else { return }
        let differences = Self.vertexDifferences(mesh, expected)
        #expect(differences.isEmpty, "\(name): \(differences)")
    }

    /// Per attribute, values that differ beyond rounding: floats by more than a part in 10⁵,
    /// packed normals by more than one step in any component, joints at all.
    static func vertexDifferences(_ a: BatchedMesh, _ b: BatchedMesh) -> [String] {
        var out: [String] = []
        let stride = a.vertexSize
        for attr in a.attributes {
            var bad = 0, inexact = 0
            for v in 0..<a.vertexCount {
                let o = v * stride + attr.offset
                if a.vertexData[o ..< o + attr.size] != b.vertexData[o ..< o + attr.size] { inexact += 1 } else { continue }
                switch attr.componentType {
                case .float:
                    for c in 0 ..< attr.size / 4 {
                        let x = a.vertexData.float(at: o + c * 4), y = b.vertexData.float(at: o + c * 4)
                        if abs(x - y) > 1e-5 * max(1, abs(y)) { bad += 1; break }
                    }
                case .packedNormal:
                    let p = a.vertexData.loadUInt32(at: o), q = b.vertexData.loadUInt32(at: o)
                    for shift in [0, 10, 20] as [UInt32] {
                        let x = Int32(bitPattern: ((p >> shift) & 1023) << 22) >> 22
                        let y = Int32(bitPattern: ((q >> shift) & 1023) << 22) >> 22
                        if abs(x - y) > 1 { bad += 1; break }
                    }
                default:
                    bad += 1
                }
            }
            if bad > 0 { out.append("\(attr.type): \(bad) of \(a.vertexCount) differ (\(inexact) not bit-exact)") }
        }
        return out
    }

    @Test(arguments: names)
    func skeletonMatchesUpstream(name: String) throws {
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf(name, extension: "glb"))
        let json = Data(try GoldenFixtures.gltf(name, extension: "anim.json"))
        AnimationDataTests.check(imported.animation, against: try JSONDecoder().decode(ExpectedAnimation.self, from: json))
        let bones = try JSONDecoder().decode(ExpectedBones.self, from: json).vrmBones
        #expect(imported.animation.vrmHumanBones == bones)
    }

    @Test(arguments: names)
    func materialsMatchUpstream(name: String) throws {
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf(name, extension: "glb"))
        let expected = try JSONDecoder().decode(ExpectedImport.self, from: Data(try GoldenFixtures.gltf(name, extension: "json")))
        #expect(expected.ok)
        let materials = try #require(expected.materials)
        #expect(imported.materials.count == materials.count)
        func image(_ i: Int?) -> ExpectedImport.Image? {
            i.map { ExpectedImport.Image(name: imported.images[$0].name, extension: imported.images[$0].fileExtension) }
        }
        for (m, e) in zip(imported.materials, materials) {
            #expect([m.colour.x, m.colour.y, m.colour.z].map(hex) == e.colour)
            #expect(hex(m.alpha) == e.alpha)
            #expect(hex(m.roughness) == e.roughness)
            #expect(hex(m.metallic) == e.metallic)
            #expect([m.emissive.x, m.emissive.y, m.emissive.z].map(hex) == e.emissive)
            #expect(m.doubleSided == e.doubleSided)
            #expect(image(m.colourTexture) == e.colourTexture)
            #expect(image(m.metallicRoughnessTexture) == e.metallicRoughnessTexture)
            #expect(image(m.emissiveTexture) == e.emissiveTexture)
            #expect(image(m.normalTexture) == e.normalTexture)
        }
    }

    /// What's uploaded: the imported mesh written as a `.bmesh` reads back unchanged, with
    /// the skeleton upstream made.
    @Test(arguments: names)
    func encodedMeshReadsBack(name: String) throws {
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf(name, extension: "glb"))
        let back = try BatchedMesh.decode(try imported.mesh.encode(animation: imported.animation))
        #expect(back.attributes == imported.mesh.attributes)
        #expect(back.batches == imported.mesh.batches)
        #expect(back.indexType == imported.mesh.indexType)
        #expect(back.indexData == imported.mesh.indexData)
        #expect(back.vertexData == imported.mesh.vertexData)
        #expect(back.aabbMin == imported.mesh.aabbMin)
        #expect(back.aabbMax == imported.mesh.aabbMax)
        let json = Data(try GoldenFixtures.gltf(name, extension: "anim.json"))
        if imported.animation.animations.isEmpty && imported.animation.jointNodes.isEmpty {
            #expect(back.animationData == nil)
        } else {
            let animation = try #require(try back.decodeAnimation())
            AnimationDataTests.check(animation, against: try JSONDecoder().decode(ExpectedAnimation.self, from: json))
            #expect(animation.vrmHumanBones == imported.animation.vrmHumanBones)
        }
    }

    @Test func emptyMeshIsNotWritten() {
        #expect(throws: BatchedMesh.EncodeError.noVertices) { try BatchedMesh().encode() }
    }

    @Test func vrmAvatarIsSkinnedAndTurnedRound() throws {
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf("meebit_09842_t_solid", extension: "glb"))
        #expect(imported.isVRM)
        #expect(imported.mesh.attribute(.joints) != nil)
        #expect(!imported.animation.jointNodes.isEmpty)
        let png = try #require(imported.images.first?.bytes)
        #expect(Array(png.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])
    }

    @Test func rejectsWhatIsNotGLB() {
        #expect(throws: GLTFImport.ImportError.self) { try GLTFImport.decodeGLB(Array("not a glb file".utf8)) }
        #expect(throws: GLTFImport.ImportError.self) { try GLTFImport.decodeGLB([]) }
    }
}
