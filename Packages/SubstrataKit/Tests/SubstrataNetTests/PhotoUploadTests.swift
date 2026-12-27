import Testing
import SubstrataProtocol
@testable import SubstrataNet

@Suite("Photo upload")
struct PhotoUploadTests {
    static let photo = PhotoUpload.Photo(jpeg: [0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9], worldName: "", parcelID: ParcelID(12),
                                         cameraPosition: SIMD3(1, 2, 3), cameraAngles: SIMD3(0.5, 1.2, 0), caption: "Sunset")

    /// Hello with connection type 506, then the login, world, parcel, camera, caption, length and JPEG.
    static func expectedSent() -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(WireProtocol.cyberspaceHello)
        w.writeUInt32(WireProtocol.protocolVersion)
        w.writeUInt32(506)
        w.writeString("steady")
        w.writeString("secret")
        w.writeString("")
        w.writeUInt32(12)
        for v in [1.0, 2, 3, 0.5, 1.2, 0] { w.writeDouble(v) }
        w.writeString("Sunset")
        w.writeUInt64(7)
        return w.bytes + photo.jpeg
    }

    @Test func sendsThePhotoAndReadsSuccess() async throws {
        var reply = BinaryWriter()
        reply.writeUInt32(MessageID.photoUploadSucceeded)
        let channel = ScriptedChannel(serverBytes: try DownloadServer.handshake() + reply.bytes)
        try await PhotoUpload.upload(Self.photo, username: "steady", password: "secret",
                                     configuration: .init(), makeChannel: { _ in channel })
        #expect(channel.sentBytes == Self.expectedSent())
    }

    @Test func reportsTheServersReason() async throws {
        var reply = BinaryWriter()
        reply.writeUInt32(MessageID.photoUploadFailed)
        reply.writeString("Photo was too large")
        let channel = ScriptedChannel(serverBytes: try DownloadServer.handshake() + reply.bytes)
        await #expect(throws: PhotoUpload.Error.refused(code: 14001, message: "Photo was too large")) {
            try await PhotoUpload.upload(Self.photo, username: "steady", password: "secret",
                                         configuration: .init(), makeChannel: { _ in channel })
        }
    }
}
