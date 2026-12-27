import CBasisu

/// A texture ready for the GPU: compressed blocks for every mip level, and for every array
/// image or animation frame.
///
/// Layout follows upstream `TextureData` so the bytes can be compared with upstream's:
/// - array textures: for each mip level, every image's level one after another;
/// - animated textures (`frameCount > 1`): each frame is a whole mip chain, `frameSize` bytes.
public struct GPUTexture: Sendable, Equatable {
    public enum Format: Sendable, Equatable {
        case etc1RGB
        case etc2RGBA
        case astc4x4RGBA
        case rgba8
        /// BC1 (DXT1), from KTX files. Linear, or non-linear sRGB.
        case bc1RGB, bc1RGBsRGB
        /// BC3 (DXT5), from KTX files. Linear, or non-linear sRGB.
        case bc3RGBA, bc3RGBAsRGB
        /// BC6H unsigned half float: the HDR lightmaps servers bake, as KTX files.
        case bc6hRGBUFloat
        /// Half float RGBA, 8 bytes per pixel: EXR lightmaps.
        case rgba16Float

        /// Bytes per 4x4 block, or per pixel for `.rgba8` and `.rgba16Float`.
        public var bytesPerBlock: Int {
            switch self {
            case .etc1RGB, .bc1RGB, .bc1RGBsRGB: 8
            case .etc2RGBA, .astc4x4RGBA, .bc3RGBA, .bc3RGBAsRGB, .bc6hRGBUFloat: 16
            case .rgba8: 4
            case .rgba16Float: 8
            }
        }

        /// The transcoder's name for this format, for the formats Basis textures transcode to.
        var cFormat: cbasisu_format? {
            switch self {
            case .etc1RGB: CBASISU_ETC1_RGB
            case .etc2RGBA: CBASISU_ETC2_RGBA
            case .astc4x4RGBA: CBASISU_ASTC_4x4_RGBA
            case .rgba8: CBASISU_RGBA32
            case .bc1RGB, .bc1RGBsRGB, .bc3RGBA, .bc3RGBAsRGB, .bc6hRGBUFloat, .rgba16Float: nil
            }
        }
    }

    public struct Level: Sendable, Equatable {
        /// Offset from the start of a frame, in bytes.
        public var offset: Int
        /// Bytes for this level in one frame (all array images together).
        public var size: Int
    }

    public var format: Format
    public var width: Int
    public var height: Int
    /// Array images (1 for an ordinary texture).
    public var depth: Int
    /// Zero for an ordinary texture, else the number of array images.
    public var arrayImageCount: Int
    public var frameCount: Int
    /// Seconds per animation frame, for animated textures.
    public var frameDuration: Double?
    public var hasAlpha: Bool
    public var levels: [Level]
    /// Bytes per frame (all levels).
    public var frameSize: Int
    public var data: [UInt8]

    /// The same picture without the mip levels wider or taller than `maxSide`, so the
    /// largest level kept is the new size. A 4096 x 4096 picture kept to 1024 takes a
    /// sixteenth of the memory. Unchanged when it is already small enough, has no smaller
    /// level to fall back on, or is animated or an array (whose frames each hold a chain).
    public func limited(toSide maxSide: Int) -> GPUTexture {
        guard frameCount <= 1, arrayImageCount == 0, depth <= 1, maxSide > 0 else { return self }
        var skip = 0
        while skip < levels.count - 1, max(width >> skip, height >> skip) > maxSide { skip += 1 }
        guard skip > 0 else { return self }
        let start = levels[skip].offset
        let end = min(frameSize, data.count)
        // Levels follow one another, largest first; anything else is left as it is.
        guard start > 0, start < end, levels[skip...].allSatisfy({ $0.offset >= start && $0.offset + $0.size <= end }) else { return self }
        var out = self
        out.width = max(1, width >> skip)
        out.height = max(1, height >> skip)
        out.levels = levels[skip...].map { Level(offset: $0.offset - start, size: $0.size) }
        out.data = Array(data[start..<end])
        out.frameSize = end - start
        return out
    }
}

