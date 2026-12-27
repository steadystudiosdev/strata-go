import Testing
import SubstrataTestFixtures
@testable import SubstrataProtocol

/// Avatar and chat messages (roadmap Phase 7) checked against bytes from the upstream C++
/// writers in shared/Avatar.cpp, shared/GearItem.cpp and shared/GestureSettings.cpp.
@Suite("Avatar messages")
struct AvatarMessageTests {
    /// The avatar settings make_fixtures.cpp writes (`sampleAvatar`).
    static var sampleSettings: AvatarSettings {
        var skin = WorldMaterial()
        skin.colour = SIMD3(0.2, 0.4, 0.6)
        skin.colourTextureURL = "skin_png_123.png"
        return AvatarSettings(
            modelURL: "xbot_glb_3242545562312850498.bmesh",
            materials: [skin, WorldMaterial()],
            preObjectToWorldMatrix: [1, 0, 0, 0, 0, 0, 1, 0, 0, -1, 0, 0, 0, 0, 0, 1]
        )
    }

    static func checkSample(_ avatar: Avatar) {
        #expect(avatar.uid == UID(42))
        #expect(avatar.name == "Zoë")
        #expect(avatar.position == SIMD3(10.5, -20.25, 1.75))
        #expect(avatar.rotation == SIMD3(0, 0.25, 1.5))
        #expect(avatar.settings == sampleSettings)
        #expect(avatar.isChatBot)
        #expect(avatar.equippedGear.itemCount == 1)
    }

    @Test func botsShowARobotFaceAfterTheirName() {
        #expect(Avatar(uid: UID(1), name: "Ada", flags: Avatar.chatBotFlag).displayName == "Ada 🤖")
        #expect(Avatar(uid: UID(2), name: "Ada").displayName == "Ada")
        #expect(Avatar(uid: UID(3)).displayName == "Anonymous")
        #expect(Avatar(uid: UID(4), flags: Avatar.chatBotFlag).displayName == "Anonymous 🤖")
    }

    @Test(arguments: ["msg_avatar_created", "msg_avatar_is_here", "msg_avatar_full_update"])
    func avatarRoundTrips(fixture: String) throws {
        let bytes = try GoldenFixtures.bytes(fixture)
        let raw = try RawMessage(framed: bytes)
        let avatar: Avatar
        switch try ServerMessage.decode(raw) {
        case .avatarCreated(let a) where fixture == "msg_avatar_created": avatar = a
        case .avatarIsHere(let a) where fixture == "msg_avatar_is_here": avatar = a
        case .avatarFullUpdate(let a) where fixture == "msg_avatar_full_update": avatar = a
        case let other:
            Issue.record("unexpected \(other)")
            return
        }
        Self.checkSample(avatar)

        // Writing it back gives the C++ bytes, gear included.
        var w = BinaryWriter()
        avatar.write(to: &w)
        #expect(RawMessage(type: raw.type, body: w.bytes).framed == bytes)
        if fixture == "msg_avatar_full_update" {
            #expect(ClientMessage.avatarFullUpdate(avatar).framed == bytes)
        }
    }

    @Test func olderServerLeavesOutFlagsAndGear() throws {
        guard case .avatarCreated(let avatar) = try GoldenFixtureTests.decode("msg_avatar_created_old") else {
            Issue.record("not avatarCreated")
            return
        }
        #expect(avatar.name == "Zoë")
        #expect(avatar.settings == Self.sampleSettings)
        #expect(avatar.flags == 0)
        #expect(avatar.equippedGear == .none)
    }

    @Test func avatarDestroyed() throws {
        #expect(try GoldenFixtureTests.decode("msg_avatar_destroyed") == .avatarDestroyed(UID(42)))
    }

    @Test func createAvatarEncodesLikeUpstream() throws {
        let avatar = Avatar(uid: UID(42), position: SIMD3(1, 2, 3.5), rotation: SIMD3(0, 1.25, 0.5))
        #expect(ClientMessage.createAvatar(avatar).framed == (try GoldenFixtures.bytes("msg_create_avatar")))
    }

    @Test func avatarTransformUpdateEncodesLikeTheServer() throws {
        // Clients and the server write AvatarTransformUpdate the same way.
        let update = AvatarTransformUpdate(avatarUID: UID(99), position: SIMD3(1, 2, 3), rotation: SIMD3(0.1, 0.2, 0.3), animStateAndInputFlags: 5)
        #expect(ClientMessage.avatarTransformUpdate(update).framed == (try GoldenFixtures.bytes("msg_avatar_transform_update")))
    }

    @Test func chatEncodesLikeUpstream() throws {
        #expect(ClientMessage.chat("hello from the phone 👋").framed == (try GoldenFixtures.bytes("msg_chat_send")))
    }

