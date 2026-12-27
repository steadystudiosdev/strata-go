import Testing
import SubstrataTestFixtures
@testable import SubstrataProtocol

/// World objects, parcels and the queries for them, against bytes written by the upstream
/// C++ writers (Tools/GoldenFixtures). Each decode is checked field by field, then re-encoded
/// and compared byte for byte.
@Suite("World streaming messages")
struct WorldStreamingMessageTests {
    // MARK: Objects

    static var genericObject: WorldObject {
        var brick = WorldMaterial()
        brick.colour = SIMD3(0.8, 0.2, 0.1)
        brick.colourTextureURL = "brick_9876.jpg"

        var glow = WorldMaterial()
        glow.colour = SIMD3(0.1, 0.3, 0.9)
        glow.emission = SIMD3(1, 0.5, 0.25)
        glow.emissionTextureURL = "glow_1.png"
        glow.normalMapURL = "normals_2.png"
        glow.roughness = ScalarValue(0.3, textureURL: "rough_3.png")
        glow.metallicFraction = ScalarValue(0.9)
        glow.opacity = ScalarValue(0.75)
        glow.textureMatrix = SIMD4(2, 0, 0, -2)
        glow.emissionLuminousFluxOrLuminance = 1000
        glow.flags = 0x5

        var ob = WorldObject(uid: UID(1001))
        ob.type = .generic
        ob.modelURL = "cube_bmesh_3423423.bmesh"
        ob.materials = [brick, glow]
        ob.lightmapURL = "lightmap_55.ktx2"
        ob.script = "<script><rotation>0 0 1</rotation></script>"
        ob.content = "Hello, Substrata"
        ob.targetURL = "sub://substrata.info/?x=1&y=2"
        ob.audioVolume = 0.8
        ob.position = SIMD3(10.5, -20.25, 3)
        ob.axis = SIMD3(0, 0, 1)
        ob.angle = 0.5
        ob.scale = SIMD3(1, 2, 3)
        ob.createdTime = TimeStamp(secondsSince1970: 1_700_000_000)
        ob.lastModifiedTime = TimeStamp(secondsSince1970: 1_700_001_000)
        ob.creatorID = UserID(7)
        ob.flags = 0x4
        ob.creatorName = "steady"
        ob.boundsMin = SIMD3(-0.5, -0.5, 0)
        ob.boundsMax = SIMD3(0.5, 0.5, 1)
        ob.maxModelLODLevel = 2
        ob.mass = 10
        ob.friction = 0.6
        ob.restitution = 0.3
        ob.physicsOwnerID = 42
        ob.lastPhysicsOwnershipChangeGlobalTime = 12345.5
        ob.centreOfMassOffset = SIMD3(0, 0, 0.1)
        ob.chunkBatch0 = 1..<2
        ob.chunkBatch1 = 3..<4
        ob.groupID = UID(77)
        return ob
    }

    /// The defaults the fixture tool's stand-in object starts from.
    static func fixtureDefaults(uid: UInt64, type: WorldObject.ObjectType) -> WorldObject {
        var ob = WorldObject(uid: UID(uid))
        ob.type = type
        ob.boundsMin = .zero
        ob.boundsMax = SIMD3(repeating: 1)
        return ob
    }

    @Test func objectInitialSendGeneric() throws {
        try roundTrip("msg_object_initial_send_generic", .objectInitialSend(Self.genericObject), type: MessageID.objectInitialSend)
    }

    @Test func objectCreatedVoxels() throws {
        var grey = WorldMaterial()
        grey.colour = SIMD3(repeating: 0.5)
        var ob = Self.fixtureDefaults(uid: 1002, type: .voxelGroup)
        ob.materials = [grey]
        ob.position = SIMD3(-100, 50, 0)
        ob.createdTime = TimeStamp(secondsSince1970: 1_600_000_000)
        ob.lastModifiedTime = TimeStamp(secondsSince1970: 1_600_000_000)
        ob.creatorID = UserID(3)
        ob.creatorName = "builder"
        ob.compressedVoxels = [0x28, 0xB5, 0x2F, 0xFD, 1, 2, 3, 4, 5, 6]
        try roundTrip("msg_object_created_voxels", .objectCreated(ob), type: MessageID.objectCreated)
    }

    @Test func objectFullUpdateSpotlight() throws {
        var ob = Self.fixtureDefaults(uid: 1003, type: .spotlight)
        ob.modelURL = "spotlight_1.bmesh"
        ob.position = SIMD3(1, 2, 5)
        ob.createdTime = TimeStamp(secondsSince1970: 1_650_000_000)
        ob.lastModifiedTime = TimeStamp(secondsSince1970: 1_650_000_500)
        ob.creatorID = UserID(7)
        ob.creatorName = "steady"
        ob.typeData = .spotlight(coneStartAngle: 0.25, coneEndAngle: 0.5)
        try roundTrip("msg_object_full_update_spotlight", .objectFullUpdate(ob), type: MessageID.objectFullUpdate)
    }

