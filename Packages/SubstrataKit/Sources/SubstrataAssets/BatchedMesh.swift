import CMeshopt
import CZstd

/// A mesh in Substrata's `.bmesh` format (upstream glare-core `BatchedMesh`).
///
/// `decode(_:)` follows `BatchedMesh::readFromData` exactly: the vertex and index data come
/// out byte for byte as upstream holds them in memory, interleaved, possibly quantised. The
/// accessors (`positions()`, `normals()`, ...) turn that into plain floats for rendering.
///
/// Animation data (skinned avatars) is kept as raw bytes for now and decoded in a later phase.
public struct BatchedMesh: Hashable, Sendable {
    public enum ComponentType: UInt32, Sendable {
        case float = 0
        case half = 1
        case uint8 = 2
        case uint16 = 3
        case uint32 = 4
        /// Three signed 10-bit values in a uint32 (GL_INT_2_10_10_10_REV).
        case packedNormal = 5
        /// Octahedral unit vector in two signed bytes.
        case oct16 = 6

        public var size: Int {
            switch self {
            case .float, .uint32, .packedNormal: 4
            case .half, .uint16, .oct16: 2
            case .uint8: 1
            }
        }
    }

    public enum AttributeType: UInt32, Sendable {
        case position = 0
        case normal = 1
        case colour = 2
        case uv0 = 3
        case uv1 = 4
        /// Indices of the joint nodes for skinning.
        case joints = 5
        case weights = 6
        case tangent = 7
        /// Index of the original material, for combined meshes.
        case matIndex = 8

        public var componentCount: Int {
            switch self {
            case .position, .normal, .colour: 3
            case .uv0, .uv1: 2
            case .joints, .weights, .tangent: 4
            case .matIndex: 1
            }
        }
    }

    public struct VertexAttribute: Hashable, Sendable {
        public var type: AttributeType
        public var componentType: ComponentType
        /// Offset within a vertex, in bytes. Not stored in the file; worked out on reading.
        public var offset: Int

        public init(type: AttributeType, componentType: ComponentType, offset: Int) {
            self.type = type
            self.componentType = componentType
            self.offset = offset
        }

        /// Size in bytes.
        public var size: Int {
            switch componentType {
            case .packedNormal: 4
            case .oct16: 2
            default: type.componentCount * componentType.size
            }
        }
    }

    /// A run of triangles drawn with one material.
    public struct Batch: Hashable, Sendable {
        public var indicesStart: UInt32
        public var numIndices: UInt32
        public var materialIndex: UInt32

