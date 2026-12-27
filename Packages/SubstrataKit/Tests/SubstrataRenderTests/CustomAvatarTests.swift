import Foundation
import simd
import Testing
import SubstrataAssets
import SubstrataProtocol
import SubstrataTestFixtures
@testable import SubstrataRender

/// Someone's own VRM made ready to wear, as the desktop client's avatar settings do.
@Suite("Custom avatars")
struct CustomAvatarTests {
    static func meebit() throws -> CustomAvatar {
        try CustomAvatar.make(glb: try GoldenFixtures.gltf("meebit_09842_t_solid", extension: "glb"), fileName: "meebit 09842.vrm")
    }

    @Test func everyFileTheSettingsReferToIsOffered() throws {
        let avatar = try Self.meebit()
        let s = avatar.settings
        #expect(s.modelURL.hasPrefix("meebit_09842_vrm_"))
        #expect(s.modelURL.hasSuffix(".bmesh"))
        let mesh = try BatchedMesh.decode(try #require(avatar.files[s.modelURL]))
        #expect(mesh.vertexCount > 0)
        #expect(try mesh.decodeAnimation() != nil)
        let textures = s.materials.flatMap { [$0.colourTextureURL, $0.roughness.textureURL, $0.emissionTextureURL, $0.normalMapURL] }.filter { !$0.isEmpty }
        #expect(!textures.isEmpty)
        for url in textures + [s.modelURL] {
            #expect(avatar.files[url] != nil, "\(url) isn't offered")
        }
        // Named by content: the same file gives the same URLs.
        #expect(try Self.meebit().settings == s)
        #expect(avatar.isVRM)
    }

    @Test func materialsAsUpstreamWritesThem() throws {
        let avatar = try Self.meebit()
        let imported = try GLTFImport.decodeGLB(try GoldenFixtures.gltf("meebit_09842_t_solid", extension: "glb"))
        let used = Int(imported.mesh.batches.map(\.materialIndex).max()!) + 1
        #expect(avatar.settings.materials.count == used)
        for (m, source) in zip(avatar.settings.materials, imported.materials) {
            #expect(m.textureMatrix == SIMD4(1, 0, 0, -1))
            #expect(m.opacity.value == source.alpha)
            #expect(m.metallicFraction.value == source.metallic)
            #expect(m.roughness.value == source.roughness)
            #expect((m.flags & 16 != 0) == source.doubleSided)
            #expect(m.colourTextureURL.isEmpty == (source.colourTexture == nil))
        }
        let c = CustomAvatar.nonLinearSRGB(SIMD3(0, 1, 0.0031308))
        #expect(c.x == 0 && abs(c.y - 1) < 1e-6 && abs(c.z - 0.0031308 * 12.92) < 1e-6)
        #expect(abs(CustomAvatar.nonLinearSRGB(SIMD3(repeating: 0.214)).x - 0.5) < 0.001)
    }

    struct ExpectedPlacement: Decodable {
        var retargetedToeY: Float
        var footBottomHeight: Float
        var preObToWorld: [Float]
    }

    /// Stood where the desktop's avatar settings stand it (Tools/GoldenFixtures/dump_gltf.cpp):
    /// turned z-up, then down by the eye height and the height of the left toe once Idle is
    /// retargeted. Upstream's quarter turn leaves cos(π/2) as -4.4e-8 where ours has 0.
    @Test func standsWhereDesktopStandsIt() throws {
        let avatar = try Self.meebit()
        let json = Data(try GoldenFixtures.gltf("meebit_09842_t_solid", extension: "placement.json"))
        let expected = try JSONDecoder().decode(ExpectedPlacement.self, from: json)
        let f = avatar.settings.preObjectToWorldMatrix
        #expect(f.count == 16)
        for (i, (a, b)) in zip(f, expected.preObToWorld).enumerated() {
            #expect(abs(a - b) <= 1e-5 * max(1, abs(b)), "element \(i): \(a) vs \(b)")
        }

        let model = try AvatarModel(meshBytes: avatar.files[avatar.settings.modelURL]!, animations: AvatarModel.bundledAnimations())
        #expect(model.isSkinned)
    }

    @Test func scaleByTens() {
        var mesh = BatchedMesh()
        mesh.aabbMin = SIMD3(0, 0, 0)
        mesh.aabbMax = SIMD3(1, 170, 1)
        #expect(abs(CustomAvatar.scale(for: mesh) - 0.01) < 1e-6)
        mesh.aabbMax = SIMD3(0.3, 1.8, 0.3)
        #expect(CustomAvatar.scale(for: mesh) == 1)
        mesh.aabbMax = SIMD3(0.002, 0.001, 0.001)
        #expect(abs(CustomAvatar.scale(for: mesh) - 10) < 1e-4)
    }

    @Test func rejectsWhatIsNotGLB() {
        #expect(throws: GLTFImport.ImportError.self) { try CustomAvatar.make(glb: Array("nope".utf8), fileName: "x.vrm") }
    }
}
