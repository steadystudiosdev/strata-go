/// A chat line from the server.
public struct ChatMessage: Hashable, Sendable {
    public var senderName: String
    public var text: String
    /// Present when the server says which avatar sent it.
    public var senderAvatarUID: UID?
    /// Only we can see it: a private conversation with an AI avatar (the trailing flags word's
    /// `privateFlag`, an extension that upstream servers don't send).
    public var isPrivate: Bool

    /// Upstream `Protocol::CHAT_MESSAGE_FLAG_PRIVATE`.
    public static let privateFlag: UInt32 = 0x1

    public init(senderName: String, text: String, senderAvatarUID: UID? = nil, isPrivate: Bool = false) {
        self.senderName = senderName
        self.text = text
        self.senderAvatarUID = senderAvatarUID
        self.isPrivate = isPrivate
    }
}

/// Another avatar moved (`AvatarTransformUpdate`).
public struct AvatarTransformUpdate: Hashable, Sendable {
    public var avatarUID: UID
    public var position: SIMD3<Double>
    /// Roll, pitch, heading in radians, as upstream `Avatar::rotation`.
    public var rotation: SIMD3<Float>
    /// Low 8 bits: animation state. Bits 16 and up: physics input flags.
    public var animStateAndInputFlags: UInt32

    public init(avatarUID: UID, position: SIMD3<Double>, rotation: SIMD3<Float>, animStateAndInputFlags: UInt32) {
        self.avatarUID = avatarUID
        self.position = position
        self.rotation = rotation
        self.animStateAndInputFlags = animStateAndInputFlags
    }

    public var animState: UInt32 { animStateAndInputFlags & 0xFF }
    public var physicsInputFlags: UInt32 { animStateAndInputFlags >> 16 }
}

/// The server accepted a login (`LoggedInMessageID`).
public struct LoggedInUser: Hashable, Sendable {
    public var userID: UserID
    public var username: String
    /// How the user's avatar looks. The client sends these back in `avatarFullUpdate`.
    public var avatarSettings: AvatarSettings
    /// Upstream `User::flags` (bit 1: world gardener, and so on). 0 from servers that leave it out.
    public var userFlags: UInt32
    /// What the user's avatar wears, kept encoded.
    public var equippedGear: EquippedGear

    public init(
        userID: UserID,
        username: String,
        avatarSettings: AvatarSettings = AvatarSettings(),
        userFlags: UInt32 = 0,
        equippedGear: EquippedGear = .none
    ) {
        self.userID = userID
        self.username = username
        self.avatarSettings = avatarSettings
        self.userFlags = userFlags
        self.equippedGear = equippedGear
    }

    /// Upstream ClientThread.cpp `LoggedInMessageID`: settings, then optional flags, gesture
    /// settings (skipped: this client has no gestures yet) and gear.
    static func read(from r: inout BinaryReader) throws -> LoggedInUser {
        let userID = try r.readUserID()
        let username = try r.readString()
        let settings = try AvatarSettings.read(from: &r)
        let flags: UInt32 = try r.remaining >= 4 ? r.readUInt32() : 0
        if !r.isAtEnd {
            // Gesture settings: version, size of the whole block, then the settings.
            let start = r.offset
            _ = try r.readUInt32()
            let size = Int(try r.readUInt32())
            guard (8...1_000_000).contains(size) else {
                throw BinaryReaderError.invalidValue("GestureSettings: bad size \(size)")
            }
            try r.skip(size - (r.offset - start))
        }
        let gear: EquippedGear = try r.isAtEnd ? .none : EquippedGear.read(from: &r)
        return LoggedInUser(userID: userID, username: username, avatarSettings: settings, userFlags: flags, equippedGear: gear)
    }
}

