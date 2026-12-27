/// One 128 m square of the world merged into a single simplified model by the server, for
/// drawing from afar (upstream `LODChunk`, shared/LODChunk.h). Sent as `LODChunkInitialSend`
/// to every client on a protocol from 40 on, and as `LODChunkUpdatedMessage` when the server
/// has rebuilt one after an object in it changed.
public struct LODChunk: Hashable, Sendable {
    /// Upstream `chunk_w`: the side of a chunk's square, in metres.
    public static let width: Double = 128

    /// Which square: x and y count chunks from the origin; z is always 0.
    public var coords: SIMD3<Int32>
    /// The merged model, a `.bmesh` whose vertices carry a material index (`materials`).
    public var meshURL: String
    /// Every texture the chunk's materials use, shrunk to 64 x 64, as one Basis texture array.
    public var combinedArrayTextureURL: String
    /// The materials, zstd-compressed (`materials()`).
    public var compressedMatInfo: [UInt8]
    /// Whether an object in it changed and the server hasn't rebuilt it yet.
    public var needsRebuild: Bool

    public init(coords: SIMD3<Int32>, meshURL: String = "", combinedArrayTextureURL: String = "",
                compressedMatInfo: [UInt8] = [], needsRebuild: Bool = false) {
        self.coords = coords
        self.meshURL = meshURL
        self.combinedArrayTextureURL = combinedArrayTextureURL
        self.compressedMatInfo = compressedMatInfo
        self.needsRebuild = needsRebuild
    }

    /// The square an object belongs to, by its centre, as upstream does.
    public static func coords(of centre: SIMD3<Double>) -> SIMD3<Int32> {
        SIMD3(Int32((centre.x / width).rounded(.down)), Int32((centre.y / width).rounded(.down)), 0)
    }

    /// The middle of the square, at height 0.
    public var centre: SIMD3<Double> {
        SIMD3((Double(coords.x) + 0.5) * Self.width, (Double(coords.y) + 0.5) * Self.width, 0)
    }

    /// Whether there is a model to draw yet. A chunk with nothing in it, or not built yet,
    /// has no mesh URL.
    public var hasModel: Bool { !meshURL.isEmpty }

    /// Upstream `readLODChunkFromStream`: a version and a byte length first, so later fields can
    /// be skipped by older readers.
    public static func read(from r: inout BinaryReader) throws -> LODChunk {
        let start = r.offset
        _ = try r.readUInt32() // Version.
        let size = Int(try r.readUInt32())
        guard size >= 8 else { throw BinaryReaderError.invalidValue("LODChunk: buffer size \(size) too small") }
        guard size <= 1_000_000 else { throw BinaryReaderError.invalidValue("LODChunk: buffer size \(size) too large") }
        let coords = SIMD3(try r.readInt32(), try r.readInt32(), try r.readInt32())
        let mesh = try r.readString(maxLength: WorldObject.maxURLLength)
        let texture = try r.readString(maxLength: WorldObject.maxURLLength)
        let matInfoSize = try r.readCount(max: 1_000_000, of: "LODChunk material info bytes")
        let matInfo = try r.readBytes(matInfoSize)
        let needsRebuild = try r.readUInt32() != 0
        let read = r.offset - start
        if read < size { try r.skip(size - read) }
        return LODChunk(coords: coords, meshURL: mesh, combinedArrayTextureURL: texture,
                        compressedMatInfo: matInfo, needsRebuild: needsRebuild)
    }

    public func write(to w: inout BinaryWriter) {
        var body = BinaryWriter()
        body.writeInt32(coords.x)
        body.writeInt32(coords.y)
        body.writeInt32(coords.z)
        body.writeString(meshURL)
        body.writeString(combinedArrayTextureURL)
        body.writeUInt32(UInt32(compressedMatInfo.count))
        body.writeBytes(compressedMatInfo)
        body.writeUInt32(needsRebuild ? 1 : 0)
        w.writeUInt32(1) // Version.
        w.writeUInt32(UInt32(8 + body.bytes.count))
        w.writeBytes(body.bytes)
    }

    /// One material of the merged model (upstream ChunkGenThread `OutputMatInfo`: 12 floats).
    public struct Material: Hashable, Sendable {
        /// Upstream `HAVE_TEXTURE_FLAG`.
        static let hasTextureFlag = 2

        /// The texture matrix, column-major.
        public var textureMatrix: SIMD4<Float>
        public var emission: Float
        public var roughness: Float
        public var metallic: Float
        /// Already linear.
        public var linearColour: SIMD3<Float>
        public var flags: Float
        /// Which image of the combined texture array, when `hasTexture`.
        public var arrayImageIndex: Float

        public var hasTexture: Bool {
            // Checked before converting: a float out of an integer's range traps.
            flags.isFinite && flags >= 0 && flags < 1024 && Int(flags) & Self.hasTextureFlag != 0
        }

        public init(textureMatrix: SIMD4<Float> = SIMD4(1, 0, 0, 1), emission: Float = 0, roughness: Float = 0.5,
                    metallic: Float = 0, linearColour: SIMD3<Float> = SIMD3(repeating: 0.8), flags: Float = 0,
                    arrayImageIndex: Float = 0) {
            self.textureMatrix = textureMatrix
            self.emission = emission
            self.roughness = roughness
            self.metallic = metallic
            self.linearColour = linearColour
            self.flags = flags
            self.arrayImageIndex = arrayImageIndex
        }

        static let floatCount = 12

        var floats: [Float] {
            [textureMatrix.x, textureMatrix.y, textureMatrix.z, textureMatrix.w, emission, roughness, metallic,
             linearColour.x, linearColour.y, linearColour.z, flags, arrayImageIndex]
        }
    }

    /// The materials in `compressedMatInfo`, in the order the mesh's material indices count.
    public func materials() throws -> [Material] {
        guard !compressedMatInfo.isEmpty else { return [] }
        let bytes = try Zstd.decompress(compressedMatInfo, maxOutput: 16_000_000)
        let stride = Material.floatCount * 4
        guard bytes.count % stride == 0 else {
            throw BinaryReaderError.invalidValue("LODChunk: material info is \(bytes.count) bytes, not a multiple of \(stride)")
        }
        var r = BinaryReader(bytes)
        var out: [Material] = []
        out.reserveCapacity(bytes.count / stride)
        for _ in 0..<(bytes.count / stride) {
            var f = [Float](repeating: 0, count: Material.floatCount)
            for i in 0..<Material.floatCount { f[i] = try r.readFloat() }
            out.append(Material(textureMatrix: SIMD4(f[0], f[1], f[2], f[3]), emission: f[4], roughness: f[5],
                                metallic: f[6], linearColour: SIMD3(f[7], f[8], f[9]), flags: f[10],
                                arrayImageIndex: f[11]))
        }
        return out
    }
}
