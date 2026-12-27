import CryptoKit
import Foundation
import Testing
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream `BasisDecoder::decodeFromBuffer` (ETC output) produced from a fixture texture
/// (Tools/GoldenFixtures/build_basis.sh).
struct ExpectedTexture: Decodable {
    struct Level: Decodable { var offset: Int; var size: Int }
    var ok: Bool
    var width: Int?
    var height: Int?
    var depth: Int?
    var numFrames: Int?
    var numArrayImages: Int?
    var hasAlpha: Bool?
    var levels: [Level]?
    var frameSize: Int?
    var dataSize: Int?
    var dataSHA256: String?
}

private func sha256(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@Suite("Basis textures")
struct BasisTextureTests {
    static let names = GoldenFixtures.textureNames

    @Test("The fixture textures are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 6)
    }

    @Test("Transcodes each texture to ETC exactly as upstream", arguments: names)
    func matchesUpstream(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedTexture.self, from: Data(try GoldenFixtures.texture(name, extension: "json")))
        let bytes = try GoldenFixtures.texture(name)
        guard expected.ok else {
            #expect(throws: BasisTexture.DecodeError.self) { try BasisTexture.decode(bytes) }
            return
        }

        let texture = try BasisTexture.decode(bytes, target: .etc)
        #expect(texture.width == expected.width)
        #expect(texture.height == expected.height)
        #expect(texture.depth == expected.depth)
        #expect(texture.frameCount == expected.numFrames)
        #expect(texture.arrayImageCount == expected.numArrayImages)
        #expect(texture.hasAlpha == expected.hasAlpha)
        #expect(texture.format == (expected.hasAlpha == true ? .etc2RGBA : .etc1RGB))
        #expect(texture.levels.map(\.offset) == expected.levels?.map(\.offset))
        #expect(texture.levels.map(\.size) == expected.levels?.map(\.size))
        #expect(texture.frameSize == expected.frameSize)
        #expect(texture.data.count == expected.dataSize)
        #expect(sha256(texture.data) == expected.dataSHA256)
        if texture.frameCount > 1 {
            #expect((texture.frameDuration ?? 0) > 0)
        }
    }

    @Test("ASTC and RGBA have the sizes their block layouts need", arguments: names)
    func otherTargets(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedTexture.self, from: Data(try GoldenFixtures.texture(name, extension: "json")))
        guard expected.ok else { return }
        let bytes = try GoldenFixtures.texture(name)
        let etc = try BasisTexture.decode(bytes, target: .etc)

        let astc = try BasisTexture.decode(bytes, target: .astc)
        #expect(astc.format == .astc4x4RGBA)
        // Same blocks as ETC, at 16 bytes each.
        #expect(astc.data.count == etc.data.count / etc.format.bytesPerBlock * 16)

        let rgba = try BasisTexture.decode(bytes, target: .rgba8)
        var pixels = 0
        for level in 0..<rgba.levels.count {
            pixels += max(1, rgba.width >> level) * max(1, rgba.height >> level)
        }
        #expect(rgba.data.count == pixels * 4 * rgba.depth * rgba.frameCount)
        // Opaque textures come out opaque.
        if !rgba.hasAlpha {
            #expect(stride(from: 3, to: rgba.data.count, by: 4).allSatisfy { rgba.data[$0] == 255 })
        }
    }

    @Test("Garbage is rejected, not crashed on")
    func badInput() throws {
        let good = try GoldenFixtures.texture("Fencing_Iron")
        #expect(throws: BasisTexture.DecodeError.self) { try BasisTexture.decode([]) }
        #expect(throws: BasisTexture.DecodeError.self) { try BasisTexture.decode(Array(repeating: 0x42, count: 100)) }
        for length in stride(from: 0, to: good.count, by: 97) {
            #expect(throws: BasisTexture.DecodeError.self) { try BasisTexture.decode(Array(good[0..<length])) }
        }
    }

    @Test("A picture kept to a smaller size is its own smaller levels")
    func limitedToASide() throws {
        // An ordinary picture (one frame, no array) with a few levels.
        var found: GPUTexture?
        for name in Self.names {
            guard let bytes = try? GoldenFixtures.texture(name),
                  let texture = try? BasisTexture.decode(bytes, target: .rgba8) else { continue }
            if texture.frameCount <= 1, texture.arrayImageCount == 0, texture.depth <= 1, texture.levels.count >= 3 {
                found = texture
                break
            }
        }
        let whole = try #require(found)
        let side = max(whole.width, whole.height)
        // Small enough already, or nothing to limit to.
        #expect(whole.limited(toSide: side) == whole)
        #expect(whole.limited(toSide: 0) == whole)

        let quarter = whole.limited(toSide: side / 4)
        #expect(quarter.width == max(1, whole.width >> 2))
        #expect(quarter.height == max(1, whole.height >> 2))
        #expect(quarter.levels.count == whole.levels.count - 2)
        #expect(quarter.levels.first?.offset == 0)
        #expect(quarter.levels.map(\.size) == Array(whole.levels.dropFirst(2).map(\.size)))
        #expect(quarter.data == Array(whole.data[whole.levels[2].offset...]))
        #expect(quarter.frameSize == quarter.data.count)
        #expect(quarter.levels[0].size == quarter.width * quarter.height * 4)
        // Never below the smallest level there is.
        let least = whole.limited(toSide: 1)
        #expect(least.levels.count == 1)
        #expect(least.width == max(1, whole.width >> (whole.levels.count - 1)))
    }

    @Test("Mip level counts and block counts follow upstream")
    func levelMaths() {
        #expect(BasisTexture.mipLevelCount(width: 1, height: 1) == 1)
        #expect(BasisTexture.mipLevelCount(width: 256, height: 286) == 9)
        #expect(BasisTexture.mipLevelCount(width: 1024, height: 1024) == 11)
        #expect(BasisTexture.blockCount(width: 256, height: 286, level: 0) == 64 * 72)
        #expect(BasisTexture.blockCount(width: 256, height: 286, level: 8) == 1)
        #expect(BasisTexture.blockCount(width: 5, height: 1, level: 0) == 2)
    }
}

