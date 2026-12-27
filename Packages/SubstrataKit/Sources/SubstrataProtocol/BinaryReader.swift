import Foundation

public enum BinaryReaderError: Error, Equatable, CustomStringConvertible {
    /// The data ended before a value could be read.
    case endOfData(needed: Int, available: Int)
    /// A length-prefixed string was longer than the caller allows.
    case stringTooLong(length: Int, max: Int)
    /// A field held a value that does not make sense (for example a bad size field).
    case invalidValue(String)

    public var description: String {
        switch self {
        case let .endOfData(needed, available): "unexpected end of data: needed \(needed) bytes, \(available) left"
        case let .stringTooLong(length, max): "string length \(length) is over the limit of \(max)"
        case let .invalidValue(why): why
        }
    }
}

/// Reads values in Substrata's wire format: little-endian integers and IEEE floats,
/// and strings as a UInt32 byte count followed by the bytes (glare-core `InStream`).
public struct BinaryReader: Sendable {
    public let bytes: [UInt8]
    public private(set) var offset: Int

    public init(_ bytes: [UInt8], offset: Int = 0) {
        self.bytes = bytes
        self.offset = offset
    }

    public init(_ data: Data) {
        self.init([UInt8](data))
    }

    public var remaining: Int { bytes.count - offset }
    public var isAtEnd: Bool { offset >= bytes.count }

    private func need(_ count: Int) throws {
        guard count >= 0, remaining >= count else {
            throw BinaryReaderError.endOfData(needed: count, available: remaining)
        }
    }

    public mutating func readInteger<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T {
        let size = MemoryLayout<T>.size
        try need(size)
        var value: T = 0
        for i in 0..<size {
            value |= T(truncatingIfNeeded: bytes[offset + i]) << (8 * i)
        }
        offset += size
        return value
    }

    public mutating func readUInt8() throws -> UInt8 { try readInteger() }
    public mutating func readUInt32() throws -> UInt32 { try readInteger() }
    public mutating func readInt32() throws -> Int32 { try readInteger() }
    public mutating func readUInt64() throws -> UInt64 { try readInteger() }

    public mutating func readFloat() throws -> Float { Float(bitPattern: try readUInt32()) }
    public mutating func readDouble() throws -> Double { Double(bitPattern: try readUInt64()) }

    public mutating func readBytes(_ count: Int) throws -> [UInt8] {
        try need(count)
        let slice = Array(bytes[offset..<(offset + count)])
        offset += count
        return slice
    }

    public mutating func skip(_ count: Int) throws {
        try need(count)
        offset += count
    }

    /// Reads a UInt32 byte length then that many bytes, decoded as UTF-8.
    /// Invalid UTF-8 is replaced rather than rejected, as upstream treats strings as raw bytes.
    public mutating func readString(maxLength: Int = WireProtocol.maxStringLength) throws -> String {
        let length = Int(try readUInt32())
        guard length <= maxLength else {
            throw BinaryReaderError.stringTooLong(length: length, max: maxLength)
        }
        let raw = try readBytes(length)
        return String(decoding: raw, as: UTF8.self)
    }

    public mutating func readVec3d() throws -> SIMD3<Double> {
        let x = try readDouble()
        let y = try readDouble()
        let z = try readDouble()
        return SIMD3(x, y, z)
    }

    public mutating func readVec2d() throws -> SIMD2<Double> {
        let x = try readDouble()
        let y = try readDouble()
        return SIMD2(x, y)
    }

    public mutating func readVec3f() throws -> SIMD3<Float> {
        let x = try readFloat()
        let y = try readFloat()
        let z = try readFloat()
        return SIMD3(x, y, z)
    }

    public mutating func readUID() throws -> UID { UID(try readUInt64()) }
    public mutating func readUserID() throws -> UserID { UserID(try readUInt32()) }
    public mutating func readParcelID() throws -> ParcelID { ParcelID(try readUInt32()) }

    /// Reads a UInt32 element count, checked against `max` before anything is allocated.
    public mutating func readCount(max: Int, of what: String) throws -> Int {
        let count = Int(try readUInt32())
        guard count <= max else { throw BinaryReaderError.invalidValue("too many \(what): \(count)") }
        return count
    }

    /// Reads a UInt32 element count (at most `max`), then that many elements.
    public mutating func readArray<T>(max: Int, of what: String, _ element: (inout BinaryReader) throws -> T) throws -> [T] {
        let count = try readCount(max: max, of: what)
        var result: [T] = []
        result.reserveCapacity(count)
        for _ in 0..<count { result.append(try element(&self)) }
        return result
    }
}