/// Messages the server sends on an updates connection that this client understands so far.
/// Anything else comes through as `.unhandled` so the connection keeps going;
/// later phases move cases out of `.unhandled` as they are implemented.
public enum ServerMessage: Hashable, Sendable {
    case timeSync(globalTime: Double)
    case pong
    case chat(ChatMessage)
    case info(String)
    case error(String)
    case serverAdmin(String)
    case worldSettings(WorldSettings, isInitialSend: Bool, senderAvatarUID: UID?)
    case worldDetails(WorldDetails)
    case avatarTransformUpdate(AvatarTransformUpdate)
    /// A new avatar joined (including, after `createAvatar`, our own).
    case avatarCreated(Avatar)
    /// An avatar that was already here when we connected.
    case avatarIsHere(Avatar)
    /// An avatar changed its name, looks or gear. Its position is in the message too.
    case avatarFullUpdate(Avatar)
    /// An avatar left.
    case avatarDestroyed(UID)
    /// An avatar started a gesture (ours included: the server sends it to everyone).
    case avatarPerformGesture(UID, AvatarGesture)
    case avatarStopGesture(UID)
    case allObjectsSent
    /// Sent after a successful `logIn`, or on connect if the server recognises the client.
    case loggedIn(LoggedInUser)
    case loggedOut
    /// Sent after a successful `signUp`; the new user is also logged in.
    case signedUp(userID: UserID, username: String)

    /// An object sent in answer to `queryObjectsInAABB` or `queryObjects`. It may already be known.
    case objectInitialSend(WorldObject)
    /// Someone made a new object.
    case objectCreated(WorldObject)
    /// An object changed. Replaces the whole object.
    case objectFullUpdate(WorldObject)
    case objectDestroyed(UID)
    case objectTransformUpdate(ObjectTransformUpdate)
    /// A vehicle or other dynamic object moved, simulated by someone's client.
    case objectPhysicsTransformUpdate(ObjectPhysicsTransform)
    /// A client took over simulating an object, or renewed its hold (`renewal`).
    case objectPhysicsOwnershipTaken(UID, ownerAvatarUID: UInt32, globalTime: Double, renewal: Bool)
    /// Someone got on a vehicle; sent again every few seconds while they ride.
    case avatarEnteredVehicle(avatar: UID, vehicle: UID, seat: UInt32)
    case avatarExitedVehicle(UID)
    /// Someone summoned their vehicle to them: it jumps there (`senderAvatarUID` summoned it).
    case summonObject(UID, position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float, senderAvatarUID: UInt32)
    /// What became of an object we asked to create: `result` 0 for success (then `uid` is
    /// its new UID), 1 not logged in, 2 server read-only, 3 no permission. `token` is the
    /// UID we sent. Protocol 55 and later.
    case createObjectResponse(result: UInt32, token: UInt64, uid: UID, error: String)

    /// A new parcel, or every parcel when connecting with a client older than protocol 42.
    case parcelCreated(Parcel)
    case parcelFullUpdate(Parcel)
    case parcelDestroyed(ParcelID)
    /// Every parcel in the world, in answer to `queryParcels`.
    case parcelList([Parcel])
    /// A merged far-away model of one 128 m square: sent for every chunk on connecting
    /// (`LODChunkInitialSend`), and again whenever the server rebuilds one (`LODChunkUpdatedMessage`).
    case lodChunk(LODChunk)

    /// The server wants the file at this URL, which an avatar or object we sent refers to.
    /// Answered by uploading it on a connection of its own (`ResourceUpload`).
    case getFile(url: String)

    case unhandled(RawMessage)
    /// A message of a known type whose body could not be read. Made by the connection, not `decode`.
    case undecodable(RawMessage, reason: String)

    /// Decodes a message, unpacking the compressed containers (`ObjectInitialSendCompressed`,
    /// `ParcelInitialSendCompressed`) into the messages inside them. A message inside a container
    /// that can't be read comes back as `.undecodable`; the others are still returned.
    public static func decodeAll(_ message: RawMessage) throws -> [ServerMessage] {
        switch message.type {
        case MessageID.objectInitialSendCompressed:
            var r = BinaryReader(message.body)
            let size = try r.readUInt64()
            guard size <= 300_000_000 else {
                throw BinaryReaderError.invalidValue("ObjectInitialSendCompressed: decompressed size \(size) is too large")
            }
            let data = try Zstd.decompress(try r.readBytes(r.remaining), maxOutput: Int(size))
            return try unpack(data, allowedType: MessageID.objectInitialSend, container: "ObjectInitialSendCompressed")

        case MessageID.parcelInitialSendCompressed:
            let data = try Zstd.decompress(message.body, maxOutput: 300_000_000)
            return try unpack(data, allowedType: MessageID.parcelCreated, container: "ParcelInitialSendCompressed")

        default:
            return [try decode(message)]
        }
    }

