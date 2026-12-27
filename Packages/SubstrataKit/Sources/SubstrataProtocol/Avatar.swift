/// How an avatar looks (upstream `AvatarSettings`, shared/Avatar.cpp).
public struct AvatarSettings: Hashable, Sendable {
    /// The avatar's model. Empty means the default avatar.
    public var modelURL: String = ""
    public var materials: [WorldMaterial] = []
    /// Upstream `pre_ob_to_world_matrix`, the 16 floats of a glare-core `Matrix4f` in the order
    /// they are stored (column by column). Turns the model y-up to z-up and puts its feet on the ground.
    public var preObjectToWorldMatrix: [Float] = AvatarSettings.identity

    public static let identity: [Float] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    /// Upstream caps the material count at 1024.
    static let maxMaterials = 1024

    public init(modelURL: String = "", materials: [WorldMaterial] = [], preObjectToWorldMatrix: [Float] = AvatarSettings.identity) {
        self.modelURL = modelURL
        self.materials = materials
        self.preObjectToWorldMatrix = preObjectToWorldMatrix
    }

    public static func read(from r: inout BinaryReader) throws -> AvatarSettings {
        var s = AvatarSettings()
        s.modelURL = try r.readString(maxLength: 10_000)
        s.materials = try r.readArray(max: maxMaterials, of: "avatar materials") { try WorldMaterial.read(from: &$0) }
        var matrix: [Float] = []
        matrix.reserveCapacity(16)
        for _ in 0..<16 { matrix.append(try r.readFloat()) }
        s.preObjectToWorldMatrix = matrix
        return s
    }

    public func write(to w: inout BinaryWriter) {
        w.writeString(modelURL)
        w.writeUInt32(UInt32(materials.count))
        for m in materials { m.write(to: &w) }
        precondition(preObjectToWorldMatrix.count == 16, "preObjectToWorldMatrix needs 16 floats")
        for f in preObjectToWorldMatrix { w.writeFloat(f) }
    }
}

/// Upstream `GearItems`: the clothes and accessories an avatar wears. This client does not draw
/// gear yet, so it keeps the length-prefixed block exactly as received and sends it back unchanged.
public struct EquippedGear: Hashable, Sendable {
    /// The whole block: version, size (of the whole block), item count, items.
    public var encoded: [UInt8]

    /// No gear, as upstream writes an empty `GearItems` (version 1).
    public static let none = EquippedGear(encoded: [1, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0])

    public init(encoded: [UInt8]) { self.encoded = encoded }

    /// The number of items, from the block's header.
    public var itemCount: Int {
        guard encoded.count >= 12 else { return 0 }
        return Int(encoded[8]) | Int(encoded[9]) << 8 | Int(encoded[10]) << 16 | Int(encoded[11]) << 24
    }

    /// Reads the block as upstream `readGearItemsFromStream` does, but keeps it encoded.
    public static func read(from r: inout BinaryReader) throws -> EquippedGear {
        let start = r.offset
        _ = try r.readUInt32() // version
        let size = Int(try r.readUInt32())
        guard (8...1_000_000).contains(size) else {
            throw BinaryReaderError.invalidValue("GearItems: bad size \(size)")
        }
        try r.skip(size - 8)
        var whole = BinaryReader(r.bytes, offset: start)
        return EquippedGear(encoded: try whole.readBytes(size))
    }
}

/// Someone in the world (upstream `Avatar`, network fields only).
public struct Avatar: Hashable, Sendable {
    public var uid: UID
    public var name: String
    /// Where the avatar's eyes are, in metres, z up (upstream sends the first-person camera position).
    public var position: SIMD3<Double>
    /// Roll, pitch, heading in radians, as upstream `Avatar::rotation`.
    public var rotation: SIMD3<Float>
    public var settings: AvatarSettings
    public var flags: UInt32
    public var equippedGear: EquippedGear

    /// Upstream `Avatar::CHATBOT_FLAG`.
    public static let chatBotFlag: UInt32 = 1
    public var isChatBot: Bool { flags & Self.chatBotFlag != 0 }

    /// Shown after a bot's name wherever names are listed, so bots read apart from people.
    public static let botMark = "🤖"
    /// The name to show: "Anonymous" when there is none, with `botMark` after a bot's.
    public var displayName: String { Self.displayName(name, isBot: isChatBot) }
    public static func displayName(_ name: String, isBot: Bool) -> String {
        let shown = name.isEmpty ? "Anonymous" : name
        return isBot ? "\(shown) \(botMark)" : shown
    }

    public init(
        uid: UID,
        name: String = "",
        position: SIMD3<Double> = .zero,
        rotation: SIMD3<Float> = .zero,
        settings: AvatarSettings = AvatarSettings(),
        flags: UInt32 = 0,
        equippedGear: EquippedGear = .none
    ) {
        self.uid = uid
        self.name = name
        self.position = position
        self.rotation = rotation
        self.settings = settings
        self.flags = flags
        self.equippedGear = equippedGear
    }

    /// Upstream `readAvatarFromNetworkStream`. Older servers leave out the flags and gear.
    public static func read(from r: inout BinaryReader) throws -> Avatar {
        let uid = try r.readUID()
        let name = try r.readString(maxLength: 10_000)
        let position = try r.readVec3d()
        let rotation = try r.readVec3f()
        let settings = try AvatarSettings.read(from: &r)
        let flags: UInt32 = try r.isAtEnd ? 0 : r.readUInt32()
        let gear: EquippedGear = try r.isAtEnd ? .none : EquippedGear.read(from: &r)
        return Avatar(uid: uid, name: name, position: position, rotation: rotation, settings: settings, flags: flags, equippedGear: gear)
    }

    /// Upstream `writeAvatarToNetworkStream`.
    public func write(to w: inout BinaryWriter) {
        w.writeUID(uid)
        w.writeString(name)
        w.writeVec3d(position)
        w.writeVec3f(rotation)
        settings.write(to: &w)
        w.writeUInt32(flags)
        w.writeBytes(equippedGear.encoded)
    }

    /// The direction the avatar faces, in radians around z (upstream `rotation.z`).
    public var heading: Float { rotation.z }
}
