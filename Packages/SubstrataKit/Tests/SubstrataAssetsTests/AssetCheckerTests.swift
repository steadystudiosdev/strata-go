import Foundation
import Testing
import SubstrataTestFixtures
import SubstrataProtocol
import SubstrataNet
@testable import SubstrataAssets

@Suite("Object dependencies")
struct ObjectDependencyTests {
    static let server = ObjectDependencies.Options(basisTextures: true, optimisedMeshes: true, optimisedMeshVersion: 4)

    func object() -> WorldObject {
        var ob = WorldObject(uid: UID(7))
        ob.modelURL = "chair_123.glb"
        ob.maxModelLODLevel = 2
        ob.lightmapURL = "lightmap_9.ktx2"
        var m = WorldMaterial()
        m.colourTextureURL = "wood_5.jpg"
        m.normalMapURL = "wood_normal_6.png"
        m.roughness.textureURL = "wood_rough_7.png"
        var glass = WorldMaterial()
        glass.colourTextureURL = "wood_5.jpg" // Repeats are dropped.
        ob.materials = [m, glass]
        ob.audioSourceURL = "creak_8.mp3"
        return ob
    }

    @Test func urlsAtEachLevelFollowUpstream() {
        let ob = object()
        #expect(ObjectDependencies.urls(for: ob, lodLevel: 0, options: Self.server) == [
            "chair_123_opt4.bmesh", "lightmap_9.ktx2", "wood_5.basis", "wood_normal_6.basis",
            "wood_rough_7.basis", "creak_8.mp3",
        ])
        #expect(ObjectDependencies.urls(for: ob, lodLevel: 2, options: Self.server) == [
            "chair_123_lod2_opt4.bmesh", "lightmap_9_lod2.ktx2", "wood_5_lod2.basis", "wood_normal_6_lod2.basis",
            "wood_rough_7_lod2.basis", "creak_8.mp3",
        ])
        // Level -1 is clamped to the object's minimum of 0.
        #expect(ObjectDependencies.urls(for: ob, lodLevel: -1, options: Self.server).first == "chair_123_opt4.bmesh")
    }

    @Test func oldServersGetOriginalFiles() {
        let options = ObjectDependencies.Options(basisTextures: false, optimisedMeshes: false, optimisedMeshVersion: -1, includeLightmaps: false)
        #expect(ObjectDependencies.urls(for: object(), lodLevel: 1, options: options) == [
            "chair_123_lod1.bmesh", "wood_5_lod1.jpg", "wood_normal_6_lod1.jpg", "wood_rough_7_lod1.jpg", "creak_8.mp3",
        ])
    }

    @Test func modelLevelIsCappedByTheObject() {
        var ob = object()
        ob.maxModelLODLevel = 1
        #expect(ObjectDependencies.urls(for: ob, lodLevel: 2, options: Self.server).first == "chair_123_lod1_opt4.bmesh")
        ob.flags |= 1 << 13 // MIN_MODEL_LOD_LEVEL_IS_NEGATIVE_1
        #expect(ObjectDependencies.urls(for: ob, lodLevel: -1, options: Self.server).first == "chair_123_opt4.bmesh")
        #expect(ObjectDependencies.urls(for: ob, lodLevel: 0, options: Self.server).first == "chair_123_lod0_opt4.bmesh")
    }

    @Test func lodLevelFromDistance() {
        var ob = WorldObject(uid: UID(1))
        ob.boundsMin = SIMD3(-0.5, -0.5, 0)
        ob.boundsMax = SIMD3(0.5, 0.5, 1) // A 1 m cube centred at (0, 0, 0.5).
        func level(_ d: Double) -> Int {
            ObjectDependencies.lodLevel(of: ob, cameraPosition: SIMD3(d, 0, 0.5))
        }
        #expect(level(2) == -1)  // 1/2 > 0.4
        #expect(level(5) == 0)   // 0.2
        #expect(level(10) == 1)  // 0.1
        #expect(level(50) == 2)  // 0.02
        ob.scale = SIMD3(repeating: 10)
        #expect(ObjectDependencies.lodLevel(of: ob, cameraPosition: SIMD3(50, 0, 5)) == 0)
    }

    @Test func kindsByExtension() {
        #expect(ResourceKind(url: "a_1.bmesh") == .mesh)
        #expect(ResourceKind(url: "a_1_lod2.basis") == .basisTexture)
        #expect(ResourceKind(url: "lightmap_9.KTX2") == .ktxTexture)
        #expect(ResourceKind(url: "a.jpg") == .imageTexture)
        #expect(ResourceKind(url: "lightmap_7.exr") == .imageTexture)
        #expect(ResourceKind(url: "a.tga") == .other)
        #expect(ResourceKind(url: "a.glb") == .otherModel)
        #expect(ResourceKind(url: "a.mp3") == .audio)
        #expect(ResourceKind(url: "a.mp4") == .video)
        #expect(ResourceKind(url: "noextension") == .other)
    }

    @Test func fileExtensions() {
        #expect(AssetChecker.fileExtension("lightmap_7.EXR") == "exr")
        #expect(AssetChecker.fileExtension("https://example.com/a.b/c") == "")
        #expect(AssetChecker.fileExtension("noextension") == "")
    }

    @Test func lightmapURLs() {
        #expect(AssetURLs.lightmapURL(base: "lm_1.ktx2", lodLevel: -1) == "lm_1.ktx2")
        #expect(AssetURLs.lightmapURL(base: "lm_1.ktx2", lodLevel: 0) == "lm_1.ktx2")
        #expect(AssetURLs.lightmapURL(base: "lm_1.ktx2", lodLevel: 1) == "lm_1_lod1.ktx2")
        #expect(AssetURLs.lightmapURL(base: "lm_1.ktx2", lodLevel: 2) == "lm_1_lod2.ktx2")
    }
}

