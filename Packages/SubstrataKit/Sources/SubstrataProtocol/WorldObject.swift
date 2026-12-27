import Foundation

/// One object in a world: a model, a voxel group, a light, a web view and so on
/// (upstream `WorldObject`, network form from shared/WorldObject.cpp `writeToNetworkStream`).
public struct WorldObject: Hashable, Sendable, Identifiable {
    /// What kind of object it is. Unknown values from newer servers are kept as they are.
    public struct ObjectType: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
        public var rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let generic = ObjectType(rawValue: 0)
        public static let hypercard = ObjectType(rawValue: 1)
        public static let voxelGroup = ObjectType(rawValue: 2)
        public static let spotlight = ObjectType(rawValue: 3)
        public static let webView = ObjectType(rawValue: 4)
        public static let video = ObjectType(rawValue: 5)
        public static let text = ObjectType(rawValue: 6)
        public static let portal = ObjectType(rawValue: 7)
        public static let seat = ObjectType(rawValue: 8)
        public static let gearItem = ObjectType(rawValue: 9)
        public static let splat = ObjectType(rawValue: 10)

        public var description: String {
            switch self {
            case .generic: "generic"
            case .hypercard: "hypercard"
            case .voxelGroup: "voxel group"
            case .spotlight: "spotlight"
            case .webView: "web view"
            case .video: "video"
            case .text: "text"
            case .portal: "portal"
            case .seat: "seat"
            case .gearItem: "gear item"
            case .splat: "splat"
            default: "type \(rawValue)"
            }
        }
    }

    /// Settings that only some object types have (upstream `WorldObject::TypeData`).
    public enum TypeData: Hashable, Sendable {
        case none
        case spotlight(coneStartAngle: Float, coneEndAngle: Float)
        case seat(upperLegAngle: Float, lowerLegAngle: Float, upperArmAngle: Float, lowerArmAngle: Float)
        case gearItem(id: UInt64)
    }

    public static let maxURLLength = 1000
    public static let maxScriptLength = 100_000
    public static let maxContentLength = 10_000
    public static let maxMaterials = 2048
    public static let maxVoxelDataSize = 1_000_000

    public var uid: UID
    public var type: ObjectType = .generic
    public var modelURL = ""
    public var materials: [WorldMaterial] = []
    public var lightmapURL = ""
    public var script = ""
    /// Text for hypercards and text objects, description for gear items.
    public var content = ""
    /// A web page or substrata URL to open when used. For gear items, the item name.
    public var targetURL = ""
    public var audioSourceURL = ""
    public var audioVolume: Float = 1

    public var position: SIMD3<Double> = .zero
    /// Rotation as an axis and an angle in radians.
    public var axis: SIMD3<Float> = SIMD3(0, 0, 1)
    public var angle: Float = 0
    public var scale: SIMD3<Float> = SIMD3(repeating: 1)

    public var createdTime = TimeStamp(secondsSince1970: 0)
    public var lastModifiedTime = TimeStamp(secondsSince1970: 0)
    public var creatorID: UserID = .invalid
    public var flags: UInt32 = 0
    public var creatorName = ""

    /// Object-space bounding box.
    public var boundsMin: SIMD3<Float> = .zero
    public var boundsMax: SIMD3<Float> = .zero
    /// 0 to 2.
    public var maxModelLODLevel: Int32 = 0
    /// Compressed voxel data, for voxel groups only.
    public var compressedVoxels: [UInt8] = []

    public var mass: Float = 50
    public var friction: Float = 0.5
    public var restitution: Float = 0.2
    public var physicsOwnerID: UInt32 = .max
    public var lastPhysicsOwnershipChangeGlobalTime: Double = 0
    public var centreOfMassOffset: SIMD3<Float> = .zero
    /// Index ranges in the LOD chunk mesh: opaque (batch 0) and transparent (batch 1) triangles.
    public var chunkBatch0: Range<UInt32> = 0..<0
    public var chunkBatch1: Range<UInt32> = 0..<0
    public var typeData: TypeData = .none
    public var groupID: UID = .invalid

    public var id: UID { uid }

    public init(uid: UID) { self.uid = uid }

    /// Reads an object whose UID comes first (upstream `readWorldObjectFromNetworkStreamGivenUID`,
    /// after `readUIDFromStream`). Fields that later protocol versions added are read only if
    /// the message has more bytes, so `r` must end where the object ends.
    public static func read(from r: inout BinaryReader) throws -> WorldObject {
        var ob = WorldObject(uid: try r.readUID())
        ob.type = ObjectType(rawValue: try r.readUInt32())
        ob.modelURL = try r.readString(maxLength: maxURLLength)

        let materialCount = try r.readCount(max: maxMaterials, of: "materials")
        ob.materials.reserveCapacity(materialCount)
        for _ in 0..<materialCount {
            ob.materials.append(try WorldMaterial.read(from: &r))
        }

        ob.lightmapURL = try r.readString(maxLength: maxURLLength)
        ob.script = try r.readString(maxLength: maxScriptLength)
        ob.content = try r.readString(maxLength: maxContentLength)
        ob.targetURL = try r.readString(maxLength: maxURLLength)
        ob.audioSourceURL = try r.readString(maxLength: maxURLLength)
        ob.audioVolume = try r.readFloat()

        ob.position = try r.readVec3d()
        ob.axis = try r.readVec3f()
        ob.angle = try r.readFloat()
        ob.scale = try r.readVec3f()

        ob.createdTime = try TimeStamp.read(from: &r)
        ob.lastModifiedTime = try TimeStamp.read(from: &r)
        ob.creatorID = try r.readUserID()
        ob.flags = try r.readUInt32()
        ob.creatorName = try r.readString(maxLength: 10_000)

        ob.boundsMin = try r.readVec3f()
        ob.boundsMax = try r.readVec3f()
        ob.maxModelLODLevel = try r.readInt32()

        if ob.type == .voxelGroup {
            let size = try r.readCount(max: maxVoxelDataSize, of: "voxel bytes")
            ob.compressedVoxels = try r.readBytes(size)
        }

        // Fields added in later versions, present when the message has room for them.
        if !r.isAtEnd {
            ob.mass = try r.readFloat()
            ob.friction = try r.readFloat()
            ob.restitution = try r.readFloat()
        }
        if !r.isAtEnd { ob.physicsOwnerID = try r.readUInt32() }
        if !r.isAtEnd { ob.lastPhysicsOwnershipChangeGlobalTime = try r.readDouble() }
        if !r.isAtEnd { ob.centreOfMassOffset = try r.readVec3f() }
        if !r.isAtEnd {
            let s0 = try r.readUInt32(), e0 = try r.readUInt32()
            let s1 = try r.readUInt32(), e1 = try r.readUInt32()
            ob.chunkBatch0 = s0..<max(s0, e0)
            ob.chunkBatch1 = s1..<max(s1, e1)
        }
        if !r.isAtEnd {
            ob.typeData = try readTypeData(for: ob.type, from: &r)
        } else {
            ob.typeData = defaultTypeData(for: ob.type)
        }
        if !r.isAtEnd { ob.groupID = try r.readUID() }

        ob.sanitise()
        return ob
    }

    /// Writes the object as upstream `WorldObject::writeToNetworkStream` does.
    public func write(to w: inout BinaryWriter) {
        w.writeUID(uid)
        w.writeUInt32(type.rawValue)
        w.writeString(modelURL)
        w.writeUInt32(UInt32(materials.count))
        for m in materials { m.write(to: &w) }
        w.writeString(lightmapURL)
        w.writeString(script)
        w.writeString(content)
        w.writeString(targetURL)
        w.writeString(audioSourceURL)
        w.writeFloat(audioVolume)
        w.writeVec3d(position)
        w.writeVec3f(axis)
        w.writeFloat(angle)
        w.writeVec3f(scale)
        createdTime.write(to: &w)
        lastModifiedTime.write(to: &w)
        w.writeUserID(creatorID)
        w.writeUInt32(flags)
        w.writeString(creatorName)
        w.writeVec3f(boundsMin)
        w.writeVec3f(boundsMax)
        w.writeInt32(maxModelLODLevel)
        if type == .voxelGroup {
            w.writeUInt32(UInt32(compressedVoxels.count))
            w.writeBytes(compressedVoxels)
        }
        w.writeFloat(mass)
        w.writeFloat(friction)
        w.writeFloat(restitution)
        w.writeUInt32(physicsOwnerID)
        w.writeDouble(lastPhysicsOwnershipChangeGlobalTime)
        w.writeVec3f(centreOfMassOffset)
        w.writeUInt32(chunkBatch0.lowerBound)
        w.writeUInt32(chunkBatch0.upperBound)
        w.writeUInt32(chunkBatch1.lowerBound)
        w.writeUInt32(chunkBatch1.upperBound)
        writeTypeData(to: &w)
        w.writeUID(groupID)
    }

    /// Same clean-up upstream does after reading: no NaNs in the transform or bounds.
    private mutating func sanitise() {
        if !(position.x.isFinite && position.y.isFinite && position.z.isFinite) { position = .zero }
        if !(axis.x.isFinite && axis.y.isFinite && axis.z.isFinite) { axis = SIMD3(1, 0, 0) }
        if !angle.isFinite { angle = 0 }
        let boundsFinite = [boundsMin.x, boundsMin.y, boundsMin.z, boundsMax.x, boundsMax.y, boundsMax.z].allSatisfy(\.isFinite)
        if !boundsFinite { boundsMin = .zero; boundsMax = .zero }
        maxModelLODLevel = Swift.min(Swift.max(maxModelLODLevel, 0), 2)
    }

    private static func readTypeData(for type: ObjectType, from r: inout BinaryReader) throws -> TypeData {
        let length = Int(try r.readUInt32())
        guard length <= r.remaining else {
            throw BinaryReaderError.endOfData(needed: length, available: r.remaining)
        }
        let start = r.offset
        var data = TypeData.none
        switch type {
        case .spotlight where length >= 8:
            let a = try r.readFloat(), b = try r.readFloat()
            data = .spotlight(coneStartAngle: a, coneEndAngle: b)
        case .seat where length >= 16:
            let a = try r.readFloat(), b = try r.readFloat(), c = try r.readFloat(), d = try r.readFloat()
            data = .seat(upperLegAngle: a, lowerLegAngle: b, upperArmAngle: c, lowerArmAngle: d)
        case .gearItem where length >= 8:
            data = .gearItem(id: try r.readUInt64())
        default:
            data = defaultTypeData(for: type)
        }
        // Skip anything a newer server added.
        let read = r.offset - start
        if read < length { try r.skip(length - read) }
        return data
    }

    /// Upstream `setWorldObjectPerTypeDataDefaults`.
    static func defaultTypeData(for type: ObjectType) -> TypeData {
        switch type {
        case .spotlight: .spotlight(coneStartAngle: 0.317560429291521, coneEndAngle: 0.451026811796262)
        case .seat: .seat(upperLegAngle: 1.57, lowerLegAngle: 1.57, upperArmAngle: 2.65, lowerArmAngle: 0.1)
        case .gearItem: .gearItem(id: UID.invalid.value)
        default: .none
        }
    }

    private func writeTypeData(to w: inout BinaryWriter) {
        // As upstream, only the data that matches the object's type is written.
        switch typeData {
        case let .spotlight(a, b) where type == .spotlight:
            w.writeUInt32(8)
            w.writeFloat(a); w.writeFloat(b)
        case let .seat(a, b, c, d) where type == .seat:
            w.writeUInt32(16)
            w.writeFloat(a); w.writeFloat(b); w.writeFloat(c); w.writeFloat(d)
        case let .gearItem(id) where type == .gearItem:
            w.writeUInt32(8)
            w.writeUInt64(id)
        default:
            w.writeUInt32(0)
        }
    }
}