        public init(indicesStart: UInt32, numIndices: UInt32, materialIndex: UInt32) {
            self.indicesStart = indicesStart
            self.numIndices = numIndices
            self.materialIndex = materialIndex
        }
    }

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "bmesh: \(why)"
            }
        }
    }

    public var attributes: [VertexAttribute] = []
    public var batches: [Batch] = []
    /// `.uint16` or `.uint32`. uint8 indices in a file are widened to uint16, as upstream.
    public var indexType: ComponentType = .uint16
    public var indexData: [UInt8] = []
    public var vertexData: [UInt8] = []
    /// Bounds of the vertex positions, in object space. Also the dequantisation range when
    /// positions are stored as uint16.
    public var aabbMin: SIMD3<Float> = .zero
    public var aabbMax: SIMD3<Float> = .zero
    /// Dequantisation scales for uint16 texture coordinates.
    public var uv0Scale: Float = 1
    public var uv1Scale: Float = 1
    /// The animation chunk after the geometry, undecoded, or nil if the mesh has none.
    public var animationData: [UInt8]?

    public init() {}

    public func attribute(_ type: AttributeType) -> VertexAttribute? {
        attributes.first { $0.type == type }
    }

    /// Bytes per vertex. Always a multiple of 4.
    public var vertexSize: Int { Self.layout(attributes).size }

    public var vertexCount: Int {
        let size = vertexSize
        return size == 0 ? 0 : vertexData.count / size
    }

    public var indexCount: Int { indexData.count / indexType.size }

    // MARK: - Reading

    static let magicNumber: UInt32 = 12_456_751
    static let formatVersion: UInt32 = 3
    static let animationDataChunk: UInt32 = 10_000
    static let flagUseCompression: UInt32 = 1
    static let flagUseMeshopt: UInt32 = 2
    static let flagCompressVertAttributesTogether: UInt32 = 4
    static let maxNumVertAttributes: UInt32 = 100
    static let maxNumBatches: UInt32 = 1_000_000
    static let maxIndexDataSize: UInt32 = 1 << 29
    static let maxVertexDataSize: UInt32 = 1 << 29
    static let headerSize = 60

    /// Offsets for each attribute and the vertex size, as upstream works them out: each
    /// attribute 4-byte aligned, except that an oct16 normal straight after uint16 positions
    /// sits at offset 6 (in the position's padding).
    static func layout(_ attributes: [VertexAttribute]) -> (offsets: [Int], size: Int) {
        var offsets: [Int] = []
        var offset = 0
        for (i, a) in attributes.enumerated() {
            if i == 1, attributes[0].type == .position, attributes[0].componentType == .uint16,
               a.type == .normal, a.componentType == .oct16 {
                offset = 6
            }
            offsets.append(offset)
            offset += a.size
            offset = (offset + 3) & ~3
        }
        return (offsets, offset)
    }

    public static func decode(_ bytes: [UInt8]) throws -> BatchedMesh {
        var r = Reader(bytes)

        let magic = try r.uint32()
        let version = try r.uint32()
        let headerSize = try r.uint32()
        let flags = try r.uint32()
        let numAttributes = try r.uint32()
        let numBatches = try r.uint32()
        let headerIndexTypeRaw = try r.uint32()
        let indexDataSize = try r.uint32()
        let vertexDataSize = try r.uint32()
        let aabbMin = SIMD3(try r.float(), try r.float(), try r.float())
        let aabbMax = SIMD3(try r.float(), try r.float(), try r.float())

        guard magic == magicNumber else { throw DecodeError.invalid("invalid magic number") }
        guard version <= formatVersion else { throw DecodeError.invalid("unsupported format version \(version)") }
        guard headerSize <= 10_000, Int(headerSize) <= bytes.count else { throw DecodeError.invalid("header size too large") }
        r.offset = Int(headerSize)

        var mesh = BatchedMesh()
        if version >= 3 {
            mesh.uv0Scale = try r.float()
            mesh.uv1Scale = try r.float()
        }

        // Vertex attributes.
        guard numAttributes != 0 else { throw DecodeError.invalid("zero vert attributes") }
        guard numAttributes <= maxNumVertAttributes else { throw DecodeError.invalid("too many vert attributes") }
        var attributes: [VertexAttribute] = []
        for _ in 0..<numAttributes {
            guard let type = AttributeType(rawValue: try r.uint32()) else {
                throw DecodeError.invalid("invalid vert attribute type value")
            }
            guard let component = ComponentType(rawValue: try r.uint32()) else {
                throw DecodeError.invalid("invalid vert attribute component type value")
            }
            attributes.append(VertexAttribute(type: type, componentType: component, offset: 0))
        }
        let layout = layout(attributes)
        for i in attributes.indices { attributes[i].offset = layout.offsets[i] }
        mesh.attributes = attributes
        let vertSize = layout.size

        // Batches.
        guard numBatches <= maxNumBatches else { throw DecodeError.invalid("too many batches") }
        try r.require(Int(numBatches) * 12)
        for _ in 0..<numBatches {
            mesh.batches.append(Batch(indicesStart: try r.uint32(), numIndices: try r.uint32(), materialIndex: try r.uint32()))
        }

        // Index type and sizes.
        guard let headerIndexType = ComponentType(rawValue: headerIndexTypeRaw),
              [.uint8, .uint16, .uint32].contains(headerIndexType) else {
            throw DecodeError.invalid("invalid index type value")
        }
        mesh.indexType = headerIndexType == .uint8 ? .uint16 : headerIndexType
        guard indexDataSize % UInt32(headerIndexType.size) == 0 else { throw DecodeError.invalid("invalid index_data_size_B") }
        let numIndices = Int(indexDataSize) / headerIndexType.size
        guard numIndices % 3 == 0 else { throw DecodeError.invalid("invalid num_indices, must be multiple of 3") }
        guard indexDataSize <= maxIndexDataSize else { throw DecodeError.invalid("invalid index_data_size_B (too large)") }
        mesh.indexData = [UInt8](repeating: 0, count: numIndices * mesh.indexType.size)

        guard Int(vertexDataSize) % vertSize == 0 else { throw DecodeError.invalid("invalid vertex_data_size_B: \(vertexDataSize)") }
        guard vertexDataSize <= maxVertexDataSize else { throw DecodeError.invalid("invalid vertex_data_size_B (too large)") }
        mesh.vertexData = [UInt8](repeating: 0, count: Int(vertexDataSize))
        let numVerts = Int(vertexDataSize) / vertSize

        mesh.aabbMin = aabbMin
        mesh.aabbMax = aabbMax

        if flags & flagUseCompression != 0 {
            if flags & flagUseMeshopt != 0 {
                // Indices: zstd, then meshopt index codec.
                let compressedIndices = try readAndDecompress(&r, maxSize: Int(maxIndexDataSize))
                let result = mesh.indexData.withUnsafeMutableBytes { dst in
                    compressedIndices.withUnsafeBufferPointer { src in
                        meshopt_decodeIndexBuffer(dst.baseAddress, numIndices, mesh.indexType.size, src.baseAddress, src.count)
                    }
                }
                guard result == 0 else { throw DecodeError.invalid("meshopt_decodeIndexBuffer failed") }

                if flags & flagCompressVertAttributesTogether != 0 {
                    let compressed = try readAndDecompress(&r, maxSize: Int(maxVertexDataSize))
                    guard vertSize <= 256 else { throw DecodeError.invalid("vertex size too large for meshoptimizer") }
                    try decodeVertexBuffer(into: &mesh.vertexData, count: numVerts, size: vertSize, compressed)
                } else {
                    try decodeSeparateAttributes(&r, mesh: &mesh, numVerts: numVerts, vertSize: vertSize)
                }
            } else {
                try decodeFilteredZstd(&r, mesh: &mesh, headerIndexType: headerIndexType, numIndices: numIndices,
                                       indexDataSize: Int(indexDataSize), vertSize: vertSize)
            }
        } else {
            if headerIndexType == .uint8 {
                let raw = try r.take(numIndices)
                for (i, v) in raw.enumerated() { mesh.setIndex16(i, UInt16(v)) }
            } else {
                mesh.indexData = try r.take(mesh.indexData.count)
            }
            mesh.vertexData = try r.take(mesh.vertexData.count)
        }

        // Animation chunk.
        if !r.isAtEnd {
            let chunk = try r.uint32()
            guard chunk == animationDataChunk else { throw DecodeError.invalid("invalid chunk value: \(chunk)") }
            mesh.animationData = Array(bytes[r.offset...])
        }
        return mesh
    }

    // MARK: - Decoding paths

    /// Upstream `readAndDecompressData`: a uint32 size, then one zstd frame that states its size.
    private static func readAndDecompress(_ r: inout Reader, maxSize: Int) throws -> [UInt8] {
        let compressedSize = Int(try r.uint32())
        try r.require(compressedSize)
        let src = r.bytes[r.offset..<(r.offset + compressedSize)]
        let contentSize = src.withUnsafeBytes { ZSTD_getFrameContentSize($0.baseAddress, compressedSize) }
        // ZSTD_CONTENTSIZE_UNKNOWN and ZSTD_CONTENTSIZE_ERROR are the two largest values.
        guard contentSize < UInt64.max - 1 else { throw DecodeError.invalid("failed to get decompressed_size") }
        guard contentSize <= UInt64(maxSize) else { throw DecodeError.invalid("decompressed_size too large") }
        let out = try zstdDecompress(src, capacity: Int(contentSize))
        guard out.count >= Int(contentSize) else { throw DecodeError.invalid("decompression of buffer failed: not enough bytes in result") }
        r.offset += compressedSize
        return out
    }

    /// One-shot `ZSTD_decompress` into a buffer of `capacity` bytes, as upstream.
    private static func zstdDecompress(_ src: ArraySlice<UInt8>, capacity: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: capacity)
        let result = out.withUnsafeMutableBytes { dst in
            src.withUnsafeBytes { s in ZSTD_decompress(dst.baseAddress, capacity, s.baseAddress, s.count) }
        }
        if ZSTD_isError(result) != 0 {
            throw DecodeError.invalid("decompression failed: " + String(cString: ZSTD_getErrorName(result)))
        }
        out.removeSubrange(result...)
        return out
    }

    private static func decodeVertexBuffer(into dst: inout [UInt8], count: Int, size: Int, _ src: [UInt8]) throws {
        let result = dst.withUnsafeMutableBytes { d in
            src.withUnsafeBufferPointer { s in meshopt_decodeVertexBuffer(d.baseAddress, count, size, s.baseAddress, s.count) }
        }
        guard result == 0 else { throw DecodeError.invalid("meshopt_decodeVertexBuffer failed") }
    }

    /// Old style meshopt files: position, normal, uv0 and material index each compressed on
    /// their own, with meshopt filters.
    private static func decodeSeparateAttributes(_ r: inout Reader, mesh: inout BatchedMesh, numVerts: Int, vertSize: Int) throws {
        // Position: float3, exponential filter.
        guard let pos = mesh.attribute(.position) else { throw DecodeError.invalid("no position attribute") }
        guard pos.componentType == .float else {
            throw DecodeError.invalid("pos_attr component type must be float when attributes compressed separately")
        }
        do {
            let compressed = try readAndDecompress(&r, maxSize: Int(maxVertexDataSize))
            var decoded = [UInt8](repeating: 0, count: numVerts * 12)
            try decodeVertexBuffer(into: &decoded, count: numVerts, size: 12, compressed)
            decoded.withUnsafeMutableBytes { meshopt_decodeFilterExp($0.baseAddress, numVerts, 12) }
            mesh.scatter(decoded, attributeSize: 12, offset: pos.offset, vertSize: vertSize, count: numVerts)
        }

        // Normal: packed normal, octahedral filter, then repacked as 10-bit values.
        if let normal = mesh.attribute(.normal) {
            guard normal.componentType == .packedNormal else {
                throw DecodeError.invalid("normals must have ComponentType_PackedNormal when attributes compressed separately")
            }
            let compressed = try readAndDecompress(&r, maxSize: Int(maxVertexDataSize))
            var decoded = [UInt8](repeating: 0, count: numVerts * 4)
            try decodeVertexBuffer(into: &decoded, count: numVerts, size: 4, compressed)
            decodeFilterOct8(&decoded, count: numVerts)
            var packed = [UInt8](repeating: 0, count: numVerts * 4)
            for i in 0..<numVerts {
                let scale: Float = 1 / 127
                let v = SIMD4<Float>(
                    Float(Int8(bitPattern: decoded[i * 4])), Float(Int8(bitPattern: decoded[i * 4 + 1])),
                    Float(Int8(bitPattern: decoded[i * 4 + 2])), Float(Int8(bitPattern: decoded[i * 4 + 3]))
                ) * scale
                packed.storeUInt32(packNormalWithW(v), at: i * 4)
            }
            mesh.scatter(packed, attributeSize: 4, offset: normal.offset, vertSize: vertSize, count: numVerts)
        }

        // UV0: float2 or half2, exponential filter.
        if let uv0 = mesh.attribute(.uv0) {
            guard uv0.componentType == .float || uv0.componentType == .half else {
                throw DecodeError.invalid("uv0 must be float or half when attributes compressed separately")
            }
            let compressed = try readAndDecompress(&r, maxSize: Int(maxVertexDataSize))
            var decoded = [UInt8](repeating: 0, count: numVerts * 8)
            try decodeVertexBuffer(into: &decoded, count: numVerts, size: 8, compressed)
            decoded.withUnsafeMutableBytes { meshopt_decodeFilterExp($0.baseAddress, numVerts, 8) }
            if uv0.componentType == .half {
                var halves = [UInt8](repeating: 0, count: numVerts * 4)
                for i in 0..<numVerts {
                    let u = Float(bitPattern: decoded.loadUInt32(at: i * 8))
                    let v = Float(bitPattern: decoded.loadUInt32(at: i * 8 + 4))
                    halves.storeUInt16(HalfFloat.bits(from: u), at: i * 4)
                    halves.storeUInt16(HalfFloat.bits(from: v), at: i * 4 + 2)
                }
                mesh.scatter(halves, attributeSize: 4, offset: uv0.offset, vertSize: vertSize, count: numVerts)
            } else {
                mesh.scatter(decoded, attributeSize: 8, offset: uv0.offset, vertSize: vertSize, count: numVerts)
            }
        }

        // Material index: uint32, no filter.
        if let matIndex = mesh.attribute(.matIndex) {
            guard matIndex.componentType == .uint32 else { throw DecodeError.invalid("mat index must be uint32") }
            let compressed = try readAndDecompress(&r, maxSize: Int(maxVertexDataSize))
            var decoded = [UInt8](repeating: 0, count: numVerts * 4)
            try decodeVertexBuffer(into: &decoded, count: numVerts, size: 4, compressed)
            mesh.scatter(decoded, attributeSize: 4, offset: matIndex.offset, vertSize: vertSize, count: numVerts)
        }

        for unsupported: AttributeType in [.colour, .uv1, .joints, .weights, .tangent] where mesh.attribute(unsupported) != nil {
            throw DecodeError.invalid("\(unsupported) not handled with meshopt encoding")
        }
    }

    /// Plain zstd files: delta-coded indices, then each attribute's values for all vertices in turn.
    private static func decodeFilteredZstd(_ r: inout Reader, mesh: inout BatchedMesh, headerIndexType: ComponentType,
                                           numIndices: Int, indexDataSize: Int, vertSize: Int) throws {
        // Indices.
        do {
            let compressedSize = try r.uint64()
            guard compressedSize <= UInt64(r.remaining) else { throw DecodeError.invalid("index_data_compressed_size was invalid") }
            let src = r.bytes[r.offset..<(r.offset + Int(compressedSize))]
            let plain = try zstdDecompress(src, capacity: indexDataSize)
            guard plain.count >= indexDataSize else {
                throw DecodeError.invalid("decompression of index buffer failed: not enough bytes in result")
            }
            switch headerIndexType {
            case .uint8:
                var last: Int8 = 0
                for i in 0..<numIndices {
                    let index = last &+ Int8(bitPattern: plain[i])
                    mesh.setIndex16(i, UInt16(bitPattern: Int16(index)))
                    last = index
                }
            case .uint16:
                var last: Int16 = 0
                for i in 0..<numIndices {
                    let index = last &+ Int16(bitPattern: plain.loadUInt16(at: i * 2))
                    mesh.setIndex16(i, UInt16(bitPattern: index))
                    last = index
                }
            default:
                var last: Int32 = 0
                for i in 0..<numIndices {
                    let index = last &+ Int32(bitPattern: plain.loadUInt32(at: i * 4))
                    mesh.indexData.storeUInt32(UInt32(bitPattern: index), at: i * 4)
                    last = index
                }
            }
            r.offset += Int(compressedSize)
        }

        // Vertices, de-interleaved by attribute.
        do {
            let compressedSize = try r.uint64()
            guard compressedSize <= UInt64(r.remaining) else { throw DecodeError.invalid("vertex_data_compressed_size was invalid") }
            let src = r.bytes[r.offset..<(r.offset + Int(compressedSize))]
            let vertexDataSize = mesh.vertexData.count
            let plain = try zstdDecompress(src, capacity: vertexDataSize)
            guard plain.count >= vertexDataSize else {
                throw DecodeError.invalid("decompression of vertex buffer failed: not enough bytes in result")
            }
            let numVerts = vertexDataSize / vertSize
            var srcIndex = 0
            var attrOffset = 0
            for attribute in mesh.attributes {
                let size = attribute.size
                // Upstream copies whole uint32s only (attribute sizes here are multiples of 4).
                let copySize = size / 4 * 4
                mesh.vertexData.withUnsafeMutableBytes { dst in
                    plain.withUnsafeBytes { p in
                        for i in 0..<numVerts {
                            let d = attrOffset + i * vertSize
                            dst.baseAddress!.advanced(by: d).copyMemory(from: p.baseAddress!.advanced(by: srcIndex), byteCount: copySize)
                            srcIndex += size
                        }
                    }
                }
                attrOffset += size
            }
            r.offset += Int(compressedSize)
        }
    }

    /// meshoptimizer's scalar `decodeFilterOct` for 8-bit components, in place.
    ///
    /// Not `meshopt_decodeFilterOct`: its SSE and NEON versions use an approximate reciprocal
    /// square root, so they differ from each other (and from the scalar version) in the last
    /// bit. This one gives the same bytes everywhere. Swift does not fuse multiply-adds, which
    /// keeps it exact.
    static func decodeFilterOct8(_ data: inout [UInt8], count: Int) {
        let maxValue: Float = 127
        // C's int(float) on x86: out of range and NaN give INT_MIN.
        func toInt(_ v: Float) -> Int32 {
            v.isFinite && v > -2_147_483_648 && v < 2_147_483_648 ? Int32(v) : Int32.min
        }
        for i in 0..<count {
            var x = Float(Int8(bitPattern: data[i * 4]))
            var y = Float(Int8(bitPattern: data[i * 4 + 1]))
            let z = Float(Int8(bitPattern: data[i * 4 + 2])) - abs(x) - abs(y)

            let t: Float = z >= 0 ? 0 : z
            x += x >= 0 ? t : -t
            y += y >= 0 ? t : -t

            let xx = x * x, yy = y * y, zz = z * z
            let l = (xx + yy + zz).squareRoot()
            let s = maxValue / l

            let xr = x * s, yr = y * s, zr = z * s
            data[i * 4] = UInt8(truncatingIfNeeded: toInt(xr + (x >= 0 ? 0.5 : -0.5)))
            data[i * 4 + 1] = UInt8(truncatingIfNeeded: toInt(yr + (y >= 0 ? 0.5 : -0.5)))
            data[i * 4 + 2] = UInt8(truncatingIfNeeded: toInt(zr + (z >= 0 ? 0.5 : -0.5)))
        }
    }

    /// Upstream `batchedMeshPackNormalWithW`.
    static func packNormalWithW(_ n: SIMD4<Float>) -> UInt32 {
        let scaled = n * 511
        let x = Int32(scaled.x), y = Int32(scaled.y), z = Int32(scaled.z)
        let w = Int32(n.w)
        let packed = (x & 1023) | ((y & 1023) << 10) | ((z & 1023) << 20) | (w &<< 30)
        return UInt32(bitPattern: packed)
    }

    // MARK: - Helpers

    private mutating func setIndex16(_ i: Int, _ value: UInt16) {
        indexData.storeUInt16(value, at: i * 2)
    }

    /// Copies one attribute's packed per-vertex values into the interleaved vertex data.
    private mutating func scatter(_ src: [UInt8], attributeSize: Int, offset: Int, vertSize: Int, count: Int) {
        vertexData.withUnsafeMutableBytes { dst in
            src.withUnsafeBytes { s in
                for i in 0..<count {
                    dst.baseAddress!.advanced(by: offset + i * vertSize)
                        .copyMemory(from: s.baseAddress!.advanced(by: i * attributeSize), byteCount: attributeSize)
                }
            }
        }
    }
}

