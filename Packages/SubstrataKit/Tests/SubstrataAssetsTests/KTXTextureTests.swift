import CryptoKit
import Foundation
import Testing
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream `KTXDecoder` decoded from a fixture (Tools/GoldenFixtures/build_ktx.sh).
struct ExpectedKTX: Decodable {
    struct Level: Decodable { var offset: Int; var size: Int }
    var ok: Bool
    var error: String?
    var format: String?
    var width: Int?
    var height: Int?
    var frameCount: Int?
    var frameDuration: Double?
    var frameSize: Int?
    var dataSize: Int?
    var levels: [Level]?
    var dataSHA256: String?
}

private func sha256(_ bytes: [UInt8]) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

@Suite("KTX textures")
struct KTXTextureTests {
    static let names = GoldenFixtures.ktxNames

    static let formats: [String: GPUTexture.Format] = [
        "bc1RGB": .bc1RGB, "bc1RGBsRGB": .bc1RGBsRGB, "bc3RGBA": .bc3RGBA, "bc3RGBAsRGB": .bc3RGBAsRGB, "bc6h": .bc6hRGBUFloat,
    ]

    @Test("The fixture textures are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 16)
    }

    @Test("Decodes each file exactly as upstream", arguments: names)
    func matchesUpstream(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedKTX.self, from: Data(try GoldenFixtures.ktx(name, extension: "json")))
        let bytes = try GoldenFixtures.ktx(name, extension: name.hasSuffix("_v2") ? "ktx2" : "ktx")
        // Upstream picks the decoder by extension; `decode` picks it by the file's identifier.
        let isKTX2 = name.hasSuffix("_v2")
        let decode = { try (isKTX2 ? KTXTexture.decodeKTX2(bytes) : KTXTexture.decodeKTX1(bytes)) }
        guard expected.ok else {
            #expect(throws: KTXTexture.DecodeError.self, "upstream: \(expected.error ?? "")") { try decode() }
            return
        }
        let texture = try decode()
        #expect(try KTXTexture.decode(bytes) == texture)
        #expect(texture.format == Self.formats[expected.format ?? ""])
        #expect(texture.width == expected.width)
        #expect(texture.height == expected.height)
        #expect(texture.frameCount == expected.frameCount)
        if texture.frameCount > 1 {
            #expect(abs((texture.frameDuration ?? 0) - (expected.frameDuration ?? -1)) < 1e-9)
        } else {
            #expect(texture.frameDuration == nil)
        }
        #expect(texture.levels.map(\.offset) == expected.levels?.map(\.offset))
        #expect(texture.levels.map(\.size) == expected.levels?.map(\.size))
        #expect(texture.frameSize == expected.frameSize)
        #expect(texture.data.count == expected.dataSize)
        #expect(sha256(texture.data) == expected.dataSHA256)
    }

    @Test func truncatedFilesAreRejected() throws {
        for (name, ext) in [("lightmap_BC6H_with_mipmaps", "ktx"), ("anim_bc1_zstd_mips_v2", "ktx2"), ("anim_bc1_raw_mips_v2", "ktx2")] {
            let good = try GoldenFixtures.ktx(name, extension: ext)
            for length in stride(from: 0, to: good.count, by: max(1, good.count / 300)) {
                #expect(throws: KTXTexture.DecodeError.self) { try KTXTexture.decode(Array(good[0..<length])) }
            }
        }
    }
}

#if canImport(ImageIO)
@Suite("Image textures")
struct ImageTextureTests {
    @Test func decodesCommonFormats() throws {
        let jpg = try ImageTexture.decode(try GoldenFixtures.image("checker.jpg"))
        #expect(jpg.width == 512 && jpg.height == 512 && !jpg.hasAlpha && jpg.frameCount == 1)
        let png = try ImageTexture.decode(try GoldenFixtures.image("arrow.png"))
        #expect(png.width == 256 && png.height == 256 && png.hasAlpha)
        let gif = try ImageTexture.decode(try GoldenFixtures.image("porsche.gif"))
        #expect(gif.width == 320 && gif.height == 200 && gif.frameCount >= 1)
    }

    @Test func exrGoesToTheEXRDecoder() throws {
        let info = try ImageTexture.decode(try GoldenFixtures.exr("ob_163088_lightmap"))
        #expect(info.width == 64 && info.height == 64 && info.frameCount == 1 && !info.hasAlpha)
    }

    @Test func badImagesAreRejected() throws {
        #expect(throws: ImageTexture.DecodeError.self) { try ImageTexture.decode([]) }
        #expect(throws: ImageTexture.DecodeError.self) { try ImageTexture.decode(Array(repeating: 0x42, count: 200)) }
        let png = try GoldenFixtures.image("arrow.png")
        #expect(throws: ImageTexture.DecodeError.self) { try ImageTexture.decode(Array(png.prefix(png.count / 2))) }
    }
}
#endif