/// An object moved, turned or was resized (`ObjectTransformUpdate`).
public struct ObjectTransformUpdate: Hashable, Sendable {
    public var uid: UID
    public var position: SIMD3<Double>
    public var axis: SIMD3<Float>
    public var angle: Float
    public var scale: SIMD3<Float>
    /// The avatar whose client moved it, if the server says (protocol 36 and later).
    /// Upstream clients ignore updates that they sent themselves.
    public var senderAvatarUID: UInt32?

    public init(uid: UID, position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float, scale: SIMD3<Float>, senderAvatarUID: UInt32? = nil) {
        self.uid = uid
        self.position = position
        self.axis = axis
        self.angle = angle
        self.scale = scale
        self.senderAvatarUID = senderAvatarUID
    }
}

/// A moving object's place and motion from the client simulating it (upstream
/// `ObjectPhysicsTransformUpdate`): vehicles being driven, and other dynamic objects.
public struct ObjectPhysicsTransform: Hashable, Sendable {
    public var uid: UID
    public var position: SIMD3<Double>
    /// x, y, z, w.
    public var rotation: SIMD4<Float>
    public var linearVelocity: SIMD3<Float>
    public var angularVelocity: SIMD3<Float>
    /// The avatar whose client sent it; the server adds this.
    public var senderAvatarUID: UInt32?
    /// The sender's clock (server time) when sent.
    public var clientTime: Double

