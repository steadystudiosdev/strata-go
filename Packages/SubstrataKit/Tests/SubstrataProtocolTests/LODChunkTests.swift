import Testing
@testable import SubstrataProtocol

/// The server's merged far-away models (upstream shared/LODChunk.cpp).
@Suite("LOD chunks")
struct LODChunkTests {
    /// A zstd frame holding `bytes` uncompressed (one raw block), as any zstd decoder reads it.
    static func zstdFrame(_ bytes: [UInt8]) -> [UInt8] {
        precondition(bytes.count < 1 << 17)
        var out: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
        out.append(0xA0) // Single segment, 4-byte content size.
        let n = UInt32(bytes.count)
        out += [UInt8(n & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n >> 16 & 0xFF), UInt8(n >> 24)]
        let header = n << 3 | 1 // Last block, raw.
        out += [UInt8(header & 0xFF), UInt8(header >> 8 & 0xFF), UInt8(header >> 16 & 0xFF)]
        return out + bytes
    }

    static func materialBytes(_ materials: [LODChunk.Material]) -> [UInt8] {
        var w = BinaryWriter()
        for m in materials { for f in m.floats { w.writeFloat(f) } }
        return w.bytes
    }

    static let brick = LODChunk.Material(textureMatrix: SIMD4(2, 0, 0, 2), emission: 0, roughness: 0.7, metallic: 0,
                                         linearColour: SIMD3(0.6, 0.1, 0.05), flags: 2, arrayImageIndex: 3)
    static let glass = LODChunk.Material(roughness: 0.1, metallic: 0.5, linearColour: SIMD3(0.2, 0.3, 0.9))

    static var chunk: LODChunk {
        LODChunk(coords: SIMD3(-3, 7, 0), meshURL: "chunk_128_-3_7_123.bmesh",
                 combinedArrayTextureURL: "chunk_array_texture_-3_7_q128_456.basis",
                 compressedMatInfo: zstdFrame(materialBytes([brick, glass])), needsRebuild: false)
    }

    /// Upstream `LODChunk::writeToStream`, written out by hand.
    static var upstreamBytes: [UInt8] {
        let c = chunk
        var body = BinaryWriter()
        body.writeInt32(-3); body.writeInt32(7); body.writeInt32(0)
        body.writeString(c.meshURL)
        body.writeString(c.combinedArrayTextureURL)
        body.writeUInt32(UInt32(c.compressedMatInfo.count))
        body.writeBytes(c.compressedMatInfo)
        body.writeUInt32(0)
        var w = BinaryWriter()
        w.writeUInt32(1)
        w.writeUInt32(UInt32(8 + body.bytes.count))
        w.writeBytes(body.bytes)
        return w.bytes
    }

    @Test func readsUpstreamLayout() throws {
        var r = BinaryReader(Self.upstreamBytes)
        let read = try LODChunk.read(from: &r)
        #expect(read == Self.chunk)
        #expect(r.isAtEnd)
        var w = BinaryWriter()
        read.write(to: &w)
        #expect(w.bytes == Self.upstreamBytes)
    }

    @Test func skipsFieldsAddedLater() throws {
        var bytes = Self.upstreamBytes
        bytes += [9, 9, 9, 9]
        let size = UInt32(bytes.count)
        bytes.replaceSubrange(4..<8, with: [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 24)])
        bytes += [0xAB] // The next message.
        var r = BinaryReader(bytes)
        #expect(try LODChunk.read(from: &r) == Self.chunk)
        #expect(r.remaining == 1)
    }

    @Test func rejectsSillySizes() {
        var bytes = Self.upstreamBytes
        bytes.replaceSubrange(4..<8, with: [4, 0, 0, 0])
        var r = BinaryReader(bytes)
        #expect(throws: (any Error).self) { try LODChunk.read(from: &r) }
    }

    @Test func decodesMaterials() throws {
        let materials = try Self.chunk.materials()
        #expect(materials == [Self.brick, Self.glass])
        #expect(materials[0].hasTexture)
        #expect(!materials[1].hasTexture)
        #expect(try LODChunk(coords: .zero).materials().isEmpty)
    }

    @Test func messagesDecodeToChunks() throws {
        for type in [MessageID.lODChunkInitialSend, MessageID.lODChunkUpdatedMessage] {
            let message = try ServerMessage.decode(RawMessage(type: type, body: Self.upstreamBytes))
            #expect(message == .lodChunk(Self.chunk))
        }
    }

    @Test func objectsBelongToTheSquareUnderTheirCentre() {
        #expect(LODChunk.coords(of: SIMD3(0, 0, 50)) == SIMD3(0, 0, 0))
        #expect(LODChunk.coords(of: SIMD3(127.9, 128, 0)) == SIMD3(0, 1, 0))
        #expect(LODChunk.coords(of: SIMD3(-0.1, -128.1, 0)) == SIMD3(-1, -2, 0))
        #expect(LODChunk(coords: SIMD3(-1, 2, 0)).centre == SIMD3(-64, 320, 0))
    }
}
