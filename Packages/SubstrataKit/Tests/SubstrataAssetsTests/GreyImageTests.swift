#if canImport(ImageIO)
import Testing
@testable import SubstrataAssets

@Suite("Grey images")
struct GreyImageTests {
    /// 8 x 2, white but for a black pixel at (1, 0) and one at (6, 1): one bit a pixel, as
    /// the main world's tree mask is stored.
    static let oneBitGrey: [UInt8] = [
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 8, 0, 0, 0, 2, 1, 0, 0, 0, 0, 77, 239, 160, 64,
        0, 0, 0, 12, 73, 68, 65, 84, 120, 156, 99, 216, 207, 240, 23, 0, 3, 62, 1, 189, 103, 88, 234, 161,
        0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
    ]
    /// The same at eight bits a pixel.
    static let eightBitGrey: [UInt8] = [
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 8, 0, 0, 0, 2, 8, 0, 0, 0, 0, 64, 255, 194, 49,
        0, 0, 0, 24, 73, 68, 65, 84, 120, 156, 5, 193, 1, 1, 0, 0, 8, 195, 32, 102, 255, 206, 23, 90, 3, 103, 144, 7, 39, 33, 3, 3,
        125, 98, 254, 32, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
    ]

    /// Every pixel of a grey picture arrives, in every colour. Only the left of each row did,
    /// so no tree grew in the eastern half of the main world.
    @Test(arguments: [oneBitGrey, eightBitGrey])
    func greyPicturesFillEveryPixel(png: [UInt8]) throws {
        let image = try ImageTexture.rgba8(png, maxPixelSize: 2048)
        #expect(image.width == 8 && image.height == 2)
        var expected = [UInt8](repeating: 255, count: 16)
        expected[1] = 0
        expected[8 + 6] = 0
        for channel in 0..<3 {
            let values = stride(from: channel, to: image.pixels.count, by: 4).map { image.pixels[$0] }
            #expect(values == expected, "channel \(channel)")
        }
    }
}
#endif
