import Testing
import Synchronization
import SubstrataTestFixtures
import SubstrataProtocol
@testable import SubstrataNet

/// An in-memory channel: serves scripted server bytes, records what the client sends,
/// and reports `closed` once the script runs out.
final class ScriptedChannel: ByteChannel, Sendable {
    private struct State {
        var incoming: [UInt8]
        var readOffset = 0
        var sent: [UInt8] = []
        var closed = false
    }
    private let state: Mutex<State>

    init(serverBytes: [UInt8]) {
        state = Mutex(State(incoming: serverBytes))
    }

    var sentBytes: [UInt8] { state.withLock { $0.sent } }

    func open() async throws {}

    func send(_ bytes: [UInt8]) async throws {
        try state.withLock { s in
            guard !s.closed else { throw ByteChannelError.closed }
            s.sent.append(contentsOf: bytes)
        }
    }

    func receive(exactly count: Int) async throws -> [UInt8] {
        try state.withLock { s in
            guard !s.closed, s.incoming.count - s.readOffset >= count else { throw ByteChannelError.closed }
            let chunk = Array(s.incoming[s.readOffset..<(s.readOffset + count)])
            s.readOffset += count
            return chunk
        }
    }

    func close() {
        state.withLock { $0.closed = true }
    }
}

@Suite("World connection")
struct WorldConnectionTests {
    /// Runs a connection against scripted server bytes and collects every event.
    func run(serverBytes: [UInt8], worldName: String = "") async -> (events: [WorldConnection.Event], sent: [UInt8]) {
        let channel = ScriptedChannel(serverBytes: serverBytes)
        let connection = WorldConnection(
            configuration: .init(worldName: worldName, pingInterval: .seconds(3600)),
            makeChannel: { _ in channel }
        )
        await connection.start()
        var events: [WorldConnection.Event] = []
        for await event in connection.events { events.append(event) }
        return (events, channel.sentBytes)
    }

    @Test func handshakeThenMessagesThenClose() async throws {
        let server = try GoldenFixtures.bytes("server_handshake_ok")
            + GoldenFixtures.bytes("msg_time_sync")
            + GoldenFixtures.bytes("msg_world_settings_initial")
            + GoldenFixtures.bytes("msg_world_details_initial")
            + GoldenFixtures.bytes("msg_chat")

        let (events, sent) = await run(serverBytes: server)

        // The client sends exactly what the upstream client sends: hello block, then capabilities (none yet).
        let expectedSent = try GoldenFixtures.bytes("client_hello_main_world") + HandshakeReader.encodeClientCapabilities([])
        #expect(sent == expectedSent)

        #expect(events.count == 7)
        guard events.count == 7 else { return }

        guard case .connecting(let host, let port) = events[0] else { Issue.record("expected connecting, got \(events[0])"); return }
        #expect(host == "substrata.info")
        #expect(port == 7600)

        guard case .connected(let handshake) = events[1] else { Issue.record("expected connected, got \(events[1])"); return }
        #expect(handshake.serverProtocolVersion == 60)
        #expect(handshake.clientAvatarUID == UID(1_234_567_890_123))

        guard case .message(.timeSync) = events[2] else { Issue.record("expected time sync, got \(events[2])"); return }
        guard case .message(.worldSettings) = events[3] else { Issue.record("expected world settings, got \(events[3])"); return }
        guard case .message(.worldDetails(let details)) = events[4] else { Issue.record("expected world details, got \(events[4])"); return }
        #expect(details.name == "Steady's world")
        guard case .message(.chat) = events[5] else { Issue.record("expected chat, got \(events[5])"); return }

        guard case .disconnected(let reason) = events[6] else { Issue.record("expected disconnected, got \(events[6])"); return }
        #expect(reason == ByteChannelError.closed.description)
    }

    @Test func tooOldReportsTheServersMessage() async throws {
        let (events, _) = await run(serverBytes: try GoldenFixtures.bytes("server_handshake_too_old"))
        #expect(events.count == 2)
        guard case .disconnected(let reason) = events.last else { Issue.record("expected disconnected"); return }
        #expect(reason?.hasPrefix("Sorry, your Substrata client is too old.") == true)
    }

    @Test func namedWorldIsSentInTheHello() async throws {
        let (_, sent) = await run(serverBytes: try GoldenFixtures.bytes("server_handshake_ok"), worldName: "Zoë's world")
        let hello = try GoldenFixtures.bytes("client_hello_named_world")
        #expect(Array(sent.prefix(hello.count)) == hello)
    }

    @Test func sendingBeforeTheHandshakeFails() async {
        let connection = WorldConnection(configuration: .init(), makeChannel: { _ in ScriptedChannel(serverBytes: []) })
        await #expect(throws: ByteChannelError.notConnected) {
            try await connection.send(.ping)
        }
    }
}