/// Upstream's own test cases (shared/WorldObject.cpp and WorldMaterial.cpp `test()`).
@Suite("Asset URLs")
struct AssetURLTests {
    @Test func optimisedMeshURLs() {
        func url(_ base: String, _ min: Int, _ level: Int, _ opt: Bool, _ version: Int) -> String {
            AssetURLs.optimisedMeshURL(base: base, minLODLevel: min, lodLevel: level, optimised: opt, optimisedVersion: version)
        }
        #expect(url("something_5345345435", 0, 0, false, 1) == "something_5345345435.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 0, false, 1) == "something_5345345435.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 1, false, 1) == "something_5345345435_lod1.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 2, false, 1) == "something_5345345435_lod2.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 2, true, 1) == "something_5345345435_lod2_opt1.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 2, true, 123) == "something_5345345435_lod2_opt123.bmesh")
        #expect(url("something_5345345435.bmesh", 0, 0, true, 123) == "something_5345345435_opt123.bmesh")
        #expect(url("something_5345345435", -1, -1, false, 1) == "something_5345345435.bmesh")
        #expect(url("something_5345345435.bmesh", -1, -1, false, 1) == "something_5345345435.bmesh")
        #expect(url("something_5345345435", -1, 0, false, 1) == "something_5345345435_lod0.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 0, false, 1) == "something_5345345435_lod0.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 1, false, 1) == "something_5345345435_lod1.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 2, false, 1) == "something_5345345435_lod2.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 2, true, 1) == "something_5345345435_lod2_opt1.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 2, true, 123) == "something_5345345435_lod2_opt123.bmesh")
        #expect(url("something_5345345435.bmesh", -1, 0, true, 123) == "something_5345345435_lod0_opt123.bmesh")
        for version in [0, 1, 9, 10, 11, 99, 100] {
            #expect(url("something_5345345435.bmesh", 0, 0, true, version) == "something_5345345435_opt\(version).bmesh")
        }
    }

