/// Handshake constants, mirrored from upstream `shared/Protocol.h`.
/// Keep in sync with the server when the protocol version changes; the golden
/// fixtures in `Tools/GoldenFixtures` catch drift in the bytes.
public enum WireProtocol {
    /// Default server and port of the main Substrata world.
    public static let defaultHost = "substrata.info"
    public static let defaultPort: UInt16 = 7600

    /// Magic number sent first by the client, and echoed back by the server.
    public static let cyberspaceHello: UInt32 = 1_357_924_680
    /// Protocol version this client speaks (upstream `CyberspaceProtocolVersion`).
    public static let protocolVersion: UInt32 = 60

    // Server replies to the version check.
    public static let clientProtocolOK: UInt32 = 10_000
    public static let clientProtocolTooOld: UInt32 = 10_001
    public static let clientProtocolTooNew: UInt32 = 10_002
    public static let cyberspaceGoodbye: UInt32 = 10_010

    // Connection types, sent by the client after the hello and version.
    public static let connectionTypeUpdates: UInt32 = 500
    public static let connectionTypeUploadResource: UInt32 = 501
    /// A connection that uploads one photo (upstream `ConnectionTypeUploadPhoto`).
    public static let connectionTypeUploadPhoto: UInt32 = 506
    public static let connectionTypeDownloadResources: UInt32 = 502

    /// Mesh optimisation version the current server sends (`OPTIMISED_MESH_VERSION`).
    public static let optimisedMeshVersion: Int32 = 4

    /// Size of the `type` + `length` header in front of every message.
    public static let messageHeaderSize = 8
    /// Largest ordinary message the upstream client accepts.
    public static let maxMessageSize = 1_000_000
    /// `ObjectInitialSendCompressed` bodies may be much larger (upstream allows 100 MB compressed).
    public static let maxCompressedObjectMessageSize = 100_000_000 + messageHeaderSize + 8
    /// Upstream client `MAX_STRING_LEN`, used for most strings in server messages.
    public static let maxStringLength = 10_000
    /// Side of the grid cells in `queryObjects`, in metres. Must match the server
    /// (server/WorkerThread.cpp and gui_client/ProximityLoader.cpp `CELL_WIDTH`).
    public static let objectQueryCellWidth: Double = 200
    /// Longest world name the server accepts in the handshake.
    public static let maxWorldNameLength = 1_000
}

/// Capability bits the client sends after the handshake.
public struct ClientCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// The client can handle `ObjectInitialSendCompressed` (zstd) messages.
    public static let streamingCompressedObjects = ClientCapabilities(rawValue: 0x1)
    /// The client sends `UserMovedNearToAvatar` / `UserMovedAwayFromAvatar` messages.
    public static let sendsUserMovedChatbotMessages = ClientCapabilities(rawValue: 0x2)
    /// The client reads the flags word on chat messages and shows private ones apart (an
    /// extension: a private conversation with an AI avatar). Upstream servers ignore it.
    public static let privateChatSupport = ClientCapabilities(rawValue: 0x4)
}

/// Capability bits the server sends in the handshake.
public struct ServerCapabilities: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let objectTextureBasisU = ServerCapabilities(rawValue: 0x1)
    public static let terrainDetailMapsBasisU = ServerCapabilities(rawValue: 0x2)
    public static let optimisedMesh = ServerCapabilities(rawValue: 0x4)
    public static let textureBC13KTX2 = ServerCapabilities(rawValue: 0x8)
}