    /// Splits decompressed data into framed messages of one type, as upstream ClientThread.cpp does.
    static func unpack(_ data: [UInt8], allowedType: UInt32, container: String) throws -> [ServerMessage] {
        var messages: [ServerMessage] = []
        var offset = 0
        while offset < data.count {
            var r = BinaryReader(data, offset: offset)
            let type = try r.readUInt32()
            let length = Int(try r.readUInt32())
            guard type == allowedType else {
                throw BinaryReaderError.invalidValue("\(container): unexpected message type \(type) inside")
            }
            guard length >= WireProtocol.messageHeaderSize, length <= WireProtocol.maxMessageSize,
                  offset + length <= data.count else {
                throw BinaryReaderError.invalidValue("\(container): bad message length \(length)")
            }
            let raw = RawMessage(type: type, body: Array(data[(offset + WireProtocol.messageHeaderSize)..<(offset + length)]))
            do {
                messages.append(try decode(raw))
            } catch {
                messages.append(.undecodable(raw, reason: String(describing: error)))
            }
            offset += length
        }
        return messages
    }

    public static func decode(_ message: RawMessage) throws -> ServerMessage {
        var r = BinaryReader(message.body)
        switch message.type {
        case MessageID.timeSyncMessage:
            return .timeSync(globalTime: try r.readDouble())

        case MessageID.pongMessage:
            return .pong

        case MessageID.allObjectsSent:
            return .allObjectsSent

        case MessageID.chatMessageID:
            let name = try r.readString()
            let text = try r.readString()
            let sender: UID? = try r.isAtEnd ? nil : r.readUID()
            // Servers predating private chat don't send the flags.
            let flags: UInt32 = try r.isAtEnd ? 0 : r.readUInt32()
            return .chat(ChatMessage(senderName: name, text: text, senderAvatarUID: sender,
                                     isPrivate: flags & ChatMessage.privateFlag != 0))

        case MessageID.infoMessageID:
            return .info(try r.readString())

        case MessageID.errorMessageID:
            return .error(try r.readString())

        case MessageID.serverAdminMessageID:
            return .serverAdmin(try r.readString())

        case MessageID.worldSettingsInitialSendMessage:
            return .worldSettings(try WorldSettings.read(from: &r), isInitialSend: true, senderAvatarUID: nil)

        case MessageID.worldSettingsUpdate:
            let settings = try WorldSettings.read(from: &r)
            let sender: UID? = try r.isAtEnd ? nil : r.readUID()
            return .worldSettings(settings, isInitialSend: false, senderAvatarUID: sender)

        case MessageID.worldDetailsInitialSendMessage:
            return .worldDetails(try WorldDetails.read(from: &r))

        case MessageID.avatarTransformUpdate:
            let uid = try r.readUID()
            let position = try r.readVec3d()
            let rotation = try r.readVec3f()
            let flags = try r.readUInt32()
            return .avatarTransformUpdate(AvatarTransformUpdate(avatarUID: uid, position: position, rotation: rotation, animStateAndInputFlags: flags))

        case MessageID.loggedInMessageID:
            return .loggedIn(try LoggedInUser.read(from: &r))

        case MessageID.avatarCreated:
            return .avatarCreated(try Avatar.read(from: &r))
        case MessageID.avatarIsHere:
            return .avatarIsHere(try Avatar.read(from: &r))
        case MessageID.avatarFullUpdate:
            return .avatarFullUpdate(try Avatar.read(from: &r))
        case MessageID.avatarDestroyed:
            return .avatarDestroyed(try r.readUID())
        case MessageID.avatarPerformGesture:
            let uid = try r.readUID()
            return .avatarPerformGesture(uid, try AvatarGesture.read(from: &r))
        case MessageID.avatarStopGesture:
            return .avatarStopGesture(try r.readUID())

        case MessageID.loggedOutMessageID:
            return .loggedOut

        case MessageID.signedUpMessageID:
            let userID = try r.readUserID()
            let username = try r.readString()
            return .signedUp(userID: userID, username: username)

        case MessageID.objectInitialSend:
            return .objectInitialSend(try WorldObject.read(from: &r))
        case MessageID.objectCreated:
            return .objectCreated(try WorldObject.read(from: &r))
        case MessageID.objectFullUpdate:
            return .objectFullUpdate(try WorldObject.read(from: &r))
        case MessageID.objectDestroyed:
            return .objectDestroyed(try r.readUID())

        case MessageID.objectPhysicsTransformUpdate:
            let uid = try r.readUID()
            let position = try r.readVec3d()
            let rotation = SIMD4(try r.readFloat(), try r.readFloat(), try r.readFloat(), try r.readFloat())
            let linear = try r.readVec3f()
            let angular = try r.readVec3f()
            let sender = try r.readUInt32()
            let time = try r.readDouble()
            return .objectPhysicsTransformUpdate(ObjectPhysicsTransform(
                uid: uid, position: position, rotation: rotation, linearVelocity: linear, angularVelocity: angular,
                senderAvatarUID: sender, clientTime: time))

        case MessageID.objectPhysicsOwnershipTaken:
            let uid = try r.readUID()
            let owner = try r.readUInt32()
            let time = try r.readDouble()
            let flags = try r.readUInt32()
            return .objectPhysicsOwnershipTaken(uid, ownerAvatarUID: owner, globalTime: time, renewal: flags & 1 != 0)

        case MessageID.avatarEnteredVehicle:
            let avatar = try r.readUID()
            let vehicle = try r.readUID()
            let seat = try r.readUInt32()
            _ = try r.readUInt32() // Flags: renewal.
            return .avatarEnteredVehicle(avatar: avatar, vehicle: vehicle, seat: seat)

        case MessageID.avatarExitedVehicle:
            return .avatarExitedVehicle(try r.readUID())

        case MessageID.summonObject:
            // Upstream SummonObjectMessageServerToClient, packed.
            let uid = try r.readUID()
            let position = try r.readVec3d()
            let axis = try r.readVec3f()
            let angle = try r.readFloat()
            let sender = try r.readUInt32()
            return .summonObject(uid, position: position, axis: axis, angle: angle, senderAvatarUID: sender)

        case MessageID.createObjectResponse:
            let result = try r.readUInt32()
            let token = try r.readUInt64()
            let uid = try r.readUID()
            let error = try r.readString()
            return .createObjectResponse(result: result, token: token, uid: uid, error: error)

        case MessageID.objectTransformUpdate:
            let uid = try r.readUID()
            let position = try r.readVec3d()
            let axis = try r.readVec3f()
            let angle = try r.readFloat()
            let scale = try r.readVec3f()
            let sender: UInt32? = try r.isAtEnd ? nil : r.readUInt32()
            return .objectTransformUpdate(ObjectTransformUpdate(
                uid: uid, position: position, axis: axis, angle: angle, scale: scale, senderAvatarUID: sender
            ))

        case MessageID.parcelCreated:
            return .parcelCreated(try Parcel.read(from: &r))
        case MessageID.parcelFullUpdate:
            return .parcelFullUpdate(try Parcel.read(from: &r))
        case MessageID.lODChunkInitialSend, MessageID.lODChunkUpdatedMessage:
            return .lodChunk(try LODChunk.read(from: &r))
        case MessageID.parcelDestroyed:
            return .parcelDestroyed(try r.readParcelID())
        case MessageID.parcelList:
            let count = try r.readUInt64()
            // Each parcel takes well over 100 bytes, so a count larger than the body is bad data.
            guard count <= UInt64(r.remaining / 100 + 1) else {
                throw BinaryReaderError.invalidValue("ParcelList: bad parcel count \(count)")
            }
            var parcels: [Parcel] = []
            parcels.reserveCapacity(Int(count))
            for _ in 0..<count { parcels.append(try Parcel.read(from: &r)) }
            return .parcelList(parcels)

        case MessageID.getFile:
            return .getFile(url: try r.readString())

        default:
            return .unhandled(message)
        }
    }
}