    @Test func badGearSizeIsRefused() {
        var w = BinaryWriter()
        w.writeUInt32(1)
        w.writeUInt32(4) // smaller than its own header
        var r = BinaryReader(w.bytes)
        #expect(throws: BinaryReaderError.self) { _ = try EquippedGear.read(from: &r) }
    }

    // MARK: Gestures

    /// As upstream GUIClient::performGestureOnOurAvatar writes it: UID, name, URL, flags, start time.
    @Test func gestureMessagesEncodeAsUpstream() throws {
        let gesture = AvatarGesture(name: "Waving 1", flags: AvatarGesture.loop, startGlobalTime: 1234.5)
        #expect(gesture.url == "Waving 1.subanim")
        var w = BinaryWriter()
        w.writeUID(UID(7))
        w.writeString("Waving 1")
        w.writeString("Waving 1.subanim")
        w.writeUInt32(2)
        w.writeDouble(1234.5)
        #expect(ClientMessage.avatarPerformGesture(UID(7), gesture).raw == RawMessage(type: MessageID.avatarPerformGesture, body: w.bytes))
        #expect(try ServerMessage.decode(RawMessage(type: MessageID.avatarPerformGesture, body: w.bytes)) == .avatarPerformGesture(UID(7), gesture))

        var stop = BinaryWriter()
        stop.writeUID(UID(7))
        #expect(ClientMessage.avatarStopGesture(UID(7)).raw == RawMessage(type: MessageID.avatarStopGesture, body: stop.bytes))
        #expect(try ServerMessage.decode(RawMessage(type: MessageID.avatarStopGesture, body: stop.bytes)) == .avatarStopGesture(UID(7)))
    }

    /// Upstream `UserUsedObjectMessage` and `UserTouchedObjectMessage`: just the object's UID.
    @Test func usingAndTouchingObjects() {
        var w = BinaryWriter()
        w.writeUID(UID(42))
        #expect(ClientMessage.userUsedObject(UID(42)).raw == RawMessage(type: 6500, body: w.bytes))
        #expect(ClientMessage.userTouchedObject(UID(42)).raw == RawMessage(type: 6501, body: w.bytes))
    }

    /// Upstream `UserMovedNearToAvatar` (1200) and `UserMovedAwayFromAvatar` (1201): the other
    /// avatar's UID.
    @Test func movingNearAndAwayFromAvatars() {
        var w = BinaryWriter()
        w.writeUID(UID(9))
        #expect(ClientMessage.userMovedNearToAvatar(UID(9)).raw == RawMessage(type: 1200, body: w.bytes))
        #expect(ClientMessage.userMovedAwayFromAvatar(UID(9)).raw == RawMessage(type: 1201, body: w.bytes))
    }

    /// An extension adds a flags word after the sender; upstream servers leave it off.
    @Test func privateChatFlag() throws {
        var w = BinaryWriter()
        w.writeString("Tutor")
        w.writeString("Hi there")
        w.writeUID(UID(5))
        let old = try ServerMessage.decode(RawMessage(type: MessageID.chatMessageID, body: w.bytes))
        #expect(old == .chat(ChatMessage(senderName: "Tutor", text: "Hi there", senderAvatarUID: UID(5))))
        var priv = w
        priv.writeUInt32(1)
        let p = try ServerMessage.decode(RawMessage(type: MessageID.chatMessageID, body: priv.bytes))
        #expect(p == .chat(ChatMessage(senderName: "Tutor", text: "Hi there", senderAvatarUID: UID(5), isPrivate: true)))
        var pub = w
        pub.writeUInt32(0)
        let q = try ServerMessage.decode(RawMessage(type: MessageID.chatMessageID, body: pub.bytes))
        #expect(q == old)
    }

    /// Older clients send only the name; upstream then plays "<name>.subanim".
    @Test func gestureFromAnOlderClient() throws {
        var w = BinaryWriter()
        w.writeUID(UID(3))
        w.writeString("Clapping")
        guard case let .avatarPerformGesture(uid, g) = try ServerMessage.decode(RawMessage(type: MessageID.avatarPerformGesture, body: w.bytes)) else {
            Issue.record("not a gesture")
            return
        }
        #expect(uid == UID(3))
        #expect(g == AvatarGesture(name: "Clapping", url: "Clapping.subanim", flags: 0, startGlobalTime: 0))
    }

    @Test func defaultGesturesAsUpstream() {
        #expect(AvatarGesture.defaults.count == 14)
        let waving = AvatarGesture.defaults.first { $0.gesture.name == "Waving 2" }
        #expect(waving?.gesture.flags == 0)
        #expect(waving?.length == 3.1833334)
        let dancing = AvatarGesture.defaults.first { $0.gesture.name == "Dancing" }
        #expect(dancing?.gesture.flags == AvatarGesture.animateHead | AvatarGesture.loop)
    }
}
