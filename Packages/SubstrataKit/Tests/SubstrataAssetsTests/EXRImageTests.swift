import Foundation
import Testing
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What the reference OpenEXR library decoded from a fixture (Tools/GoldenFixtures/make_exr.py).
struct ExpectedEXR: Decodable {
    var width: Int
    var height: Int
    var compression: Int32
    var hasAlpha: Bool
    var mean: [Float]
    /// x, y, then RGBA.
    var samples: [[Float]]
}

/// DWA decoding can differ from other builds in the last bit or two of a half.
private func close(_ a: Float, _ b: Float, relative: Float) -> Bool {
    abs(a - b) <= relative * max(abs(b), 1e-3)
}

@Suite("EXR images")
struct EXRImageTests {
    static let names = GoldenFixtures.exrNames

    @Test("The fixture images are in the bundle")
    func fixturesPresent() {
        #expect(Self.names.count == 9)
    }

    @Test("Decodes each file as OpenEXR does", arguments: names)
    func decodes(name: String) throws {
        let expected = try JSONDecoder().decode(ExpectedEXR.self, from: Data(try GoldenFixtures.exr(name, extension: "json")))
        let image = try EXRImage.decode(try GoldenFixtures.exr(name))
        #expect(image.width == expected.width && image.height == expected.height)
        #expect(image.compression?.rawValue == expected.compression)
        #expect(image.hasAlpha == expected.hasAlpha)
        #expect(image.rgba.count == expected.width * expected.height * 4)
        for sample in expected.samples {
            let x = Int(sample[0]), y = Int(sample[1])
            for k in 0..<4 {
                let got = image.rgba[(y * image.width + x) * 4 + k]
                #expect(close(got, sample[2 + k], relative: 0.005), "\(name) (\(x), \(y)) channel \(k): \(got) vs \(sample[2 + k])")
            }
        }
        for k in 0..<4 {
            var sum: Double = 0
            for i in 0..<(image.width * image.height) { sum += Double(image.rgba[i * 4 + k]) }
            let mean = Float(sum / Double(image.width * image.height))
            #expect(close(mean, expected.mean[k], relative: 0.001), "\(name) mean \(k): \(mean) vs \(expected.mean[k])")
        }
    }

    @Test func realLightmapIsDWAB() throws {
        let image = try EXRImage.decode(try GoldenFixtures.exr("ob_163088_lightmap"))
        #expect(image.compression == .dwab)
        #expect(image.rgba[0] > 0.29 && image.rgba[0] < 0.31)
    }

    @Test func badFilesAreRejected() throws {
        #expect(throws: EXRImage.DecodeError.self) { try EXRImage.decode([]) }
        #expect(throws: EXRImage.DecodeError.self) { try EXRImage.decode([0x76, 0x2f, 0x31, 0x01] + Array(repeating: 0x42, count: 200)) }
        let lightmap = try GoldenFixtures.exr("lightmap_dwab")
        #expect(throws: EXRImage.DecodeError.self) { try EXRImage.decode(Array(lightmap.prefix(lightmap.count / 2))) }
        #expect(throws: EXRImage.DecodeError.self) { try EXRImage.decode(Array(lightmap.prefix(300))) }
    }
}