/// Basis Universal `.basis` textures (upstream glare-core `BasisDecoder`). Substrata servers
/// encode every texture as ETC1S `.basis` for clients that advertise
/// `OBJECT_TEXTURE_BASISU_SUPPORT`, and the client transcodes it to what the GPU takes.
public enum BasisTexture {
    public enum Target: Sendable {
        /// ETC1 for opaque textures, ETC2 with EAC alpha otherwise: upstream's mobile choice, and
        /// the smallest. Every Apple GPU since the A7 reads both.
        case etc
        /// ASTC 4x4 for everything. Twice the memory of ETC1 for opaque textures.
        case astc
        /// Plain RGBA, 8 bits per channel. For tests and tools.
        case rgba8
    }

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "basis: \(why)"
            }
        }
    }

    /// Upstream's limit: width x height x images.
    static let maxPixels = 1 << 27

    public static func decode(_ bytes: [UInt8], target: Target = .etc) throws -> GPUTexture {
        cbasisu_init()
        guard bytes.count <= Int(UInt32.max) else { throw DecodeError.invalid("file too large") }
        let size = UInt32(bytes.count)

        return try bytes.withUnsafeBytes { raw -> GPUTexture in
            guard let base = raw.baseAddress else { throw DecodeError.invalid("validate_header failed") }

            var fileInfo = cbasisu_file_info()
            guard cbasisu_get_file_info(base, size, &fileInfo) != 0 else { throw DecodeError.invalid("validate_header failed") }
            let numImages = Int(fileInfo.total_images)
            guard numImages > 0 else { throw DecodeError.invalid("require num_images > 0") }

            // Compared as integers: the C enum's raw type differs between platforms.
            let type = Int(fileInfo.texture_type)
            let tex2D = Int(CBASISU_TEX_2D.rawValue), tex2DArray = Int(CBASISU_TEX_2D_ARRAY.rawValue)
            let videoFrames = Int(CBASISU_TEX_VIDEO_FRAMES.rawValue)
            guard type == tex2D || type == tex2DArray || type == videoFrames else {
                throw DecodeError.invalid("invalid/unsupported texture type")
            }
            guard fileInfo.is_etc1s != 0 else { throw DecodeError.invalid("tex format must be cETC1S") }

            var image0 = cbasisu_image_info()
            guard cbasisu_get_image_info(base, size, 0, &image0) != 0 else { throw DecodeError.invalid("bad image 0") }
            let numLevels = Int(cbasisu_get_level_count(base, size, 0))
            let width = Int(image0.orig_width), height = Int(image0.orig_height)
            guard numLevels <= mipLevelCount(width: width, height: height) else {
                throw DecodeError.invalid("invalid number of mip levels: \(numLevels)")
            }
            guard width <= 1_000_000 else { throw DecodeError.invalid("invalid width: \(width)") }
            guard height <= 1_000_000 else { throw DecodeError.invalid("invalid height: \(height)") }
            guard width * height * numImages <= maxPixels else { throw DecodeError.invalid("too many pixels") }

            let hasAlpha = image0.alpha_flag != 0
            let format: GPUTexture.Format = switch target {
            case .etc: hasAlpha ? .etc2RGBA : .etc1RGB
            case .astc: .astc4x4RGBA
            case .rgba8: .rgba8
            }

            let multiFrame = type == videoFrames
            let frameCount = multiFrame ? numImages : 1

            // Level sizes, checked against the dimensions.
            var levels: [GPUTexture.Level] = []
            var levelUnits: [Int] = [] // Blocks, or pixels for rgba8, per image.
            var offset = 0
            for level in 0..<numLevels {
                var info = cbasisu_level_info()
                guard cbasisu_get_level_info(base, size, 0, UInt32(level), &info) != 0 else {
                    throw DecodeError.invalid("bad level \(level)")
                }
                guard Int(info.total_blocks) == blockCount(width: width, height: height, level: level) else {
                    throw DecodeError.invalid("unexpected level_info.m_total_blocks")
                }
                let units = format == .rgba8
                    ? max(1, width >> level) * max(1, height >> level)
                    : Int(info.total_blocks)
                let imageLevelSize = units * format.bytesPerBlock
                let levelSize = imageLevelSize * (multiFrame ? 1 : numImages)
                levels.append(GPUTexture.Level(offset: offset, size: levelSize))
                levelUnits.append(units)
                offset += levelSize
            }
            let frameSize = offset

            for im in 0..<numImages {
                var info = cbasisu_image_info()
                guard cbasisu_get_image_info(base, size, UInt32(im), &info) != 0,
                      info.width == image0.width, info.height == image0.height else {
                    throw DecodeError.invalid("all images must have same dimensions")
                }
            }

            guard let transcoder = cbasisu_transcoder_create(base, size) else {
                throw DecodeError.invalid("start_transcoding failed")
            }
            defer { cbasisu_transcoder_free(transcoder) }

            guard let cFormat = format.cFormat else { throw DecodeError.invalid("not a transcoder format") }
            var data = [UInt8](repeating: 0, count: frameSize * frameCount)
            try data.withUnsafeMutableBytes { out in
                for level in 0..<numLevels {
                    for im in 0..<numImages {
                        let imageLevelSize = multiFrame ? levels[level].size : levels[level].size / numImages
                        let dest = multiFrame
                            ? levels[level].offset + frameSize * im
                            : levels[level].offset + imageLevelSize * im
                        guard cbasisu_transcode_level(transcoder, UInt32(im), UInt32(level), cFormat,
                                                      out.baseAddress! + dest, UInt32(levelUnits[level])) != 0 else {
                            throw DecodeError.invalid("transcode_image_level failed")
                        }
                    }
                }
            }

            return GPUTexture(
                format: format,
                width: width,
                height: height,
                depth: multiFrame ? 1 : numImages,
                arrayImageCount: type == tex2DArray ? numImages : 0,
                frameCount: frameCount,
                frameDuration: multiFrame ? Double(fileInfo.us_per_frame) * 1e-6 : nil,
                hasAlpha: hasAlpha,
                levels: levels,
                frameSize: frameSize,
                data: data
            )
        }
    }

    /// Upstream `TextureData::computeNumMipLevels`.
    static func mipLevelCount(width: Int, height: Int) -> Int {
        var w = width, h = height, n = 0
        while true {
            n += 1
            if w <= 1 && h <= 1 { break }
            w = max(1, w / 2)
            h = max(1, h / 2)
        }
        return n
    }

    /// Upstream `TextureData::computeNum4PixelBlocksForLevel`.
    static func blockCount(width: Int, height: Int, level: Int) -> Int {
        let w = max(1, width >> level), h = max(1, height >> level)
        return ((w + 3) / 4) * ((h + 3) / 4)
    }
}
