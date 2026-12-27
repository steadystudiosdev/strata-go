import Testing
@testable import SubstrataProtocol

@Suite("Binary reader and writer")
struct BinaryCodecTests {
    @Test func integersAreLittleEndian() throws {
        var w = BinaryWriter()
        w.writeUInt32(0x0403_0201)
        w.writeInt32(-2)
        w.writeUInt64(0x0807_0605_0403_0201)
        #expect(w.bytes == [1, 2, 3, 4, 0xFE, 0xFF, 0xFF, 0xFF, 1, 2, 3, 4, 5, 6, 7, 8])

        var r = BinaryReader(w.bytes)
        #expect(try r.readUInt32() == 0x0403_0201)
        #expect(try r.readInt32() == -2)
        #expect(try r.readUInt64() == 0x0807_0605_0403_0201)
        #expect(r.isAtEnd)
    }

    @Test func floatsRoundTripBitForBit() throws {
        var w = BinaryWriter()
        let values: [Double] = [0, -0.0, 1.5, .pi, .infinity, -.greatestFiniteMagnitude]
        for v in values { w.writeDouble(v); w.writeFloat(Float(v)) }
        var r = BinaryReader(w.bytes)
        for v in values {
            #expect(try r.readDouble().bitPattern == v.bitPattern)
            #expect(try r.readFloat().bitPattern == Float(v).bitPattern)
        }
    }

    @Test func stringsAreLengthPrefixedUTF8() throws {
        var w = BinaryWriter()
        w.writeString("héllo")
        #expect(w.bytes == [6, 0, 0, 0, 0x68, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F])
        var r = BinaryReader(w.bytes)
        #expect(try r.readString() == "héllo")
    }

    @Test func stringOverLimitThrows() throws {
        var w = BinaryWriter()
        w.writeString("abcdef")
        var r = BinaryReader(w.bytes)
        #expect(throws: BinaryReaderError.stringTooLong(length: 6, max: 5)) {
            try r.readString(maxLength: 5)
        }
    }

    @Test func readingPastTheEndThrows() {
        var r = BinaryReader([1, 2, 3])
        #expect(throws: BinaryReaderError.endOfData(needed: 4, available: 3)) {
            try r.readUInt32()
        }
    }

    @Test func patchUInt32OverwritesInPlace() {
        var w = BinaryWriter()
        w.writeUInt32(0)
        w.writeUInt32(0)
        w.patchUInt32(0xAABB_CCDD, at: 4)
        #expect(w.bytes == [0, 0, 0, 0, 0xDD, 0xCC, 0xBB, 0xAA])
    }

    @Test func messageHeaderRejectsBadLengths() {
        #expect(throws: BinaryReaderError.self) { try MessageHeader(type: 1, length: 7).validate() }
        #expect(throws: BinaryReaderError.self) { try MessageHeader(type: 1, length: 1_000_001).validate() }
        #expect(throws: Never.self) {
            try MessageHeader(type: MessageID.objectInitialSendCompressed, length: 50_000_000).validate()
        }
    }

    @Test func worldSettingsSkipsFieldsFromNewerServers() throws {
        // A v9 record with 4 unknown trailing bytes must still decode, and leave the
        // reader just past the record.
        var settings = WorldSettings()
        settings.sunPhi = 2
        var w = BinaryWriter()
        settings.write(to: &w)
        var bytes = w.bytes
        bytes[0] = 9
        bytes.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF])
        let size = UInt32(bytes.count)
        bytes.replaceSubrange(4..<8, with: [UInt8(size & 0xFF), UInt8(size >> 8 & 0xFF), 0, 0])
        bytes.append(0x7F)

        var r = BinaryReader(bytes)
        let decoded = try WorldSettings.read(from: &r)
        #expect(decoded == settings)
        #expect(try r.readUInt8() == 0x7F)
    }
}