/// Messages this client sends on an updates connection.
public enum ClientMessage: Hashable, Sendable, CustomStringConvertible {
    /// Round-trip-time probe; the server answers with a pong. Protocol 48 and later.
    case ping
    /// A chat line from the logged-in user.
    case chat(String)
    /// Log in. The server replies with `loggedIn`, or an `error` message saying why not.
    case logIn(username: String, password: String)
    case logOut
    /// Create an account and log in. The server replies with `signedUp`, or an `error` message.
    case signUp(username: String, email: String, password: String)
    /// Ask for every object whose position is inside the box. The server sends the nearest to
    /// `cameraPosition` first, each as `objectInitialSend`.
    case queryObjectsInAABB(cameraPosition: SIMD3<Double>, lower: SIMD3<Float>, upper: SIMD3<Float>)
    /// Ask for the objects in some 200 m grid cells (see `WireProtocol.objectQueryCellWidth`).
    case queryObjects(cameraPosition: SIMD3<Double>, cells: [SIMD3<Int32>])
    /// Ask for every parcel. The server answers with one `parcelList`.
    case queryParcels
    /// Make our avatar, sent once after connecting. The server takes the uid from the handshake
    /// and the name from the logged-in account, and tells everyone with `avatarCreated`.
    case createAvatar(Avatar)
    /// Change our avatar's name tag, looks or gear (upstream sends this after logging in).
    case avatarFullUpdate(Avatar)
    /// Move our avatar. Upstream sends this ten times a second.
    case avatarTransformUpdate(AvatarTransformUpdate)
    /// Our avatar performs a gesture. The server uses our avatar whatever UID is sent.
    case avatarPerformGesture(UID, AvatarGesture)
    case avatarStopGesture(UID)
    /// We used the object (desktop's E key, or a tap), for its scripts' `onUserUsedObject`.
    case userUsedObject(UID)
    /// Our avatar touched the object, for its scripts' `onUserTouchedObject`.
    case userTouchedObject(UID)
    /// We take over simulating an object (a vehicle we drive), or renew our hold on it, which
    /// lasts 10 s (upstream `takePhysicsOwnershipOfObject`).
    case objectPhysicsOwnershipTaken(UID, ownerAvatarUID: UInt32, globalTime: Double, renewal: Bool)
    /// Where an object we simulate is now. The server ignores it unless the object is dynamic.
    case objectPhysicsTransformUpdate(ObjectPhysicsTransform)
    /// Our avatar got on a vehicle, or (`renewal`) is still on it, for anyone who arrived since.
    case avatarEnteredVehicle(avatar: UID, vehicle: UID, seat: UInt32, renewal: Bool)
    case avatarExitedVehicle(UID)
    /// Make a new object. The server gives it a UID, sends `objectCreated` to everyone, and
    /// answers with `createObjectResponse` carrying the object's `uid` field back as a token.
    case createObject(WorldObject)
    /// Bring a vehicle we summoned before to us (upstream `doMoveAndRotateObject` when
    /// summoning). Only its creator may, and only if it has the summoned flag.
    case summonObject(UID, position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float)
    /// We came within 6 m of another avatar (upstream `UserMovedNearToAvatar`), so an AI avatar
    /// can notice and greet us. Protocol 46 and later.
    case userMovedNearToAvatar(UID)
    /// We moved away again (upstream `UserMovedAwayFromAvatar`).
    case userMovedAwayFromAvatar(UID)

