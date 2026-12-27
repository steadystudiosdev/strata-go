import SubstrataProtocol

/// The client's copy of a world: every parcel, the objects it has been sent so far, and the
/// avatars of everyone here (our own included, once the server has created it).
/// Feed it decoded server messages with `apply(_:)`. Same rules as upstream
/// gui_client/ClientThread.cpp.
public struct WorldState: Sendable {
    public private(set) var objects: [UID: WorldObject] = [:] { didSet { contentRevision &+= 1 } }
    /// Goes up whenever `objects` or `lodChunks` change, so a view can tell cheaply that
    /// neither has and skip looking through them all again.
    public private(set) var contentRevision = 0
    public private(set) var parcels: [ParcelID: Parcel] = [:]
    /// The server's merged far-away models, by square (`LODChunk.coords`). Empty when the
    /// server doesn't build them.
    public private(set) var lodChunks: [SIMD3<Int32>: LODChunk] = [:] { didSet { contentRevision &+= 1 } }
    public private(set) var avatars: [UID: Avatar] = [:]
    /// Each avatar's latest animation state and input flags, from `avatarTransformUpdate`.
    public private(set) var avatarAnimStates: [UID: UInt32] = [:]
    /// The gesture each avatar is performing, if any.
    public private(set) var avatarGestures: [UID: AvatarGesture] = [:]
    /// The vehicle each avatar is riding, and in which seat (0 drives).
    public private(set) var avatarVehicles: [UID: Riding] = [:]
    /// When each object last moved by physics, by the sender's clock, with its velocity, so
    /// views can carry it on smoothly between updates.
    public private(set) var objectMotion: [UID: ObjectPhysicsTransform] = [:]

    public struct Riding: Hashable, Sendable {
        public var vehicle: UID
        public var seat: UInt32
        public init(vehicle: UID, seat: UInt32) {
            self.vehicle = vehicle
            self.seat = seat
        }
    }

    /// Our own avatar. Transform updates we sent ourselves come back from the server and are ignored.
    public var ownAvatarUID: UID?

    public init(ownAvatarUID: UID? = nil) {
        self.ownAvatarUID = ownAvatarUID
    }

