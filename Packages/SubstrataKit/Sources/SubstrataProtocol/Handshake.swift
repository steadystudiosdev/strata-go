/// The bytes the client sends first on an updates connection
/// (upstream `ClientThread::doRun`): hello, protocol version, connection type, world name.
public struct ClientHello: Hashable, Sendable {
    /// Empty string means the main world.
    public var worldName: String
    public var protocolVersion: UInt32
    public var connectionType: UInt32

    public init(
        worldName: String,
        protocolVersion: UInt32 = WireProtocol.protocolVersion,
        connectionType: UInt32 = WireProtocol.connectionTypeUpdates
    ) {
        self.worldName = worldName
        self.protocolVersion = protocolVersion
        self.connectionType = connectionType
    }

    public var encoded: [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(WireProtocol.cyberspaceHello)
        w.writeUInt32(protocolVersion)
        w.writeUInt32(connectionType)
        // Only an updates connection names a world (upstream WorkerThread::doRun).
        if connectionType == WireProtocol.connectionTypeUpdates {
            w.writeString(worldName)
        }
        return w.bytes
    }

    /// The opening of a resource download connection (upstream `DownloadResourcesThread::doRun`):
    /// hello, protocol version and connection type, with no world name.
    public static let downloadResources = ClientHello(worldName: "", connectionType: WireProtocol.connectionTypeDownloadResources)
}

/// What the server told us during the handshake.
public struct ServerHandshake: Hashable, Sendable {
    public var serverProtocolVersion: UInt32
    public var serverCapabilities: ServerCapabilities
    public var meshOptimisationVersion: Int32
    /// The avatar id the server assigned to this connection. `.invalid` on connections other
    /// than updates, which get none.
    public var clientAvatarUID: UID

    public init(serverProtocolVersion: UInt32, serverCapabilities: ServerCapabilities, meshOptimisationVersion: Int32, clientAvatarUID: UID) {
        self.serverProtocolVersion = serverProtocolVersion
        self.serverCapabilities = serverCapabilities
        self.meshOptimisationVersion = meshOptimisationVersion
        self.clientAvatarUID = clientAvatarUID
    }

    /// Whether the server understands ping and pong messages.
    public var supportsPing: Bool { serverProtocolVersion >= 48 }
    /// Whether the server expects client capabilities after the handshake.
    public var expectsClientCapabilities: Bool { serverProtocolVersion >= 42 }
}

public enum HandshakeError: Error, Equatable, CustomStringConvertible {
    case badHello(UInt32)
    /// The server refused this client as too old; the server's message is attached.
    case clientTooOld(String)
    case clientTooNew(String)
    case unexpectedVersionResponse(UInt32)

    public var description: String {
        switch self {
        case .badHello(let v): "server sent an invalid hello (\(v))"
        case .clientTooOld(let msg): msg.isEmpty ? "this client is too old for the server" : msg
        case .clientTooNew(let msg): msg.isEmpty ? "this client is too new for the server" : msg
        case .unexpectedVersionResponse(let v): "unexpected protocol response from server (\(v))"
        }
    }
}

/// Reads the server's half of the handshake from any source of bytes.
///
/// The reply is variable length (fields depend on the server's version), so this
/// is written against a `read(count)` closure that the network layer backs with
/// the socket and tests back with a golden fixture.
public enum HandshakeReader {
    /// `includesAvatarUID` is true for an updates connection, where the server follows the
    /// handshake with the avatar id it assigned; other connection types get none.
    public static func readServerReply(
        includesAvatarUID: Bool = true,
        read: @Sendable (Int) async throws -> [UInt8]
    ) async throws -> ServerHandshake {
        func uint32() async throws -> UInt32 {
            var r = BinaryReader(try await read(4))
            return try r.readUInt32()
        }
        func string() async throws -> String {
            let length = Int(try await uint32())
            guard length <= WireProtocol.maxStringLength else {
                throw BinaryReaderError.stringTooLong(length: length, max: WireProtocol.maxStringLength)
            }
            return String(decoding: try await read(length), as: UTF8.self)
        }

        let hello = try await uint32()
        guard hello == WireProtocol.cyberspaceHello else { throw HandshakeError.badHello(hello) }

        let response = try await uint32()
        switch response {
        case WireProtocol.clientProtocolOK:
            break
        case WireProtocol.clientProtocolTooOld:
            throw HandshakeError.clientTooOld(try await string())
        case WireProtocol.clientProtocolTooNew:
            throw HandshakeError.clientTooNew(try await string())
        default:
            throw HandshakeError.unexpectedVersionResponse(response)
        }

        let serverVersion = try await uint32()
        var capabilities: ServerCapabilities = []
        if serverVersion >= 41 {
            capabilities = ServerCapabilities(rawValue: try await uint32())
        }
        var meshVersion: Int32 = 1
        if serverVersion >= 43 {
            meshVersion = Int32(bitPattern: try await uint32())
        }
        var avatarUID = UID.invalid
        if includesAvatarUID {
            var r = BinaryReader(try await read(8))
            avatarUID = try r.readUID()
        }

        return ServerHandshake(
            serverProtocolVersion: serverVersion,
            serverCapabilities: capabilities,
            meshOptimisationVersion: meshVersion,
            clientAvatarUID: avatarUID
        )
    }

    /// The capabilities word the client sends once the reply is read (protocol 42 and later).
    public static func encodeClientCapabilities(_ capabilities: ClientCapabilities) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(capabilities.rawValue)
        return w.bytes
    }
}