@Suite("Asset checker")
struct AssetCheckerTests {
    @Test func tallies() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "substrata-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mesh = try GoldenFixtures.mesh("Cube_obj_11907297875084081315")
        let texture = try GoldenFixtures.texture("Fencing_Iron")
        let lightmap = try GoldenFixtures.ktx("lightmap_BC6H_no_mipmap_v2", extension: "ktx2")
        let server = try FakeResourceServer(files: [
            "cube_1.bmesh": mesh,
            "fence_2.basis": texture,
            "broken_3.bmesh": [1, 2, 3, 4],
            "lightmap_4.ktx2": lightmap,
        ])
        let loader = ResourceLoader(cache: ResourceCache(directory: dir)) {
            ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in server })
        }
        let checker = AssetChecker(loader: loader)

        await checker.check(["cube_1.bmesh", "fence_2.basis", "broken_3.bmesh", "lightmap_4.ktx2", "gone_5.basis", "song_6.mp3"])
        await checker.check(["cube_1.bmesh"]) // Seen already.
        await checker.waitUntilIdle()
        let report = await checker.report

        #expect(report.tallies[.mesh] == AssetChecker.Tally(requested: 2, loaded: 1, failed: 1, bytes: mesh.count + 4, extensions: ["bmesh": 2]))
        #expect(report.tallies[.basisTexture] == AssetChecker.Tally(requested: 2, loaded: 1, missing: 1, bytes: texture.count, extensions: ["basis": 2]))
        #expect(report.tallies[.ktxTexture] == AssetChecker.Tally(requested: 1, loaded: 1, bytes: lightmap.count, extensions: ["ktx2": 1]))
        #expect(report.tallies[.audio] == AssetChecker.Tally(requested: 1, skipped: 1, extensions: ["mp3": 1]))
        #expect(report.failures.map(\.url) == ["broken_3.bmesh"])
        #expect(report.total.requested == report.total.finished)
        #expect(report.isIdle)
        #expect(server.requests.flatMap { $0 }.count == 5)

        // Voxel groups come with the object, so nothing is downloaded.
        let voxels = try GoldenFixtures.voxels("ob_153529_voxeldata")
        await checker.checkVoxelGroup(id: "voxels 1", compressed: voxels, lodLevel: 2)
        await checker.checkVoxelGroup(id: "voxels 1", compressed: voxels, lodLevel: 2) // Seen already.
        await checker.checkVoxelGroup(id: "voxels 2", compressed: [1, 2, 3], lodLevel: 0)
        let after = await checker.report
        #expect(after.tallies[.voxels] == AssetChecker.Tally(requested: 2, loaded: 1, failed: 1, bytes: voxels.count + 3))
        #expect(after.failures.map(\.url) == ["broken_3.bmesh", "voxels 2"])
        #expect(server.requests.flatMap { $0 }.count == 5)
    }
}