    @Test func modelURLs() {
        func url(_ min: Int, _ level: Int, _ opt: Bool, _ version: Int) -> String {
            AssetURLs.modelURL(base: "base", minLODLevel: min, lodLevel: level, optimised: opt, optimisedVersion: version)
        }
        #expect(url(0, 0, false, 1) == "base")
        #expect(url(0, 1, false, 1) == "base_lod1.bmesh")
        #expect(url(0, 2, false, 1) == "base_lod2.bmesh")
        #expect(url(0, 0, true, 7) == "base_opt7.bmesh")
        #expect(url(0, 0, true, 89) == "base_opt89.bmesh")
        #expect(url(0, 1, true, 89) == "base_lod1_opt89.bmesh")
        #expect(url(0, 2, true, 89) == "base_lod2_opt89.bmesh")
        #expect(url(-1, -1, false, 1) == "base")
        #expect(url(-1, 0, false, 1) == "base_lod0.bmesh")
        #expect(url(-1, 1, false, 1) == "base_lod1.bmesh")
        #expect(url(-1, 2, false, 1) == "base_lod2.bmesh")
        #expect(url(-1, -1, true, 7) == "base_opt7.bmesh")
        #expect(url(-1, 0, true, 7) == "base_lod0_opt7.bmesh")
        #expect(url(-1, 0, true, 89) == "base_lod0_opt89.bmesh")
        #expect(url(-1, 1, true, 89) == "base_lod1_opt89.bmesh")
        #expect(url(-1, 2, true, 89) == "base_lod2_opt89.bmesh")
        // Voxels and web URLs are never rewritten.
        #expect(AssetURLs.modelURL(base: "vox_1.subvox", minLODLevel: 0, lodLevel: 2, optimised: true, optimisedVersion: 4) == "vox_1.subvox")
        #expect(AssetURLs.modelURL(base: "https://x.org/a.glb", minLODLevel: 0, lodLevel: 1, optimised: true, optimisedVersion: 4) == "https://x.org/a.glb")
    }

    @Test func lodLevelOfModelURLs() {
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435.bmesh") == -1)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod0.bmesh") == 0)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod0_opt1.bmesh") == 0)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_opt1.bmesh") == -1)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod1.bmesh") == 1)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod2.bmesh") == 2)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod2_opt1.bmesh") == 2)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435_lod2_opt123.bmesh") == 2)
        #expect(AssetURLs.lodLevel(ofModelURL: "something_5345345435") == -1)
        #expect(AssetURLs.lodLevel(ofModelURL: "something") == -1)
        #expect(AssetURLs.lodLevel(ofModelURL: "") == -1)
    }

    @Test func textureURLs() {
        func url(_ level: Int, alpha: Bool = false, basis: Bool, min: Int = 0, base: String = "sometex.png") -> String {
            AssetURLs.textureURL(base: base, minLODLevel: min, lodLevel: level, hasAlpha: alpha, basis: basis)
        }
        #expect(url(0, basis: false) == "sometex.png")
        #expect(url(-1, basis: false) == "sometex.png")
        #expect(url(1, basis: false) == "sometex_lod1.jpg")
        #expect(url(2, basis: false) == "sometex_lod2.jpg")
        #expect(url(1, alpha: true, basis: false) == "sometex_lod1.png")
        #expect(url(2, alpha: true, basis: false) == "sometex_lod2.png")

        #expect(url(0, basis: true) == "sometex.basis")
        #expect(url(-1, basis: true) == "sometex.basis")
        #expect(url(1, basis: true) == "sometex_lod1.basis")
        #expect(url(2, basis: true) == "sometex_lod2.basis")
        #expect(url(1, alpha: true, basis: true) == "sometex_lod1.basis")

        // MIN_LOD_LEVEL_IS_NEGATIVE_1: level 0 is a LOD level of its own.
        #expect(url(-1, basis: false, min: -1) == "sometex.png")
        #expect(url(0, basis: false, min: -1) == "sometex_lod0.jpg")
        #expect(url(0, basis: true, min: -1) == "sometex_lod0.basis")

        #expect(url(1, basis: true, base: "anim_5.gif") == "anim_5_lod1.basis")
        #expect(url(1, basis: false, base: "anim_5.gif") == "anim_5_lod1.gif")
        #expect(url(2, basis: true, base: "clip_1.mp4") == "clip_1.mp4")
    }
}
