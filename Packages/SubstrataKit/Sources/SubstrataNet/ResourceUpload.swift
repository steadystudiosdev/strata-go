import SubstrataProtocol

/// Uploads one file to the server, as upstream `UploadResourceThread` does: a TLS connection
/// of its own (connection type 501) per file.
///
/// After the handshake the client sends its username and password, the file's URL and its
/// length (uint64). The server answers `UploadAllowed` (5100), after which the client sends
/// the file, or an error code followed by a message (upstream
/// `WorkerThread::handleResourceUploadConnection`). The server asks for files it lacks with
/// a `GetFile` message on the updates connection, after an avatar or object refers to them.
public enum ResourceUpload {
    public static let uploadAllowed: UInt32 = 5100
    public static let logInFailure: UInt32 = 5101
    public static let invalidFileSize: UInt32 = 5102
    public static let noWritePermissions: UInt32 = 5103
    public static let serverIsInReadOnlyMode: UInt32 = 5104
    public static let invalidFileType: UInt32 = 5105

    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        /// The server refused the upload, with its reason.
        case refused(code: UInt32, message: String)
        case emptyFile

        public var description: String {
            switch self {
            case .refused(_, let message): "the server refused the upload: \(message)"
            case .emptyFile: "can't upload an empty file"
            }
        }
    }

    /// Sends `data` as the resource at `url`. Returns once the server has taken the whole file
    /// and closed the connection (or after `closeTimeout` seconds).
    public static func upload(
        _ data: [UInt8], url: String, username: String, password: String,
        configuration: WorldConnection.Configuration,
        makeChannel: WorldConnection.ChannelFactory? = nil,
        closeTimeout: Double = 30
    ) async throws {
        guard !data.isEmpty else { throw Error.emptyFile }
        let channel = (makeChannel ?? { config in
            NWByteChannel(host: config.host, port: config.port, allowInsecureTLS: config.allowInsecureTLS)
        })(configuration)
        defer { channel.close() }

        try await channel.open()
        try await channel.send(ClientHello(worldName: "", connectionType: WireProtocol.connectionTypeUploadResource).encoded)
        _ = try await HandshakeReader.readServerReply(includesAvatarUID: false) { count in
            try await channel.receive(exactly: count)
        }

        var w = BinaryWriter()
        w.writeString(username)
        w.writeString(password)
        w.writeString(url)
        w.writeUInt64(UInt64(data.count))
        try await channel.send(w.bytes)

        var r = BinaryReader(try await channel.receive(exactly: 4))
        let reply = try r.readUInt32()
        guard reply == uploadAllowed else {
            throw Error.refused(code: reply, message: (try? await readString(channel)) ?? "error \(reply)")
        }

        // In pieces, so a large file doesn't need a second copy in flight.
        let piece = 1 << 16
        var offset = 0
        while offset < data.count {
            let end = min(offset + piece, data.count)
            try await channel.send(Array(data[offset ..< end]))
            offset = end
        }

        // The server closes the connection once it has the whole file. Wait for that, so
        // closing our end can't cut the file short.
        let closer = Task {
            try? await Task.sleep(nanoseconds: UInt64(closeTimeout * 1e9))
            channel.close()
        }
        _ = try? await channel.receive(exactly: 1)
        closer.cancel()
    }

    private static func readString(_ channel: any ByteChannel) async throws -> String {
        var r = BinaryReader(try await channel.receive(exactly: 4))
        let length = Int(try r.readUInt32())
        guard length <= 1000 else { return "" }
        return String(decoding: try await channel.receive(exactly: length), as: UTF8.self)
    }
}