    public init(uid: UID, position: SIMD3<Double>, rotation: SIMD4<Float>, linearVelocity: SIMD3<Float> = .zero,
                angularVelocity: SIMD3<Float> = .zero, senderAvatarUID: UInt32? = nil, clientTime: Double) {
        self.uid = uid
        self.position = position
        self.rotation = rotation
        self.linearVelocity = linearVelocity
        self.angularVelocity = angularVelocity
        self.senderAvatarUID = senderAvatarUID
        self.clientTime = clientTime
    }

    /// The rotation as upstream's axis and angle (`Quatf::toAxisAndAngle`).
    public var axisAngle: (axis: SIMD3<Float>, angle: Float) {
        var q = rotation
        let n = (q * q).sum().squareRoot()
        if n > 0 { q /= n }
        if q.w < 0 { q = -q }
        let s = (1 - q.w * q.w).squareRoot()
        guard s > 1e-6 else { return (SIMD3(0, 0, 1), 0) }
        return (SIMD3(q.x, q.y, q.z) / s, 2 * acos(min(q.w, 1)))
    }

    /// Upstream `Quatf::fromAxisAndAngle`.
    public static func rotation(axis: SIMD3<Float>, angle: Float) -> SIMD4<Float> {
        let length = (axis * axis).sum().squareRoot()
        guard length > 0 else { return SIMD4(0, 0, 0, 1) }
        let s = sin(angle / 2) / length
        return SIMD4(axis.x * s, axis.y * s, axis.z * s, cos(angle / 2))
    }
}