    @Test func objectInitialSendSeat() throws {
        var ob = Self.fixtureDefaults(uid: 1004, type: .seat)
        ob.modelURL = "chair_9.bmesh"
        ob.createdTime = TimeStamp(secondsSince1970: 1_650_000_000)
        ob.lastModifiedTime = TimeStamp(secondsSince1970: 1_650_000_000)
        ob.creatorID = UserID(8)
        ob.creatorName = "sitter"
        ob.typeData = .seat(upperLegAngle: 1.5, lowerLegAngle: 1.25, upperArmAngle: 2.5, lowerArmAngle: 0.125)
        try roundTrip("msg_object_initial_send_seat", .objectInitialSend(ob), type: MessageID.objectInitialSend)
    }

    @Test func objectDestroyed() throws {
        #expect(try GoldenFixtureTests.decode("msg_object_destroyed") == .objectDestroyed(UID(1001)))
    }

    @Test func objectTransformUpdate() throws {
        let expected = ObjectTransformUpdate(
            uid: UID(1001), position: SIMD3(11, -21, 3.5), axis: SIMD3(0, 1, 0), angle: 1.25,
            scale: SIMD3(repeating: 2), senderAvatarUID: 9
        )
        #expect(try GoldenFixtureTests.decode("msg_object_transform_update") == .objectTransformUpdate(expected))
    }

    /// Older servers stop before the physics fields. Those take their defaults.
    @Test func objectWithoutLaterFieldsGetsDefaults() throws {
        let fixture = try GoldenFixtures.bytes("msg_object_initial_send_seat")
        var body = try RawMessage(framed: fixture).body
        // Cut after max_model_lod_level: everything from mass onwards goes.
        let tail = 4 * 3 + 4 + 8 + 12 + 16 + (4 + 16) + 8
        body.removeLast(tail)
        guard case let .objectInitialSend(ob) = try ServerMessage.decode(RawMessage(type: MessageID.objectInitialSend, body: body)) else {
            Issue.record("not an object")
            return
        }
        #expect(ob.mass == 50)
        #expect(ob.typeData == WorldObject.defaultTypeData(for: .seat))
        #expect(ob.groupID == .invalid)
    }

