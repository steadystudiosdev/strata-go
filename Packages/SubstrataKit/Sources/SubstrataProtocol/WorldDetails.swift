/// Name, owner and description of the world the client is in.
/// Wire format follows upstream `shared/WorldDetails.cpp` (serialisation version 1).
public struct WorldDetails: Hashable, Sendable {
    static let serialisationVersion: UInt32 = 1
    static let maxNameLength = 1_000
    static let maxDescriptionLength = 10_000

    public var ownerID: UserID
    public var createdTime: TimeStamp
    public var name: String
    public var description: String

    public init(ownerID: UserID, createdTime: TimeStamp, name: String, description: String) {
        self.ownerID = ownerID
        self.createdTime = createdTime
        self.name = name
        self.description = description
    }

    public static func read(from reader: inout BinaryReader) throws -> WorldDetails {
        let start = reader.offset
        _ = try reader.readUInt32() // version
        let bufferSize = Int(try reader.readUInt32())
        guard bufferSize >= 8, bufferSize <= 1_000_000 else {
            throw BinaryReaderError.invalidValue("WorldDetails: bad buffer size \(bufferSize)")
        }
        let ownerID = try reader.readUserID()
        let createdTime = try TimeStamp.read(from: &reader)
        let name = try reader.readString(maxLength: maxNameLength)
        let description = try reader.readString(maxLength: maxDescriptionLength)
        let details = WorldDetails(ownerID: ownerID, createdTime: createdTime, name: name, description: description)
        // Skip fields added by newer servers.
        let read = reader.offset - start
        if read < bufferSize { try reader.skip(bufferSize - read) }
        return details
    }

    public func write(to writer: inout BinaryWriter) {
        let start = writer.count
        writer.writeUInt32(Self.serialisationVersion)
        writer.writeUInt32(0)
        writer.writeUserID(ownerID)
        createdTime.write(to: &writer)
        writer.writeString(name)
        writer.writeString(description)
        writer.patchUInt32(UInt32(writer.count - start), at: start + 4)
    }
}
