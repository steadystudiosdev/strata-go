import SubstrataProtocol

/// Uploads a photo to the server's photo gallery (substrata.info/photos), as upstream's
/// `UploadPhotoThread` does: a connection of its own (type 506).
///
/// After the handshake the client sends its username and password, the world name, the parcel
/// the photo was taken in, the camera's position and angles, a caption and the JPEG with its
/// length. The server answers `PhotoUploadSucceeded` (14000), or `PhotoUploadFailed` (14001)
/// or `LogInFailure` (5101) followed by a message (upstream
/// `WorkerThreadUploadPhotoHandling::handlePhotoUploadConnection`).
public enum PhotoUpload {
    /// The server's limit.
    public static let maxBytes = 20_000_000

    public struct Photo: Sendable, Equatable {
        public var jpeg: [UInt8]
        /// Blank for the main world.
        public var worldName: String
        public var parcelID: ParcelID
        /// Where the camera was, in the world.
        public var cameraPosition: SIMD3<Double>
        /// Upstream's camera angles: heading (radians from +x towards +y), the angle down from
        /// straight up, and roll.
        public var cameraAngles: SIMD3<Double>
        public var caption: String

        public init(jpeg: [UInt8], worldName: String, parcelID: ParcelID, cameraPosition: SIMD3<Double>,
                    cameraAngles: SIMD3<Double>, caption: String) {
            self.jpeg = jpeg
            self.worldName = worldName
            self.parcelID = parcelID
            self.cameraPosition = cameraPosition
            self.cameraAngles = cameraAngles
            self.caption = caption
        }
    }

    public enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case refused(code: UInt32, message: String)
        case emptyFile
        case tooLarge

        public var description: String {
            switch self {
            case .refused(_, let message): message
            case .emptyFile: "The photo is empty."
            case .tooLarge: "The photo is too large (the most is 20 MB)."
            }
        }
    }

    /// The bytes sent after the handshake.
    static func request(_ photo: Photo, username: String, password: String) -> [UInt8] {
        var w = BinaryWriter()
        w.writeString(username)
        w.writeString(password)
        w.writeString(String(photo.worldName.prefix(1000)))
        w.writeUInt32(photo.parcelID.value)
        // Two packed Vec3d: three doubles each.
        w.writeDouble(photo.cameraPosition.x)
        w.writeDouble(photo.cameraPosition.y)
        w.writeDouble(photo.cameraPosition.z)
        w.writeDouble(photo.cameraAngles.x)
        w.writeDouble(photo.cameraAngles.y)
        w.writeDouble(photo.cameraAngles.z)
        w.writeString(String(photo.caption.prefix(1000)))
        w.writeUInt64(UInt64(photo.jpeg.count))
        return w.bytes
    }

    /// Sends the photo and waits for the server to say it is saved.
    public static func upload(
        _ photo: Photo, username: String, password: String,
        configuration: WorldConnection.Configuration,
        makeChannel: WorldConnection.ChannelFactory? = nil
    ) async throws {
        guard !photo.jpeg.isEmpty else { throw Error.emptyFile }
        guard photo.jpeg.count <= maxBytes else { throw Error.tooLarge }
        let channel = (makeChannel ?? { config in
            NWByteChannel(host: config.host, port: config.port, allowInsecureTLS: config.allowInsecureTLS)
        })(configuration)
        defer { channel.close() }

        try await channel.open()
        try await channel.send(ClientHello(worldName: "", connectionType: WireProtocol.connectionTypeUploadPhoto).encoded)
        _ = try await HandshakeReader.readServerReply(includesAvatarUID: false) { count in
            try await channel.receive(exactly: count)
        }
        try await channel.send(request(photo, username: username, password: password))
        let piece = 1 << 16
        var offset = 0
        while offset < photo.jpeg.count {
            let end = min(offset + piece, photo.jpeg.count)
            try await channel.send(Array(photo.jpeg[offset ..< end]))
            offset = end
        }

        var r = BinaryReader(try await channel.receive(exactly: 4))
        let reply = try r.readUInt32()
        guard reply == MessageID.photoUploadSucceeded else {
            throw Error.refused(code: reply, message: (try? await readString(channel)) ?? "Error \(reply)")
        }
    }

    private static func readString(_ channel: any ByteChannel) async throws -> String {
        var r = BinaryReader(try await channel.receive(exactly: 4))
        let length = Int(try r.readUInt32())
        guard length <= 10_000 else { return "" }
        return String(decoding: try await channel.receive(exactly: length), as: UTF8.self)
    }
}
