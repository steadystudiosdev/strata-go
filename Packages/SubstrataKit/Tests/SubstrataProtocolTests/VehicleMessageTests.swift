import Testing
@testable import SubstrataProtocol

/// Riding vehicles: the messages as upstream's client and server write them.
@Suite("Vehicle messages")
struct VehicleMessageTests {
    static let transform = ObjectPhysicsTransform(
        uid: UID(9), position: SIMD3(1, 2, 3), rotation: SIMD4(0, 0, 0.6, 0.8),
        linearVelocity: SIMD3(4, 5, 0), angularVelocity: SIMD3(0, 0, 0.5), clientTime: 123.5)

    /// Upstream's `ObjectPhysicsTransformUpdateStruct`: 80 bytes, packed.
    @Test func transformUpdateIsUpstreamsStruct() throws {
        let raw = ClientMessage.objectPhysicsTransformUpdate(Self.transform).raw
        #expect(raw.type == 3016)
        #expect(raw.body.count == 80)
        var r = BinaryReader(raw.body)
        #expect(try r.readUID() == UID(9))
        #expect(try r.readVec3d() == SIMD3(1, 2, 3))
        #expect(try [r.readFloat(), r.readFloat(), r.readFloat(), r.readFloat()] == [0, 0, 0.6, 0.8])
    }

    /// The server adds the sender's avatar before the time.
    @Test func transformUpdateFromTheServer() throws {
        var w = BinaryWriter()
        w.writeUID(UID(9))
        w.writeVec3d(SIMD3(1, 2, 3))
        for f: Float in [0, 0, 0.6, 0.8] { w.writeFloat(f) }
        w.writeVec3f(SIMD3(4, 5, 0))
        w.writeVec3f(SIMD3(0, 0, 0.5))
        w.writeUInt32(77)
        w.writeDouble(123.5)
        var expected = Self.transform
        expected.senderAvatarUID = 77
        #expect(try ServerMessage.decode(RawMessage(type: 3016, body: w.bytes)) == .objectPhysicsTransformUpdate(expected))
    }

    @Test func ownershipAndBoarding() throws {
        let take = ClientMessage.objectPhysicsOwnershipTaken(UID(9), ownerAvatarUID: 5, globalTime: 10, renewal: true).raw
        #expect(take.type == 3013)
        #expect(try ServerMessage.decode(take) == .objectPhysicsOwnershipTaken(UID(9), ownerAvatarUID: 5, globalTime: 10, renewal: true))

        let board = ClientMessage.avatarEnteredVehicle(avatar: UID(5), vehicle: UID(9), seat: 1, renewal: false).raw
        #expect(board.type == 1100)
        #expect(board.body.count == 24)
        #expect(try ServerMessage.decode(board) == .avatarEnteredVehicle(avatar: UID(5), vehicle: UID(9), seat: 1))

        let leave = ClientMessage.avatarExitedVehicle(UID(5)).raw
        #expect(leave.type == 1101)
        #expect(try ServerMessage.decode(leave) == .avatarExitedVehicle(UID(5)))
    }

    @Test func rotationsAsAxisAndAngle() {
        let q = ObjectPhysicsTransform.rotation(axis: SIMD3(0, 0, 2), angle: 1)
        var t = Self.transform
        t.rotation = q
        let (axis, angle) = t.axisAngle
        #expect(abs(angle - 1) < 1e-5)
        #expect(abs(axis.z - 1) < 1e-5)
    }

    /// Summoning: upstream's packed SummonObjectMessageClientToServer, and the server's
    /// broadcast with the summoner's avatar after it.
    @Test func summoning() throws {
        let raw = ClientMessage.summonObject(UID(9), position: SIMD3(1, 2, 3), axis: SIMD3(0, 0, 1), angle: 0.5).raw
        #expect(raw.type == 3030)
        #expect(raw.body.count == 8 + 24 + 12 + 4)
        var w = BinaryWriter()
        w.writeBytes(raw.body)
        w.writeUInt32(77)
        #expect(try ServerMessage.decode(RawMessage(type: 3030, body: w.bytes))
                == .summonObject(UID(9), position: SIMD3(1, 2, 3), axis: SIMD3(0, 0, 1), angle: 0.5, senderAvatarUID: 77))
    }

    /// Creating an object sends it whole; the server answers with what became of it.
    @Test func creatingObjects() throws {
        var ob = WorldObject(uid: UID(0))
        ob.modelURL = "car.bmesh"
        ob.flags = 1 << 4
        let raw = ClientMessage.createObject(ob).raw
        #expect(raw.type == 3004)
        var r = BinaryReader(raw.body)
        #expect(try WorldObject.read(from: &r).modelURL == "car.bmesh")

        var w = BinaryWriter()
        w.writeUInt32(3)
        w.writeUInt64(0)
        w.writeUID(UID.invalid)
        w.writeString("You do not have the permissions to create the object with this position.")
        #expect(try ServerMessage.decode(RawMessage(type: 3006, body: w.bytes))
                == .createObjectResponse(result: 3, token: 0, uid: .invalid, error: "You do not have the permissions to create the object with this position."))
    }
}
