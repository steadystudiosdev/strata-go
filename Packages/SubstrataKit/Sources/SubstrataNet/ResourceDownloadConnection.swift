import SubstrataProtocol

/// A resource download connection (upstream `DownloadResourcesThread`): a second TLS
/// connection to the server, used only to fetch files such as meshes and textures by URL.
///
/// After the handshake the client sends `GetFiles` (a uint64 count, then each URL), and the
/// server answers each URL in order with a uint32 result (0 found, 1 not found, 2 still being
/// processed) followed, when found, by a uint64 length and the file
/// (upstream `WorkerThread::handleResourceDownloadConnection`).
///
/// Requests are served one batch at a time, in the order they were made.
public actor ResourceDownloadConnection {
    public enum Result: Sendable, Equatable {
        case found([UInt8])
        case notFound
        /// The server is still generating this resource (a texture or LOD level, say). Ask
        /// again later.
        case beingProcessed
    }

    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case closed
        case fileTooLarge(UInt64)
        case unexpectedResult(UInt32)

        public var description: String {
            switch self {
            case .closed: "the resource connection is closed"
            case .fileTooLarge(let n): "the server sent a file too large to accept (\(n) bytes)"
            case .unexpectedResult(let r): "unexpected resource result from server (\(r))"
            }
        }
    }

    /// Upstream refuses files over 1 GB.
    public static let maxFileSize: UInt64 = 1_000_000_000
    /// Upstream message type `GetFiles`.
    static let getFiles: UInt32 = 4001

    public let configuration: WorldConnection.Configuration
    private let makeChannel: WorldConnection.ChannelFactory
    private var channel: (any ByteChannel)?
    private var opening: Task<any ByteChannel, Swift.Error>?
    private var tail: Task<Void, Never>?
    private var closed = false
    public private(set) var handshake: ServerHandshake?

    public init(configuration: WorldConnection.Configuration, makeChannel: WorldConnection.ChannelFactory? = nil) {
        self.configuration = configuration
        self.makeChannel = makeChannel ?? { config in
            NWByteChannel(host: config.host, port: config.port, allowInsecureTLS: config.allowInsecureTLS)
        }
    }

    /// Fetches `urls` in one `GetFiles` request. Connects first if needed. Throws if the
    /// connection fails, after which this connection is closed and a new one is needed.
    public func fetch(_ urls: [String]) async throws -> [String: Result] {
        guard !urls.isEmpty else { return [:] }
        // Chain onto the previous request so batches never interleave on the wire.
        let previous = tail
        let work = Task { () async throws -> [String: Result] in
            await previous?.value
            return try await self.performFetch(urls)
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }

    /// Says goodbye and closes the connection.
    public func close() async {
        guard !closed else { return }
        closed = true
        if let channel {
            var w = BinaryWriter()
            w.writeUInt32(WireProtocol.cyberspaceGoodbye)
            try? await channel.send(w.bytes)
            channel.close()
        }
        opening?.cancel()
        channel = nil
    }

    private func performFetch(_ urls: [String]) async throws -> [String: Result] {
        let channel = try await connectedChannel()
        do {
            var w = BinaryWriter()
            w.writeUInt32(Self.getFiles)
            w.writeUInt64(UInt64(urls.count))
            for url in urls { w.writeString(url) }
            try await channel.send(w.bytes)

            var results: [String: Result] = [:]
            for url in urls {
                let result = try Self.uint32(try await channel.receive(exactly: 4))
                switch result {
                case 0:
                    let length = try Self.uint64(try await channel.receive(exactly: 8))
                    guard length <= Self.maxFileSize else { throw Error.fileTooLarge(length) }
                    results[url] = .found(try await channel.receive(exactly: Int(length)))
                case 1:
                    results[url] = .notFound
                case 2:
                    results[url] = .beingProcessed
                default:
                    throw Error.unexpectedResult(result)
                }
            }
            return results
        } catch {
            // The stream is out of step now; nothing more can be read from it.
            closed = true
            channel.close()
            self.channel = nil
            throw error
        }
    }

    private func connectedChannel() async throws -> any ByteChannel {
        guard !closed else { throw Error.closed }
        if let channel { return channel }
        if let opening { return try await opening.value }

        let config = configuration
        let channel = makeChannel(config)
        let task = Task { () async throws -> any ByteChannel in
            try await channel.open()
            try await channel.send(ClientHello.downloadResources.encoded)
            let handshake = try await HandshakeReader.readServerReply(includesAvatarUID: false) { count in
                try await channel.receive(exactly: count)
            }
            await self.setHandshake(handshake)
            return channel
        }
        opening = task
        do {
            let opened = try await task.value
            self.channel = opened
            opening = nil
            return opened
        } catch {
            opening = nil
            closed = true
            channel.close()
            throw error
        }
    }

    private func setHandshake(_ handshake: ServerHandshake) {
        self.handshake = handshake
    }

    private static func uint32(_ bytes: [UInt8]) throws -> UInt32 {
        var r = BinaryReader(bytes)
        return try r.readUInt32()
    }

    private static func uint64(_ bytes: [UInt8]) throws -> UInt64 {
        var r = BinaryReader(bytes)
        return try r.readUInt64()
    }
}