    /// What a message changed.
    public struct Change: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let objects = Change(rawValue: 1)
        public static let parcels = Change(rawValue: 2)
        /// Someone arrived, left, or changed name or looks.
        public static let avatars = Change(rawValue: 4)
        /// An avatar moved.
        public static let avatarTransforms = Change(rawValue: 8)
        /// A vehicle or other dynamic object moved by physics. Frequent: views move it on
        /// their own each frame rather than redrawing everything.
        public static let objectMotion = Change(rawValue: 16)
        /// A far-away chunk model arrived or was rebuilt.
        public static let lodChunks = Change(rawValue: 32)
    }

    /// Applies one message. Messages that are not about objects or parcels change nothing.
    @discardableResult
    public mutating func apply(_ message: ServerMessage) -> Change {
        switch message {
        case let .objectInitialSend(ob), let .objectCreated(ob):
            // An object can be sent again when an area is queried twice. Keep the copy we have,
            // since later updates have already been applied to it.
            guard objects[ob.uid] == nil else { return [] }
            objects[ob.uid] = SummonedVehicle.drawnLocally(ob)
            return .objects

        case let .objectFullUpdate(ob):
            guard objects[ob.uid] != nil else { return [] }
            objects[ob.uid] = SummonedVehicle.drawnLocally(ob)
            return .objects

        case let .objectDestroyed(uid):
            objectMotion[uid] = nil
            return objects.removeValue(forKey: uid) == nil ? [] : .objects

        case let .objectTransformUpdate(update):
            if let own = ownAvatarUID, update.senderAvatarUID == UInt32(truncatingIfNeeded: own.value) {
                return []
            }
            guard var ob = objects[update.uid] else { return [] }
            ob.position = update.position
            ob.axis = update.axis
            ob.angle = update.angle
            ob.scale = update.scale
            objects[update.uid] = ob
            return .objects

        case let .objectPhysicsTransformUpdate(update):
            // Only from the client simulating it, as upstream, and never our own coming back.
            guard var ob = objects[update.uid], let sender = update.senderAvatarUID else { return [] }
            if let own = ownAvatarUID, sender == UInt32(truncatingIfNeeded: own.value) { return [] }
            guard ob.physicsOwnerID == sender || ob.physicsOwnerID == .max else { return [] }
            setPhysicsTransform(&ob, update)
            objects[update.uid] = ob
            return .objectMotion

        case let .objectPhysicsOwnershipTaken(uid, owner, time, _):
            guard var ob = objects[uid], time > ob.lastPhysicsOwnershipChangeGlobalTime else { return [] }
            ob.physicsOwnerID = owner
            ob.lastPhysicsOwnershipChangeGlobalTime = time
            objects[uid] = ob
            return []

        case let .avatarEnteredVehicle(avatar, vehicle, seat):
            guard avatar != ownAvatarUID, avatars[avatar] != nil else { return [] }
            let riding = Riding(vehicle: vehicle, seat: seat)
            guard avatarVehicles[avatar] != riding else { return [] }
            avatarVehicles[avatar] = riding
            return .avatars

        case let .avatarExitedVehicle(avatar):
            guard avatar != ownAvatarUID else { return [] }
            return avatarVehicles.removeValue(forKey: avatar) == nil ? [] : .avatars

        case let .parcelCreated(parcel):
            parcels[parcel.id] = parcel
            return .parcels

        case let .parcelFullUpdate(parcel):
            guard parcels[parcel.id] != nil else { return [] }
            parcels[parcel.id] = parcel
            return .parcels

        case let .parcelDestroyed(id):
            return parcels.removeValue(forKey: id) == nil ? [] : .parcels

        case let .lodChunk(chunk):
            guard lodChunks[chunk.coords] != chunk else { return [] }
            lodChunks[chunk.coords] = chunk
            return .lodChunks

        case let .avatarCreated(avatar), let .avatarIsHere(avatar):
            // Upstream keeps the copy it has: for our own avatar it may be newer than this message.
            guard avatars[avatar.uid] == nil else { return [] }
            avatars[avatar.uid] = avatar
            return .avatars

        case let .avatarFullUpdate(avatar):
            guard avatars[avatar.uid] != nil else { return [] }
            avatars[avatar.uid] = avatar
            return .avatars

        case let .avatarPerformGesture(uid, gesture):
            guard avatars[uid] != nil, avatarGestures[uid] != gesture else { return [] }
            avatarGestures[uid] = gesture
            return .avatars

        case let .avatarStopGesture(uid):
            return avatarGestures.removeValue(forKey: uid) == nil ? [] : .avatars

        case let .avatarDestroyed(uid):
            avatarAnimStates[uid] = nil
            avatarVehicles[uid] = nil
            avatarGestures[uid] = nil
            return avatars.removeValue(forKey: uid) == nil ? [] : .avatars

        case let .avatarTransformUpdate(update):
            guard var avatar = avatars[update.avatarUID] else { return [] }
            avatar.position = update.position
            avatar.rotation = update.rotation
            avatars[update.avatarUID] = avatar
            avatarAnimStates[update.avatarUID] = update.animStateAndInputFlags
            return .avatarTransforms

        case let .parcelList(list):
            for parcel in list { parcels[parcel.id] = parcel }
            return list.isEmpty ? [] : .parcels

        case let .summonObject(uid, position, axis, angle, sender):
            // Ours comes back too; we moved it already.
            if let own = ownAvatarUID, sender == UInt32(truncatingIfNeeded: own.value) { return [] }
            return summon(uid, position: position, axis: axis, angle: angle)

        default:
            return []
        }
    }

    /// Moves an object we simulate ourselves (a vehicle we drive), without anyone being told.
    /// Puts a summoned vehicle where it was summoned to, as upstream: it jumps there, and
    /// whatever motion it had is forgotten.
    @discardableResult
    public mutating func summon(_ uid: UID, position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float) -> Change {
        guard var ob = objects[uid] else { return [] }
        ob.position = position
        ob.axis = axis
        ob.angle = angle
        objects[uid] = ob
        objectMotion[uid] = nil
        return [.objects, .objectMotion]
    }

    public mutating func moveLocally(_ update: ObjectPhysicsTransform) {
        guard var ob = objects[update.uid] else { return }
        setPhysicsTransform(&ob, update)
        objects[update.uid] = ob
    }

    /// Marks an object as simulated by `owner` from `time` on, as upstream
    /// `takePhysicsOwnershipOfObject` does locally.
    public mutating func setPhysicsOwner(_ uid: UID, owner: UInt32, time: Double) {
        objects[uid]?.physicsOwnerID = owner
        objects[uid]?.lastPhysicsOwnershipChangeGlobalTime = time
    }

    private mutating func setPhysicsTransform(_ ob: inout WorldObject, _ update: ObjectPhysicsTransform) {
        ob.position = update.position
        let (axis, angle) = update.axisAngle
        ob.axis = axis
        ob.angle = angle
        objectMotion[update.uid] = update
    }

    /// Everyone here except us, nearest first when a position is given, else by name.
    public func otherAvatars(nearestTo position: SIMD3<Double>? = nil) -> [Avatar] {
        let others = avatars.values.filter { $0.uid != ownAvatarUID }
        if let position {
            return others.sorted {
                let a = $0.position - position, b = $1.position - position
                return (a * a).sum() < (b * b).sum()
            }
        }
        return others.sorted { ($0.name.lowercased(), $0.uid.value) < ($1.name.lowercased(), $1.uid.value) }
    }

    /// The parcel under a point, if any.
    public func parcel(at point: SIMD2<Double>) -> Parcel? {
        parcels.values.first { $0.contains(point) }
    }

    /// The x-y box around every parcel, or nil when there are none.
    public var parcelBounds: (min: SIMD2<Double>, max: SIMD2<Double>)? {
        var lo = SIMD2<Double>(repeating: .infinity)
        var hi = SIMD2<Double>(repeating: -.infinity)
        for parcel in parcels.values {
            for v in parcel.vertices {
                lo = pointwiseMin(lo, v)
                hi = pointwiseMax(hi, v)
            }
        }
        return lo.x <= hi.x ? (lo, hi) : nil
    }
}
