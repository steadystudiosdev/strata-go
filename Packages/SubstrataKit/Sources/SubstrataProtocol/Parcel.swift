/// A piece of land in a world (upstream `Parcel`, network form from shared/Parcel.cpp
/// `writeParcelToNetworkStream`). Parcels are quadrilaterals in the x-y plane with z bounds.
///
/// The fields added in protocol 32 (flags), 33 (spawn point) and 45 (title) are always
/// read, since this client speaks protocol 60 and the server writes for the client's version.
public struct Parcel: Hashable, Sendable, Identifiable {
    public static let maxDescriptionLength = 10_000
    public static let maxTitleLength = 1000

    public var id: ParcelID
    public var ownerID: UserID = .invalid
    public var createdTime = TimeStamp(secondsSince1970: 0)
    public var description = ""
    public var adminIDs: [UserID] = []
    public var writerIDs: [UserID] = []
    public var childParcelIDs: [ParcelID] = []
    public var allWriteable = false
    /// The four corners, in order around the parcel, in metres.
    public var vertices: [SIMD2<Double>] = Array(repeating: .zero, count: 4)
    /// Lowest and highest z, in metres.
    public var zBounds: SIMD2<Double> = .zero
    public var auctionIDs: [UInt32] = []
    public var flags: UInt32 = 0
    public var spawnPoint: SIMD3<Double> = .zero
    public var title = ""
    public var ownerName = ""
    public var adminNames: [String] = []
    public var writerNames: [String] = []

    public init(id: ParcelID) { self.id = id }

    /// Centre of the four corners.
    public var centre: SIMD2<Double> { vertices.reduce(SIMD2<Double>.zero, +) / Double(vertices.count) }

    /// Is the point inside the parcel's outline (ignoring z)?
    public func contains(_ p: SIMD2<Double>) -> Bool {
        // Even-odd rule; works for any simple quadrilateral.
        var inside = false
        var j = vertices.count - 1
        for i in vertices.indices {
            let a = vertices[i], b = vertices[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    public static func read(from r: inout BinaryReader) throws -> Parcel {
        var p = Parcel(id: try r.readParcelID())
        p.ownerID = try r.readUserID()
        p.createdTime = try TimeStamp.read(from: &r)
        p.description = try r.readString(maxLength: maxDescriptionLength)

        p.adminIDs = try r.readArray(max: 100_000, of: "admin ids") { try $0.readUserID() }
        p.writerIDs = try r.readArray(max: 100_000, of: "writer ids") { try $0.readUserID() }
        p.childParcelIDs = try r.readArray(max: 100_000, of: "child parcel ids") { try $0.readParcelID() }
        p.allWriteable = try r.readUInt32() != 0

        var vertices: [SIMD2<Double>] = []
        for _ in 0..<4 { vertices.append(try r.readVec2d()) }
        p.vertices = vertices
        p.zBounds = try r.readVec2d()
        p.auctionIDs = try r.readArray(max: 100_000, of: "auction ids") { try $0.readUInt32() }
        p.flags = try r.readUInt32()
        p.spawnPoint = try r.readVec3d()
        p.title = try r.readString(maxLength: maxTitleLength)

        p.ownerName = try r.readString(maxLength: 10_000)
        p.adminNames = try r.readArray(max: 1000, of: "admin names") { try $0.readString(maxLength: 1000) }
        p.writerNames = try r.readArray(max: 1000, of: "writer names") { try $0.readString(maxLength: 1000) }
        return p
    }

    public func write(to w: inout BinaryWriter) {
        w.writeParcelID(id)
        w.writeUserID(ownerID)
        createdTime.write(to: &w)
        w.writeString(description)
        w.writeUInt32(UInt32(adminIDs.count)); adminIDs.forEach { w.writeUserID($0) }
        w.writeUInt32(UInt32(writerIDs.count)); writerIDs.forEach { w.writeUserID($0) }
        w.writeUInt32(UInt32(childParcelIDs.count)); childParcelIDs.forEach { w.writeParcelID($0) }
        w.writeUInt32(allWriteable ? 1 : 0)
        for i in 0..<4 { w.writeVec2d(i < vertices.count ? vertices[i] : .zero) }
        w.writeVec2d(zBounds)
        w.writeUInt32(UInt32(auctionIDs.count)); auctionIDs.forEach { w.writeUInt32($0) }
        w.writeUInt32(flags)
        w.writeVec3d(spawnPoint)
        w.writeString(title)
        w.writeString(ownerName)
        w.writeUInt32(UInt32(adminNames.count)); adminNames.forEach { w.writeString($0) }
        w.writeUInt32(UInt32(writerNames.count)); writerNames.forEach { w.writeString($0) }
    }
}
