import Foundation

/// Writes values in Substrata's wire format (glare-core `OutStream` with
/// network byte order turned off): little-endian integers and IEEE floats,
/// strings as a UInt32 byte count followed by the UTF-8 bytes.
public struct BinaryWriter: Sendable {
    public private(set) var bytes: [UInt8]

    public init(reservingCapacity capacity: Int = 64) {
        bytes = []
        bytes.reserveCapacity(capacity)
    }

    public var count: Int { bytes.count }

    public mutating func writeInteger<T: FixedWidthInteger>(_ value: T) {
        let size = MemoryLayout<T>.size
        for i in 0..<size {
            bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i)))
        }
    }

    public mutating func writeUInt8(_ value: UInt8) { bytes.append(value) }
    public mutating func writeUInt32(_ value: UInt32) { writeInteger(value) }
    public mutating func writeInt32(_ value: Int32) { writeInteger(value) }
    public mutating func writeUInt64(_ value: UInt64) { writeInteger(value) }

    public mutating func writeFloat(_ value: Float) { writeUInt32(value.bitPattern) }
    public mutating func writeDouble(_ value: Double) { writeUInt64(value.bitPattern) }

    public mutating func writeBytes<S: Sequence>(_ data: S) where S.Element == UInt8 {
        bytes.append(contentsOf: data)
    }

    public mutating func writeString(_ string: String) {
        let utf8 = Array(string.utf8)
        writeUInt32(UInt32(utf8.count))
        bytes.append(contentsOf: utf8)
    }

    public mutating func writeVec3d(_ v: SIMD3<Double>) {
        writeDouble(v.x); writeDouble(v.y); writeDouble(v.z)
    }

    public mutating func writeVec3f(_ v: SIMD3<Float>) {
        writeFloat(v.x); writeFloat(v.y); writeFloat(v.z)
    }

    public mutating func writeUID(_ uid: UID) { writeUInt64(uid.value) }
    public mutating func writeUserID(_ id: UserID) { writeUInt32(id.value) }
    public mutating func writeParcelID(_ id: ParcelID) { writeUInt32(id.value) }

    public mutating func writeVec2d(_ v: SIMD2<Double>) {
        writeDouble(v.x); writeDouble(v.y)
    }

    /// Overwrites four bytes at `index` with `value`, for length fields filled in after the body.
    public mutating func patchUInt32(_ value: UInt32, at index: Int) {
        precondition(index >= 0 && index + 4 <= bytes.count, "patchUInt32 out of range")
        for i in 0..<4 {
            bytes[index + i] = UInt8(truncatingIfNeeded: value >> (8 * i))
        }
    }
}
