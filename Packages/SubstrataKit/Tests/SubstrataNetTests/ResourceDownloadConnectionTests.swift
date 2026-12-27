import Testing
import SubstrataTestFixtures
import SubstrataProtocol
@testable import SubstrataNet

/// The server side of a download connection, as upstream `WorkerThread` writes it.
enum DownloadServer {
    /// The handshake reply. A download connection gets the same reply as an updates
    /// connection, minus the avatar id at the end.
    static func handshake() throws -> [UInt8] {
        Array(try GoldenFixtures.bytes("server_handshake_ok").dropLast(8))
    }

    static func found(_ bytes: [UInt8]) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(0)
        w.writeUInt64(UInt64(bytes.count))
        return w.bytes + bytes
    }

    static func result(_ code: UInt32) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(code)
        return w.bytes
    }

    /// What the client should send for one `GetFiles` request.
    static func getFiles(_ urls: [String]) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(4001)
        w.writeUInt64(UInt64(urls.count))
        urls.forEach { w.writeString($0) }
        return w.bytes
    }
}

@Suite("Resource download connection")
struct ResourceDownloadConnectionTests {
    @Test func handshakeThenGetFiles() async throws {
        let mesh: [UInt8] = [1, 2, 3, 4, 5]
        let server = try DownloadServer.handshake()
            + DownloadServer.found(mesh)
            + DownloadServer.result(1)
            + DownloadServer.result(2)
        let channel = ScriptedChannel(serverBytes: server)
        let connection = ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in channel })

        let urls = ["cube_123.bmesh", "missing_9.jpg", "new_5.ktx2"]
        let results = try await connection.fetch(urls)
        #expect(results == [
            "cube_123.bmesh": .found(mesh),
            "missing_9.jpg": .notFound,
            "new_5.ktx2": .beingProcessed,
        ])

        // Hello, protocol version and connection type 502, no world name; then the request.
        var hello = BinaryWriter()
        hello.writeUInt32(WireProtocol.cyberspaceHello)
        hello.writeUInt32(WireProtocol.protocolVersion)
        hello.writeUInt32(WireProtocol.connectionTypeDownloadResources)
        #expect(channel.sentBytes == hello.bytes + DownloadServer.getFiles(urls))

        let handshake = try #require(await connection.handshake)
        #expect(handshake.serverProtocolVersion == 60)
        #expect(handshake.clientAvatarUID == .invalid)
    }

    @Test func requestsAreServedInOrder() async throws {
        let server = try DownloadServer.handshake() + DownloadServer.found([7]) + DownloadServer.found([8, 8])
        let channel = ScriptedChannel(serverBytes: server)
        let connection = ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in channel })

        async let first = connection.fetch(["a_1.jpg"])
        async let second = connection.fetch(["b_2.jpg"])
        let (a, b) = try await (first, second)
        // Whichever went out first got the first reply; each got exactly one file.
        let got = [a.values.first, b.values.first]
        #expect(got == [.found([7]), .found([8, 8])] || got == [.found([8, 8]), .found([7])])
        let sent = channel.sentBytes
        let one = DownloadServer.getFiles(["a_1.jpg"]), two = DownloadServer.getFiles(["b_2.jpg"])
        #expect(Array(sent.suffix(one.count + two.count)) == one + two || Array(sent.suffix(one.count + two.count)) == two + one)
    }

    @Test func aBadReplyClosesTheConnection() async throws {
        let server = try DownloadServer.handshake() + DownloadServer.result(7)
        let connection = ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in ScriptedChannel(serverBytes: server) })
        await #expect(throws: ResourceDownloadConnection.Error.unexpectedResult(7)) {
            try await connection.fetch(["x_1.jpg"])
        }
        await #expect(throws: ResourceDownloadConnection.Error.closed) {
            try await connection.fetch(["x_1.jpg"])
        }
    }

    @Test func aHugeFileIsRefused() async throws {
        var w = BinaryWriter()
        w.writeUInt32(0)
        w.writeUInt64(2_000_000_000)
        let server = try DownloadServer.handshake() + w.bytes
        let connection = ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in ScriptedChannel(serverBytes: server) })
        await #expect(throws: ResourceDownloadConnection.Error.fileTooLarge(2_000_000_000)) {
            try await connection.fetch(["big_1.bmesh"])
        }
    }

    @Test func updatesHelloStillNamesTheWorld() throws {
        #expect(ClientHello(worldName: "").encoded == (try GoldenFixtures.bytes("client_hello_main_world")))
        #expect(ClientHello.downloadResources.encoded.count == 12)
    }
}
