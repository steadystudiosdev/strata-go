import Foundation
import SubstrataProtocol

/// One updates connection to a Substrata world: connect, handshake, then read
/// messages until the connection ends. Follows upstream `ClientThread::doRun`.
///
/// A connection is single use. Watch `events`, call `start()`, and make a new
/// `WorldConnection` to reconnect.
public actor WorldConnection {
    public struct Configuration: Sendable, Hashable {
        public var host: String
        public var port: UInt16
        /// Empty for the main world.
        public var worldName: String
        public var clientCapabilities: ClientCapabilities
        /// How often to ping for round-trip time. Upstream pings every 2 seconds.
        public var pingInterval: Duration
        /// Skip TLS certificate checks. Defaults to on only for `localhost`, as upstream.
        public var allowInsecureTLS: Bool

        public init(
            host: String = WireProtocol.defaultHost,
            port: UInt16 = WireProtocol.defaultPort,
            worldName: String = "",
            clientCapabilities: ClientCapabilities = [],
            pingInterval: Duration = .seconds(2),
            allowInsecureTLS: Bool? = nil
        ) {
            self.host = host
            self.port = port
            self.worldName = worldName
            self.clientCapabilities = clientCapabilities
            self.pingInterval = pingInterval
            self.allowInsecureTLS = allowInsecureTLS ?? (host == "localhost")
        }
    }

    public enum Event: Sendable {
        case connecting(host: String, port: UInt16)
        case connected(ServerHandshake)
        /// Kept out of line. A message can carry a whole object, which made every event that
        /// big: the stream's queue grows to hold the burst of objects sent on arrival and
        /// never gives the room back, 16 MB of it on a phone at the world centre.
        indirect case message(ServerMessage)
        case roundTripTime(Duration)
        /// The connection has ended. `reason` is nil when `stop()` ended it.
        case disconnected(reason: String?)
    }

    public typealias ChannelFactory = @Sendable (Configuration) -> any ByteChannel

    public let configuration: Configuration
    public nonisolated let events: AsyncStream<Event>
    public private(set) var handshake: ServerHandshake?

    private let continuation: AsyncStream<Event>.Continuation
    private let makeChannel: ChannelFactory
    private var channel: (any ByteChannel)?
    private var runTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var lastPingSent: ContinuousClock.Instant?
    private var started = false
    private var stopped = false

    public init(configuration: Configuration, makeChannel: ChannelFactory? = nil) {
        self.configuration = configuration
        let defaultFactory: ChannelFactory = { config in
            NWByteChannel(host: config.host, port: config.port, allowInsecureTLS: config.allowInsecureTLS)
        }
        self.makeChannel = makeChannel ?? defaultFactory
        (events, continuation) = AsyncStream.makeStream(of: Event.self)
    }

    public func start() {
        guard !started else { return }
        started = true
        runTask = Task { await self.run() }
    }

    public func stop() {
        stopped = true
        runTask?.cancel()
        pingTask?.cancel()
        channel?.close()
    }

    /// Sends a message once the handshake is done.
    public func send(_ message: ClientMessage) async throws {
        guard let channel, handshake != nil else { throw ByteChannelError.notConnected }
        try await channel.send(message.framed)
    }

    // MARK: - Connection loop

    private func run() async {
        let channel = makeChannel(configuration)
        self.channel = channel
        continuation.yield(.connecting(host: configuration.host, port: configuration.port))

        do {
            try await channel.open()

            // Hello, protocol version, connection type and world name go out together.
            try await channel.send(ClientHello(worldName: configuration.worldName).encoded)

            let handshake = try await HandshakeReader.readServerReply { count in
                try await channel.receive(exactly: count)
            }
            if handshake.expectsClientCapabilities {
                try await channel.send(HandshakeReader.encodeClientCapabilities(configuration.clientCapabilities))
            }
            self.handshake = handshake
            continuation.yield(.connected(handshake))

            if handshake.supportsPing {
                startPinging()
            }

            while !Task.isCancelled {
                let header = try MessageHeader(bytes: try await channel.receive(exactly: WireProtocol.messageHeaderSize))
                let body = try await channel.receive(exactly: header.bodyLength)
                let raw = RawMessage(type: header.type, body: body)
                // The framing is intact even if one message's body can't be read, so a bad
                // message is reported and skipped rather than ending the connection.
                let messages: [ServerMessage]
                do {
                    messages = try ServerMessage.decodeAll(raw)
                } catch {
                    messages = [.undecodable(raw, reason: Self.describe(error))]
                }
                for message in messages {
                    if case .pong = message, let sent = lastPingSent {
                        lastPingSent = nil
                        continuation.yield(.roundTripTime(ContinuousClock.now - sent))
                    }
                    continuation.yield(.message(message))
                }
            }
            finish(reason: nil)
        } catch {
            finish(reason: stopped ? nil : Self.describe(error))
        }
    }

    private func startPinging() {
        let interval = configuration.pingInterval
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.sendPing()
            }
        }
    }

    private func sendPing() async {
        guard let channel, handshake != nil else { return }
        lastPingSent = ContinuousClock.now
        try? await channel.send(ClientMessage.ping.framed)
    }

    private func finish(reason: String?) {
        pingTask?.cancel()
        pingTask = nil
        channel?.close()
        channel = nil
        handshake = nil
        continuation.yield(.disconnected(reason: reason))
        continuation.finish()
    }

    private static func describe(_ error: any Error) -> String {
        // Our own errors describe themselves; system errors (NWError etc.) give a readable description too.
        String(describing: error)
    }
}
