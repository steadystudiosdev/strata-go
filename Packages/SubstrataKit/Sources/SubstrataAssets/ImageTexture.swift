#if canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO

/// jpg, png, gif and exr textures: what servers send for textures with no Basis version and for
/// textures hosted on other sites, and EXR lightmaps. Decoded with ImageIO, the system's image decoder, rather
/// than a port of upstream's libjpeg and libpng code. EXR goes to `EXRImage`.
public enum ImageTexture {
    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "image: \(why)"
            }
        }
    }

    public struct Info: Sendable, Equatable {
        public var width: Int
        public var height: Int
        /// More than 1 for an animated gif.
        public var frameCount: Int
        public var hasAlpha: Bool
    }

    /// Upstream's limit on texture size.
    static let maxPixels = 1 << 27

    /// Decodes the first frame fully, so a broken file throws here rather than later.
    public static func decode(_ bytes: [UInt8]) throws -> Info {
        // ImageIO can't read DWA-compressed EXR, which lightmaps use, so all EXR goes to EXRImage.
        if EXRImage.isEXR(bytes) {
            let image = try EXRImage.decode(bytes)
            return Info(width: image.width, height: image.height, frameCount: 1, hasAlpha: image.hasAlpha)
        }
        guard !bytes.isEmpty,
              let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil) else {
            throw DecodeError.invalid("not an image")
        }
        let frames = CGImageSourceGetCount(source)
        guard frames > 0 else { throw DecodeError.invalid("no images in file") }
        guard CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw DecodeError.invalid("incomplete or damaged image")
        }
        // Check the size before decoding, so a huge image can't exhaust memory.
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
           w * h > maxPixels {
            throw DecodeError.invalid("too many pixels: \(w) x \(h)")
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options) else {
            throw DecodeError.invalid("could not decode the image")
        }
        guard image.width > 0, image.height > 0, image.width * image.height <= maxPixels else {
            throw DecodeError.invalid("bad size: \(image.width) x \(image.height)")
        }
        let alpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: alpha = false
        default: alpha = true
        }
        return Info(width: image.width, height: image.height, frameCount: frames, hasAlpha: alpha)
    }

    /// The first frame of a jpg, png or gif, made smaller if need be so that its longer side
    /// is at most `maxPixelSize`. For the ground's detail textures, which servers send much
    /// larger than a phone needs.
    public static func image(_ bytes: [UInt8], maxPixelSize: Int) throws -> CGImage {
        guard !bytes.isEmpty, let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { throw DecodeError.invalid("not an image") }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
                       kCGImageSourceCreateThumbnailWithTransform: false,
                       kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options), image.width > 0, image.height > 0 else {
            throw DecodeError.invalid("could not decode the image")
        }
        return image
    }

    /// The same as RGBA8 pixels, top row first.
    public static func rgba8(_ bytes: [UInt8], maxPixelSize: Int) throws -> (width: Int, height: Int, pixels: [UInt8]) {
        let image = try image(bytes, maxPixelSize: maxPixelSize)
        let width = image.width, height = image.height
        // An RGB picture is read in its own colour space, so its values stay as stored. A grey
        // one (the main world's tree mask, since December) has to be turned into RGB: a grey
        // context has fewer bytes to a pixel, and read four at a time only the left part of
        // each row held any picture, the rest black.
        let own = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        let space = own ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw DecodeError.invalid("could not read the image's pixels") }
        return (width, height, pixels)
    }
}
#endif
