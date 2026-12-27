import COpenEXR

/// OpenEXR images. Substrata's lightmapper bot uploads lightmaps as 32-bit float RGB EXR with
/// DWAB compression (upstream `LightMapperBot.cpp`), which ImageIO can't read, so EXR is decoded
/// with OpenEXRCore, the reference C library upstream also uses (through OpenEXR).
public struct EXRImage: Sendable, Equatable {
    /// OpenEXR's compression ids (`exr_compression_t`).
    public enum CompressionMethod: Int32, Sendable {
        case none = 0, rle, zips, zip, piz, pxr24, b44, b44a, dwaa, dwab, htj2k256, htj2k32, zstd
    }

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "exr: \(why)"
            }
        }
    }

    public var width: Int
    public var height: Int
    public var hasAlpha: Bool
    public var compression: CompressionMethod?
    /// Width × height × 4 floats, top row first. R, G and B come from channels of those names
    /// (or from Y, for a greyscale image), and A from `A`, or 1 when there is none.
    public var rgba: [Float]

    /// Upstream's limit on texture size.
    static let maxPixels = 1 << 27

    public static func isEXR(_ bytes: [UInt8]) -> Bool { bytes.starts(with: [0x76, 0x2f, 0x31, 0x01]) }

    public static func decode(_ bytes: [UInt8]) throws -> EXRImage {
        guard isEXR(bytes) else { throw DecodeError.invalid("not an EXR file") }
        var pixels: UnsafeMutablePointer<Float>?
        var width: Int32 = 0, height: Int32 = 0, alpha: Int32 = 0, compression: Int32 = 0
        let messageSize = 256
        var message = [CChar](repeating: 0, count: messageSize)
        let result = bytes.withUnsafeBufferPointer { src in
            substrata_exr_decode(src.baseAddress, src.count, maxPixels, &pixels, &width, &height,
                                 &alpha, &compression, &message, messageSize)
        }
        defer { substrata_exr_free(pixels) }
        guard result == 0, let pixels else {
            let text = String(decoding: message.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            throw DecodeError.invalid(text.isEmpty ? "could not decode" : text)
        }
        let count = Int(width) * Int(height) * 4
        return EXRImage(width: Int(width), height: Int(height), hasAlpha: alpha != 0,
                        compression: CompressionMethod(rawValue: compression),
                        rgba: Array(UnsafeBufferPointer(start: pixels, count: count)))
    }
}

extension EXRImage {
    /// The image as one level of half float RGBA, for the GPU. Lightmaps are light levels, so
    /// negative and non-finite values (which a lossy DWA decode can produce) become zero.
    public func gpuTexture() -> GPUTexture {
        var data = [UInt8](repeating: 0, count: width * height * 8)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt16.self)
            for i in 0..<(width * height * 4) {
                let v = rgba[i]
                out[i] = HalfFloat.bits(from: v.isFinite ? max(v, 0) : 0).littleEndian
            }
        }
        return GPUTexture(format: .rgba16Float, width: width, height: height, depth: 1, arrayImageCount: 0,
                          frameCount: 1, frameDuration: nil, hasAlpha: hasAlpha,
                          levels: [GPUTexture.Level(offset: 0, size: data.count)], frameSize: data.count, data: data)
    }
}