    public var raw: RawMessage {
        var w = BinaryWriter()
        let type: UInt32
        switch self {
        case .ping:
            type = MessageID.pingMessage
        case .chat(let text):
            type = MessageID.chatMessageID
            w.writeString(text)
        case let .logIn(username, password):
            type = MessageID.logInMessage
            w.writeString(username)
            w.writeString(password)
        case .logOut:
            type = MessageID.logOutMessage
        case let .signUp(username, email, password):
            type = MessageID.signUpMessage
            w.writeString(username)
            w.writeString(email)
            w.writeString(password)
        case let .queryObjectsInAABB(camera, lower, upper):
            type = MessageID.queryObjectsInAABB
            w.writeVec3d(camera)
            w.writeVec3f(lower)
            w.writeVec3f(upper)
        case let .queryObjects(camera, cells):
            type = MessageID.queryObjects
            w.writeVec3d(camera)
            w.writeUInt32(UInt32(cells.count))
            for cell in cells {
                w.writeInt32(cell.x); w.writeInt32(cell.y); w.writeInt32(cell.z)
            }
        case .queryParcels:
            type = MessageID.queryParcels
        case .createAvatar(let avatar):
            type = MessageID.createAvatar
            avatar.write(to: &w)
        case .avatarFullUpdate(let avatar):
            type = MessageID.avatarFullUpdate
            avatar.write(to: &w)
        case .avatarTransformUpdate(let update):
            type = MessageID.avatarTransformUpdate
            w.writeUID(update.avatarUID)
            w.writeVec3d(update.position)
            w.writeVec3f(update.rotation)
            w.writeUInt32(update.animStateAndInputFlags)
        case let .avatarPerformGesture(uid, gesture):
            type = MessageID.avatarPerformGesture
            w.writeUID(uid)
            gesture.write(to: &w)
        case .avatarStopGesture(let uid):
            type = MessageID.avatarStopGesture
            w.writeUID(uid)
        case .userUsedObject(let uid):
            type = MessageID.userUsedObjectMessage
            w.writeUID(uid)
        case .userTouchedObject(let uid):
            type = MessageID.userTouchedObjectMessage
            w.writeUID(uid)
        case let .objectPhysicsOwnershipTaken(uid, owner, time, renewal):
            type = MessageID.objectPhysicsOwnershipTaken
            w.writeUID(uid)
            w.writeUInt32(owner)
            w.writeDouble(time)
            w.writeUInt32(renewal ? 1 : 0)
        case .objectPhysicsTransformUpdate(let t):
            // Upstream's ObjectPhysicsTransformUpdateStruct, 80 bytes, packed.
            type = MessageID.objectPhysicsTransformUpdate
            w.writeUID(t.uid)
            w.writeVec3d(t.position)
            for i in 0 ..< 4 { w.writeFloat(t.rotation[i]) }
            w.writeVec3f(t.linearVelocity)
            w.writeVec3f(t.angularVelocity)
            w.writeDouble(t.clientTime)
        case let .avatarEnteredVehicle(avatar, vehicle, seat, renewal):
            type = MessageID.avatarEnteredVehicle
            w.writeUID(avatar)
            w.writeUID(vehicle)
            w.writeUInt32(seat)
            w.writeUInt32(renewal ? 1 : 0)
        case .avatarExitedVehicle(let uid):
            type = MessageID.avatarExitedVehicle
            w.writeUID(uid)
        case .createObject(let ob):
            type = MessageID.createObject
            ob.write(to: &w)
        case let .summonObject(uid, position, axis, angle):
            // Upstream SummonObjectMessageClientToServer, packed.
            type = MessageID.summonObject
            w.writeUID(uid)
            w.writeVec3d(position)
            w.writeVec3f(axis)
            w.writeFloat(angle)
        case .userMovedNearToAvatar(let uid):
            type = MessageID.userMovedNearToAvatar
            w.writeUID(uid)
        case .userMovedAwayFromAvatar(let uid):
            type = MessageID.userMovedAwayFromAvatar
            w.writeUID(uid)
        }
        return RawMessage(type: type, body: w.bytes)
    }