    @Test func truncatedObjectIsAnError() throws {
        let fixture = try GoldenFixtures.bytes("msg_object_initial_send_generic")
        let body = Array(try RawMessage(framed: fixture).body.prefix(100))
        #expect(throws: BinaryReaderError.self) {
            _ = try ServerMessage.decode(RawMessage(type: MessageID.objectInitialSend, body: body))
        }
    }

    // MARK: Parcels

    static var waterfront: Parcel {
        var p = Parcel(id: ParcelID(12))
        p.ownerID = UserID(7)
        p.createdTime = TimeStamp(secondsSince1970: 1_600_000_000)
        p.description = "A parcel by the water."
        p.adminIDs = [UserID(7), UserID(8)]
        p.writerIDs = [UserID(9)]
        p.allWriteable = true
        p.vertices = [SIMD2(10, 20), SIMD2(30, 20), SIMD2(30, 50), SIMD2(10, 50)]
        p.zBounds = SIMD2(-1, 10)
        p.auctionIDs = [3, 4]
        p.flags = 0x1
        p.spawnPoint = SIMD3(20, 35, 1)
        p.title = "Waterfront"
        p.ownerName = "steady"
        p.adminNames = ["steady", "helper"]
        p.writerNames = ["writer"]
        return p
    }

    static var plain: Parcel {
        var p = Parcel(id: ParcelID(13))
        p.ownerID = UserID(1)
        p.createdTime = TimeStamp(secondsSince1970: 1_500_000_000)
        p.vertices = [SIMD2(-5.5, -5.5), SIMD2(5.5, -5.5), SIMD2(5.5, 5.5), SIMD2(-5.5, 5.5)]
        p.zBounds = SIMD2(0, 20)
        p.ownerName = "admin"
        return p
    }

    @Test func parcelCreated() throws {
        try roundTrip("msg_parcel_created", .parcelCreated(Self.waterfront), type: MessageID.parcelCreated)
    }

    @Test func parcelFullUpdate() throws {
        try roundTrip("msg_parcel_full_update", .parcelFullUpdate(Self.plain), type: MessageID.parcelFullUpdate)
    }

    /// Upstream `sendGetFileMessageIfNeeded`: the message ID, then the URL as a string.
    @Test func getFile() throws {
        var w = BinaryWriter()
        w.writeString("avatar_5216348.bmesh")
        #expect(try ServerMessage.decode(RawMessage(type: MessageID.getFile, body: w.bytes)) == .getFile(url: "avatar_5216348.bmesh"))
    }

    @Test func parcelList() throws {
        let fixture = try GoldenFixtures.bytes("msg_parcel_list")
        #expect(try ServerMessage.decode(RawMessage(framed: fixture)) == .parcelList([Self.waterfront, Self.plain]))

        var w = BinaryWriter()
        w.writeUInt64(2)
        Self.waterfront.write(to: &w)
        Self.plain.write(to: &w)
        #expect(RawMessage(type: MessageID.parcelList, body: w.bytes).framed == fixture)
    }

    @Test func parcelDestroyed() throws {
        #expect(try GoldenFixtureTests.decode("msg_parcel_destroyed") == .parcelDestroyed(ParcelID(12)))
    }

    @Test func parcelGeometry() {
        let p = Self.waterfront
        #expect(p.centre == SIMD2(20, 35))
        #expect(p.contains(SIMD2(15, 25)))
        #expect(!p.contains(SIMD2(5, 25)))
        #expect(!p.contains(SIMD2(15, 55)))
    }

    // MARK: Compressed sends

    @Test func parcelInitialSendCompressed() throws {
        let raw = try RawMessage(framed: try GoldenFixtures.bytes("msg_parcel_initial_send_compressed"))
        #expect(try ServerMessage.decodeAll(raw) == [.parcelCreated(Self.waterfront), .parcelCreated(Self.plain)])
    }

    @Test func objectInitialSendCompressed() throws {
        let raw = try RawMessage(framed: try GoldenFixtures.bytes("msg_object_initial_send_compressed"))
        var seat = Self.genericObject
        seat.uid = UID(1005)
        seat.type = .seat
        seat.typeData = .seat(upperLegAngle: 1, lowerLegAngle: 1, upperArmAngle: 2, lowerArmAngle: 0)
        #expect(try ServerMessage.decodeAll(raw) == [.objectInitialSend(Self.genericObject), .objectInitialSend(seat)])
    }

    @Test func ordinaryMessagesDecodeAllToThemselves() throws {
        let raw = try RawMessage(framed: try GoldenFixtures.bytes("msg_object_destroyed"))
        #expect(try ServerMessage.decodeAll(raw) == [.objectDestroyed(UID(1001))])
    }

    @Test func corruptCompressedDataIsAnError() throws {
        var raw = try RawMessage(framed: try GoldenFixtures.bytes("msg_parcel_initial_send_compressed"))
        raw.body = Array(raw.body.prefix(raw.body.count / 2))
        #expect(throws: (any Error).self) { _ = try ServerMessage.decodeAll(raw) }
    }

    @Test func decompressionRespectsItsLimit() throws {
        let raw = try RawMessage(framed: try GoldenFixtures.bytes("msg_parcel_initial_send_compressed"))
        #expect(throws: Zstd.Error.tooLarge(limit: 100)) { _ = try Zstd.decompress(raw.body, maxOutput: 100) }
        #expect(try Zstd.decompress(raw.body, maxOutput: 1_000_000).count == 445)
    }

    // MARK: Queries

    @Test func queryObjectsInAABBEncodesLikeUpstream() throws {
        let message = ClientMessage.queryObjectsInAABB(
            cameraPosition: SIMD3(1.5, 2.5, 1.8), lower: SIMD3(repeating: -400), upper: SIMD3(repeating: 600)
        )
        #expect(message.framed == (try GoldenFixtures.bytes("msg_query_objects_in_aabb")))
    }

    @Test func queryObjectsEncodesLikeUpstream() throws {
        let message = ClientMessage.queryObjects(cameraPosition: SIMD3(250, -10, 2), cells: [SIMD3(1, -1, 0), SIMD3(2, -1, 0)])
        #expect(message.framed == (try GoldenFixtures.bytes("msg_query_objects")))
    }

    @Test func queryParcelsEncodesLikeUpstream() throws {
        #expect(ClientMessage.queryParcels.framed == (try GoldenFixtures.bytes("msg_query_parcels")))
    }

    // MARK: Helpers

    private func roundTrip(_ fixtureName: String, _ expected: ServerMessage, type: UInt32) throws {
        let fixture = try GoldenFixtures.bytes(fixtureName)
        let decoded = try ServerMessage.decode(RawMessage(framed: fixture))
        #expect(decoded == expected)

        var w = BinaryWriter()
        switch expected {
        case let .objectInitialSend(ob), let .objectCreated(ob), let .objectFullUpdate(ob):
            ob.write(to: &w)
        case let .parcelCreated(p), let .parcelFullUpdate(p):
            p.write(to: &w)
        default:
            Issue.record("no writer for \(expected)")
        }
        #expect(RawMessage(type: type, body: w.bytes).framed == fixture)
    }
}