/// A bounds-checked little-endian reader over the file, throwing upstream's "read past end" errors.
struct Reader {
    let bytes: [UInt8]
    var offset = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { max(0, bytes.count - offset) }
    var isAtEnd: Bool { offset >= bytes.count }

    func require(_ count: Int) throws {
        guard count >= 0, count <= remaining else { throw BatchedMesh.DecodeError.invalid("read past end of buffer") }
    }

    mutating func uint32() throws -> UInt32 {
        try require(4)
        defer { offset += 4 }
        return bytes.loadUInt32(at: offset)
    }

    mutating func uint64() throws -> UInt64 {
        try require(8)
        let lo = UInt64(bytes.loadUInt32(at: offset)), hi = UInt64(bytes.loadUInt32(at: offset + 4))
        offset += 8
        return lo | (hi << 32)
    }

    mutating func float() throws -> Float { Float(bitPattern: try uint32()) }

    mutating func take(_ count: Int) throws -> [UInt8] {
        try require(count)
        defer { offset += count }
        return Array(bytes[offset..<(offset + count)])
    }
}

extension Array where Element == UInt8 {
    func loadUInt16(at i: Int) -> UInt16 {
        UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func loadUInt32(at i: Int) -> UInt32 {
        UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }

    mutating func storeUInt16(_ v: UInt16, at i: Int) {
        self[i] = UInt8(truncatingIfNeeded: v)
        self[i + 1] = UInt8(truncatingIfNeeded: v >> 8)
    }

    mutating func storeUInt32(_ v: UInt32, at i: Int) {
        for b in 0..<4 { self[i + b] = UInt8(truncatingIfNeeded: v >> (8 * b)) }
    }
}
