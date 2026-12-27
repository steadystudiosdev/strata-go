import CZstd

/// KTX and KTX2 textures (upstream glare-core `KTXDecoder`). Servers bake lightmaps as BC6H
/// KTX2 files, and some animated textures are BC1 or BC3 KTX2. The blocks are passed through
/// as they are: no transcoding.
///
/// BC formats need a GPU that reads them (`MTLDevice.supportsBCTextureCompression`). Upstream
/// skips lightmaps on GPUs without BC6H, and so should the renderer.
public enum KTXTexture {
    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "ktx: \(why)"
            }
        }
    }

    static let ktx1ID: [UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x31, 0x31, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
    static let ktx2ID: [UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]

    // OpenGL internal formats (KTX 1).
    static let glCompressedRGBS3TCDXT1: UInt32 = 0x83F0
    static let glCompressedRGBAS3TCDXT5: UInt32 = 0x83F3
    static let glCompressedSRGBS3TCDXT1: UInt32 = 0x8C4C
    static let glCompressedSRGBAlphaS3TCDXT5: UInt32 = 0x8C4F
    static let glCompressedRGBBPTCUnsignedFloat: UInt32 = 0x8E8F
    // Vulkan formats (KTX 2).
    static let vkBC1RGBUnorm: UInt32 = 131
    static let vkBC3Unorm: UInt32 = 137
    static let vkBC6HUFloat: UInt32 = 143

    /// Decodes a KTX 2 file if it starts with the KTX 2 identifier, otherwise a KTX 1 file.
    public static func decode(_ bytes: [UInt8]) throws -> GPUTexture {
        if bytes.starts(with: ktx2ID) { return try decodeKTX2(bytes) }
        return try decodeKTX1(bytes)
    }

    /// Upstream `KTXDecoder::decodeFromBuffer`.
    public static func decodeKTX1(_ bytes: [UInt8]) throws -> GPUTexture {
        var r = Reader(bytes)
        guard try r.read(12) == ktx1ID else { throw DecodeError.invalid("Invalid file id") }
        let swap: Bool
        switch try r.uint32() {
        case 0x0403_0201: swap = false
        case 0x0102_0304: swap = true
        default: throw DecodeError.invalid("invalid endianness value.")
        }
        func u32() throws -> UInt32 { swap ? (try r.uint32()).byteSwapped : try r.uint32() }

        _ = try u32() // glType
        _ = try u32() // glTypeSize
        _ = try u32() // glFormat
        let glInternalFormat = try u32()
        _ = try u32() // glBaseInternalFormat
        let width = Int(try u32()), height = Int(try u32())
        let depth = try u32(), arrayElements = try u32(), faces = try u32()
        let mipLevels = Int(try u32())
        let keyValueBytes = Int(try u32())

        guard arrayElements == 0 else { throw DecodeError.invalid("numberOfArrayElements > 0 not supported.") }
        guard depth <= 1 else { throw DecodeError.invalid("pixelDepth > 1 not supported.") }
        guard faces == 1 else { throw DecodeError.invalid("numberOfFaces != 1 not supported.") }
        try checkSize(width: width, height: height)
        try r.skip(keyValueBytes)

        let levelCount = max(1, mipLevels)
        guard levelCount <= 32, levelCount <= BasisTexture.mipLevelCount(width: width, height: height) else {
            throw DecodeError.invalid("Too many mipmap levels.")
        }

        let format: GPUTexture.Format
        switch glInternalFormat {
        case glCompressedRGBS3TCDXT1: format = .bc1RGB
        case glCompressedRGBAS3TCDXT5: format = .bc3RGBA
        case glCompressedSRGBS3TCDXT1: format = .bc1RGBsRGB
        case glCompressedSRGBAlphaS3TCDXT5: format = .bc3RGBAsRGB
        case glCompressedRGBBPTCUnsignedFloat: format = .bc6hRGBUFloat
        default: throw DecodeError.invalid("unhandled glInternalFormat: \(glInternalFormat)")
        }

        let levels = levelLayout(width: width, height: height, levels: levelCount, format: format)
        let frameSize = levels.last.map { $0.offset + $0.size } ?? 0
        var data = [UInt8](repeating: 0, count: frameSize)
        for level in levels {
            let imageSize = Int(try u32())
            guard imageSize == level.size else { throw DecodeError.invalid("Unexpected mip image size.") }
            let chunk = try r.read(imageSize)
            data.replaceSubrange(level.offset..<(level.offset + imageSize), with: chunk)
            // mipPadding.
            try r.seek(to: (r.offset + 3) & ~3)
        }
        return texture(format: format, width: width, height: height, frames: 1, frameDuration: nil,
                       levels: levels, frameSize: frameSize, data: data)
    }

    /// Upstream `KTXDecoder::decodeKTX2FromBuffer`.
    public static func decodeKTX2(_ bytes: [UInt8]) throws -> GPUTexture {
        var r = Reader(bytes)
        guard try r.read(12) == ktx2ID else { throw DecodeError.invalid("Invalid file id") }
        let vkFormat = try r.uint32()
        _ = try r.uint32() // typeSize
        let width = Int(try r.uint32()), height = Int(try r.uint32())
        let depth = try r.uint32(), layerCount = try r.uint32(), faceCount = try r.uint32()
        let levelCountField = Int(try r.uint32())
        let supercompression = try r.uint32()

        guard depth <= 1 else { throw DecodeError.invalid("pixelDepth > 1 not supported.") }
        guard faceCount == 1 else { throw DecodeError.invalid("faceCount != 1 not supported.") }
        guard supercompression == 0 || supercompression == 2 else {
            throw DecodeError.invalid("Only supercompressionScheme 0 and 2 supported (none and zstd).")
        }
        guard layerCount <= 100_000 else { throw DecodeError.invalid("Invalid layerCount: \(layerCount)") }
        try checkSize(width: width, height: height)

        _ = try r.uint32() // dfdByteOffset
        _ = try r.uint32() // dfdByteLength
        let kvdOffset = Int(try r.uint32()), kvdLength = Int(try r.uint32())
        _ = try r.uint64() // sgdByteOffset
        _ = try r.uint64() // sgdByteLength

        let levelCount = max(1, levelCountField)
        guard levelCount <= 32 else { throw DecodeError.invalid("Too many mipmap levels.") }
        var index: [(offset: UInt64, length: UInt64, uncompressed: UInt64)] = []
        for _ in 0..<levelCount {
            let offset = try r.uint64(), length = try r.uint64(), uncompressed = try r.uint64()
            index.append((offset, length, uncompressed))
        }

        // Key/value data: look for KTXanimData (duration, timescale, loop count).
        var animDuration: UInt32 = 0, animTimescale: UInt32 = 0, haveAnim = false
        if kvdLength > 0 {
            try r.seek(to: kvdOffset)
            guard r.canRead(kvdLength) else { throw DecodeError.invalid("Invalid kvdByteLength.") }
            let end = kvdOffset + kvdLength
            let key = Array("KTXanimData".utf8) + [0]
            while r.offset + 4 <= end {
                let length = Int(try r.uint32())
                guard length <= end - r.offset else { throw DecodeError.invalid("Invalid keyAndValueByteLength.") }
                if length == key.count + 12, Array(bytes[r.offset..<(r.offset + key.count)]) == key {
                    var v = Reader(Array(bytes[(r.offset + key.count)..<(r.offset + length)]))
                    animDuration = try v.uint32()
                    animTimescale = try v.uint32()
                    haveAnim = true
                }
                try r.skip((length + 3) & ~3)
            }
        }

        guard layerCount == 0 || haveAnim else {
            throw DecodeError.invalid("layerCount > 0 not supported, except for animated textures.")
        }
        let frames = layerCount > 0 ? Int(layerCount) : 1
        if frames > 1, animDuration == 0 || animTimescale == 0 {
            throw DecodeError.invalid("Invalid KTXanimData.")
        }

        let format: GPUTexture.Format
        switch vkFormat {
        case vkBC6HUFloat: format = .bc6hRGBUFloat
        case vkBC1RGBUnorm: format = .bc1RGBsRGB // As upstream: treated as sRGB colour.
        case vkBC3Unorm: format = .bc3RGBAsRGB
        default: throw DecodeError.invalid("Unhandled vkFormat \(vkFormat).")
        }

        let levels = levelLayout(width: width, height: height, levels: levelCount, format: format)
        for (i, level) in levels.enumerated() where index[i].uncompressed != UInt64(level.size) * UInt64(frames) {
            throw DecodeError.invalid("Unexpected mip image size.")
        }
        let frameSize = levels.last.map { $0.offset + $0.size } ?? 0
        guard UInt64(frameSize) * UInt64(frames) <= 1_000_000_000 else { throw DecodeError.invalid("Total size is too large.") }
        var data = [UInt8](repeating: 0, count: frameSize * frames)

        // Smallest level first in the file, so read in reverse, as upstream.
        for i in levels.indices.reversed() {
            let level = levels[i]
            guard index[i].offset <= UInt64(bytes.count) else { throw DecodeError.invalid("Invalid read index for setReadIndex().") }
            try r.seek(to: Int(index[i].offset))
            let allFrames = level.size * frames
            let levelBytes: [UInt8]
            if supercompression == 0 {
                levelBytes = try r.read(allFrames)
            } else {
                guard index[i].length <= UInt64(bytes.count - r.offset) else { throw DecodeError.invalid("Compressed size is too large.") }
                levelBytes = try zstdLevel(Array(bytes[r.offset..<(r.offset + Int(index[i].length))]), size: allFrames)
            }
            // The file holds every frame of a level together; the texture holds each frame's
            // whole mip chain together.
            for f in 0..<frames {
                let src = f * level.size
                let dst = f * frameSize + level.offset
                data.replaceSubrange(dst..<(dst + level.size), with: levelBytes[src..<(src + level.size)])
            }
        }

        let duration = frames > 1 ? Double(animDuration) / Double(animTimescale) : nil
        return texture(format: format, width: width, height: height, frames: frames, frameDuration: duration,
                       levels: levels, frameSize: frameSize, data: data)
    }

    // MARK: - Helpers

    static func checkSize(width: Int, height: Int) throws {
        guard width <= 1_000_000 else { throw DecodeError.invalid("Invalid width: \(width)") }
        guard height <= 1_000_000 else { throw DecodeError.invalid("Invalid height: \(height)") }
        guard width * height <= 1 << 27 else { throw DecodeError.invalid("invalid width, height, num_images: (too many pixels)") }
    }

    static func levelLayout(width: Int, height: Int, levels: Int, format: GPUTexture.Format) -> [GPUTexture.Level] {
        var out: [GPUTexture.Level] = []
        var offset = 0
        for level in 0..<levels {
            let size = BasisTexture.blockCount(width: width, height: height, level: level) * format.bytesPerBlock
            out.append(GPUTexture.Level(offset: offset, size: size))
            offset += size
        }
        return out
    }

    /// One zstd frame whose header gives its size, which must be `size` (as upstream).
    static func zstdLevel(_ compressed: [UInt8], size: Int) throws -> [UInt8] {
        try compressed.withUnsafeBytes { src -> [UInt8] in
            let contentSize = ZSTD_getFrameContentSize(src.baseAddress, src.count)
            // ZSTD_CONTENTSIZE_UNKNOWN and ZSTD_CONTENTSIZE_ERROR.
            guard contentSize != UInt64.max, contentSize != UInt64.max - 1 else {
                throw DecodeError.invalid("Failed to get decompressed_size")
            }
            guard contentSize == UInt64(size) else {
                throw DecodeError.invalid("decompressed_size did not match uncompressedByteLength")
            }
            var out = [UInt8](repeating: 0, count: size)
            let result = out.withUnsafeMutableBytes { dst in
                ZSTD_decompress(dst.baseAddress, dst.count, src.baseAddress, src.count)
            }
            guard ZSTD_isError(result) == 0 else { throw DecodeError.invalid("Decompression of buffer failed") }
            guard result >= size else { throw DecodeError.invalid("Decompression of buffer failed: not enough bytes in result") }
            return out
        }
    }

    static func texture(format: GPUTexture.Format, width: Int, height: Int, frames: Int, frameDuration: Double?,
                        levels: [GPUTexture.Level], frameSize: Int, data: [UInt8]) -> GPUTexture {
        GPUTexture(format: format, width: width, height: height, depth: 1, arrayImageCount: 0,
                   frameCount: frames, frameDuration: frameDuration,
                   hasAlpha: format == .bc3RGBA || format == .bc3RGBAsRGB,
                   levels: levels, frameSize: frameSize, data: data)
    }

    /// Little-endian reads with upstream `BufferViewInStream`'s bounds checks.
    struct Reader {
        let buffer: [UInt8]
        private(set) var offset = 0

        init(_ buffer: [UInt8]) { self.buffer = buffer }

        func canRead(_ n: Int) -> Bool { n >= 0 && n <= buffer.count - offset }

        mutating func read(_ n: Int) throws -> [UInt8] {
            guard canRead(n) else { throw DecodeError.invalid("Read past end of buffer.") }
            defer { offset += n }
            return Array(buffer[offset..<(offset + n)])
        }

        mutating func uint32() throws -> UInt32 {
            let b = try read(4)
            return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
        }

        mutating func uint64() throws -> UInt64 {
            let lo = UInt64(try uint32()), hi = UInt64(try uint32())
            return lo | hi << 32
        }

        mutating func skip(_ n: Int) throws {
            guard canRead(n) else { throw DecodeError.invalid("read past end of file") }
            offset += n
        }

        mutating func seek(to i: Int) throws {
            guard i >= 0, i <= buffer.count else { throw DecodeError.invalid("Invalid read index for setReadIndex().") }
            offset = i
        }
    }
}