    public var framed: [UInt8] { raw.framed }

    /// Safe to log: never includes passwords.
    public var description: String {
        switch self {
        case .ping: "ping"
        case .chat: "chat"
        case .logIn(let username, _): "logIn(\(username))"
        case .logOut: "logOut"
        case .signUp(let username, _, _): "signUp(\(username))"
        case .queryObjectsInAABB: "queryObjectsInAABB"
        case .queryObjects(_, let cells): "queryObjects(\(cells.count) cells)"
        case .queryParcels: "queryParcels"
        case .createAvatar: "createAvatar"
        case .avatarFullUpdate: "avatarFullUpdate"
        case .avatarTransformUpdate: "avatarTransformUpdate"
        case .avatarPerformGesture(_, let gesture): "avatarPerformGesture(\(gesture.name))"
        case .avatarStopGesture: "avatarStopGesture"
        case .userUsedObject(let uid): "userUsedObject(\(uid))"
        case .userTouchedObject(let uid): "userTouchedObject(\(uid))"
        case .objectPhysicsOwnershipTaken(let uid, _, _, let renewal): "objectPhysicsOwnershipTaken(\(uid)\(renewal ? ", renewal" : ""))"
        case .objectPhysicsTransformUpdate(let t): "objectPhysicsTransformUpdate(\(t.uid))"
        case .avatarEnteredVehicle(_, let vehicle, let seat, _): "avatarEnteredVehicle(\(vehicle), seat \(seat))"
        case .avatarExitedVehicle: "avatarExitedVehicle"
        case .createObject(let ob): "createObject(\(ob.modelURL))"
        case .summonObject(let uid, _, _, _): "summonObject(\(uid))"
        case .userMovedNearToAvatar(let uid): "userMovedNearToAvatar(\(uid))"
        case .userMovedAwayFromAvatar(let uid): "userMovedAwayFromAvatar(\(uid))"
        }
    }
}
