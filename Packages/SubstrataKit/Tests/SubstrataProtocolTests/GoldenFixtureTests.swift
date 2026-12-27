import Testing
import SubstrataTestFixtures
@testable import SubstrataProtocol

/// Checks the Swift codec against bytes written by the upstream C++
/// (Tools/GoldenFixtures/make_fixtures.cpp). Each test decodes a fixture and,
/// where this client also writes that message, re-encodes it and compares
/// byte for byte.
@Suite("Golden fixtures from upstream C++")
struct GoldenFixtureTests {
    // MARK: Handshake

    @Test func clientHelloMainWorld() throws {
        #expect(ClientHello(worldName: "").encoded == (try GoldenFixtures.bytes("client_hello_main_world")))
    }

    @Test func clientHelloNamedWorld() throws {
        #expect(ClientHello(worldName: "Zoë's world").encoded == (try GoldenFixtures.bytes("client_hello_named_world")))
    }

    @Test func clientCapabilities() throws {
        let encoded = HandshakeReader.encodeClientCapabilities([.streamingCompressedObjects, .sendsUserMovedChatbotMessages])
        #expect(encoded == (try GoldenFixtures.bytes("client_capabilities")))
    }

    @Test func serverHandshakeOK() async throws {
        let handshake = try await HandshakeReader.readServerReply(read: try Self.reader(for: "server_handshake_ok"))
        #expect(handshake == ServerHandshake(
            serverProtocolVersion: 60,
            serverCapabilities: [.objectTextureBasisU, .terrainDetailMapsBasisU, .optimisedMesh, .textureBC13KTX2],
            meshOptimisationVersion: 4,
            clientAvatarUID: UID(1_234_567_890_123)
        ))
        #expect(handshake.supportsPing)
        #expect(handshake.expectsClientCapabilities)
    }

    @Test func serverHandshakeTooOld() async throws {
        let read = try Self.reader(for: "server_handshake_too_old")
        await #expect(throws: HandshakeError.clientTooOld(
            "Sorry, your Substrata client is too old. Please download and install an updated client from https://substrata.info/."
        )) {
            _ = try await HandshakeReader.readServerReply(read: read)
        }
    }

    // MARK: Framed messages

    @Test func timeSync() throws {
        #expect(try Self.decode("msg_time_sync") == .timeSync(globalTime: 1_732_867_200.125))
    }

    @Test func pingEncodesLikeUpstream() throws {
        #expect(ClientMessage.ping.framed == (try GoldenFixtures.bytes("msg_ping")))
    }

    @Test func pong() throws {
        #expect(try Self.decode("msg_pong") == .pong)
    }

    @Test func chat() throws {
        #expect(try Self.decode("msg_chat") == .chat(ChatMessage(senderName: "Steady", text: "hello from iOS 👋", senderAvatarUID: UID(42))))
    }

    @Test func infoErrorAndAdminMessages() throws {
        #expect(try Self.decode("msg_info") == .info("Welcome to Substrata"))
        #expect(try Self.decode("msg_error") == .error("Something went wrong"))
        #expect(try Self.decode("msg_server_admin") == .serverAdmin("Server going down for reboot in 5 minutes"))
    }

    @Test func worldSettingsRoundTrip() throws {
        let fixture = try GoldenFixtures.bytes("msg_world_settings_initial")
        guard case let .worldSettings(settings, isInitial, sender) = try ServerMessage.decode(RawMessage(framed: fixture)) else {
            Issue.record("not a world settings message")
            return
        }
        #expect(isInitial)
        #expect(sender == nil)

        var expected = WorldSettings()
        expected.terrain.sections = [
            .init(x: 0, y: 0, heightmapURL: "heightmap_0_0.exr", maskMapURL: "mask_0_0.png", treeMaskMapURL: "trees_0_0.png"),
            .init(x: -1, y: 2, heightmapURL: "heightmap_m1_2.exr"),
        ]
        expected.terrain.detailColourMapURLs = ["col_0.png", "col_1.png", "col_2.png", "col_3.png"]
        expected.terrain.detailHeightMapURLs = ["height_0.png", "height_1.png", "height_2.png", ""]
        expected.terrain.detailNormalMapURLs = ["normal_0.png", "normal_1.png", "normal_2.png", "normal_3.png"]
        expected.terrain.sectionWidthMetres = 8192
        expected.terrain.waterZ = -4.5
        expected.terrain.flags = 1
        expected.terrain.defaultTerrainZ = -2
        expected.terrain.heightScale = 1.5
        expected.sunTheta = 0.75
        expected.sunPhi = 1.25
        expected.fog.layer0A = 0.001
        expected.fog.layer0ScaleHeight = 300
        expected.fog.layer1A = 0.0005
        expected.fog.layer1ScaleHeight = 2000
        expected.flags = 3
        expected.spawnPoint = SIMD3(10.5, -20.25, 1.75)
        #expect(settings == expected)

        // A version 8 record has no precipitation, so the defaults stand.
        #expect(settings.precipitation == .lightSnow)

        // Re-encoded, it is written as version 9 (see the precipitation fixtures), and reads back the same.
        var w = BinaryWriter()
        settings.write(to: &w)
        var r = BinaryReader(w.bytes)
        #expect(try WorldSettings.read(from: &r) == settings)
    }

    /// Version 9 records from upstream's own code (`Tools/GoldenFixtures/build_precipitation.sh`).
    @Test func worldSettingsWithDefaultSnow() throws {
        let fixture = try GoldenFixtures.bytes("world_settings_snow_default")
        var r = BinaryReader(fixture)
        let settings = try WorldSettings.read(from: &r)
        #expect(settings.precipitationEnabled)
        #expect(settings.flags == WorldSettings.precipitationEnabledFlag)
        #expect(settings.precipitation == .lightSnow)
        #expect(abs(settings.precipitation.terminalFallSpeed - 0.981) < 0.001)

        var w = BinaryWriter()
        settings.write(to: &w)
        #expect(w.bytes == fixture)
    }

    /// The main world on Dec 25 2026 sent flags 6: falling snow, and snow lying.
    @Test func snowCoverIsItsOwnSwitch() throws {
        var settings = WorldSettings()
        settings.flags = 6
        #expect(settings.precipitationEnabled && settings.snowCover)
        settings.precipitationEnabled = false
        #expect(settings.snowCover)
        var w = BinaryWriter()
        settings.write(to: &w)
        var r = BinaryReader(w.bytes)
        #expect(try WorldSettings.read(from: &r).snowCover)
        settings.snowCover = false
        #expect(settings.flags == 0)
    }

    @Test func worldSettingsWithRain() throws {
        let fixture = try GoldenFixtures.bytes("world_settings_rain")
        var r = BinaryReader(fixture)
        let settings = try WorldSettings.read(from: &r)
        #expect(settings.precipitationEnabled)
        #expect(settings.spawnPoint == SIMD3(1, 2, 3))

        var p = ParticleParams()
        p.particleCount = 50_000
        p.emitRadius = 15
        p.velocity = SIMD3(0.5, -0.25, -8)
        p.velocitySpread = 0.1
        p.buoyancy = 0.2
        p.drag = 0.5
        p.minLife = 2
        p.maxLife = 4
        p.startRadius = 0.01
        p.endRadius = 0.03
        p.startAlbedo = SIMD3(0.6, 0.7, 0.8)
        p.endAlbedo = SIMD3(0.5, 0.6, 0.7)
        p.startAlpha = 0.5
        p.endAlpha = 0.25
        p.startEmissionColour = SIMD3(0.1, 0.2, 0.3)
        p.endEmissionColour = SIMD3(0, 0, 0.1)
        p.startLuminance = 100
        p.endLuminance = 10
        p.textureURL = "raindrop_png_123.png"
        // 50,000 is over an emitter object's limit, but within precipitation's.
        #expect(settings.precipitation == p)

        var w = BinaryWriter()
        settings.write(to: &w)
        #expect(w.bytes == fixture)
    }

    @Test func particleParamsAreClampedAsUpstream() throws {
        var p = ParticleParams.lightSnow
        p.particleCount = 1_000_000
        p.buoyancy = 5
        p.minLife = 0
        var w = BinaryWriter()
        p.write(to: &w)
        var r = BinaryReader(w.bytes)
        let read = try ParticleParams.read(from: &r)
        #expect(read.particleCount == 10_000)
        #expect(read.buoyancy == 2)
        #expect(read.minLife == 0.01)

        p.drag = .nan
        var w2 = BinaryWriter()
        p.write(to: &w2)
        var r2 = BinaryReader(w2.bytes)
        #expect(throws: BinaryReaderError.self) { try ParticleParams.read(from: &r2) }
    }

    @Test func worldDetailsRoundTrip() throws {
        let fixture = try GoldenFixtures.bytes("msg_world_details_initial")
        let expected = WorldDetails(
            ownerID: UserID(7),
            createdTime: TimeStamp(secondsSince1970: 1_700_000_000),
            name: "Steady's world",
            description: "A test world.\nSecond line."
        )
        #expect(try ServerMessage.decode(RawMessage(framed: fixture)) == .worldDetails(expected))

        var w = BinaryWriter()
        expected.write(to: &w)
        #expect(RawMessage(type: MessageID.worldDetailsInitialSendMessage, body: w.bytes).framed == fixture)
    }

    @Test func avatarTransformUpdate() throws {
        let expected = AvatarTransformUpdate(
            avatarUID: UID(99),
            position: SIMD3(1, 2, 3),
            rotation: SIMD3(0.1, 0.2, 0.3),
            animStateAndInputFlags: 5
        )
        #expect(try Self.decode("msg_avatar_transform_update") == .avatarTransformUpdate(expected))
    }

    // MARK: Helpers

    static func decode(_ fixture: String) throws -> ServerMessage {
        try ServerMessage.decode(RawMessage(framed: try GoldenFixtures.bytes(fixture)))
    }

    /// A `read(count)` function that serves a fixture's bytes in order.
    static func reader(for fixture: String) throws -> @Sendable (Int) async throws -> [UInt8] {
        let source = ByteSource(try GoldenFixtures.bytes(fixture))
        return { count in try await source.read(count) }
    }
}

actor ByteSource {
    private var reader: BinaryReader
    init(_ bytes: [UInt8]) { reader = BinaryReader(bytes) }
    func read(_ count: Int) throws -> [UInt8] { try reader.readBytes(count) }
}
