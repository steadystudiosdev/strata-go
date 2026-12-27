/// A world object or avatar id (upstream `UID`, a UInt64).
public struct UID: Hashable, Sendable, CustomStringConvertible {
    public var value: UInt64
    public init(_ value: UInt64) { self.value = value }

    /// Upstream `UID::invalidUID()`.
    public static let invalid = UID(.max)
    public var isValid: Bool { self != .invalid }
    public var description: String { isValid ? String(value) : "invalid" }
}

/// A user account id (upstream `UserID`, a UInt32).
public struct UserID: Hashable, Sendable, CustomStringConvertible {
    public var value: UInt32
    public init(_ value: UInt32) { self.value = value }

    /// Upstream `UserID::invalidUserID()`.
    public static let invalid = UserID(.max)
    public var isValid: Bool { self != .invalid }
    public var description: String { isValid ? String(value) : "invalid" }
}

/// A land parcel id (upstream `ParcelID`, a UInt32).
public struct ParcelID: Hashable, Sendable, CustomStringConvertible {
    public var value: UInt32
    public init(_ value: UInt32) { self.value = value }

    public static let invalid = ParcelID(.max)
    public var isValid: Bool { self != .invalid }
    public var description: String { isValid ? String(value) : "invalid" }
}

/// Seconds since 1970 UTC (upstream glare-core `TimeStamp`).
public struct TimeStamp: Hashable, Sendable {
    /// Upstream `TIMESTAMP_SERIALISATION_VERSION`.
    static let serialisationVersion: UInt32 = 1

    public var secondsSince1970: UInt64
    public init(secondsSince1970: UInt64) { self.secondsSince1970 = secondsSince1970 }

    public static func read(from reader: inout BinaryReader) throws -> TimeStamp {
        let version = try reader.readUInt32()
        guard version == serialisationVersion else {
            throw BinaryReaderError.invalidValue("TimeStamp: unhandled version \(version)")
        }
        return TimeStamp(secondsSince1970: try reader.readUInt64())
    }

    public func write(to writer: inout BinaryWriter) {
        writer.writeUInt32(Self.serialisationVersion)
        writer.writeUInt64(secondsSince1970)
    }
}
