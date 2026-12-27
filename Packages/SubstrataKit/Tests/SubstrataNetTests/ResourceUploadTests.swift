import Testing
import SubstrataProtocol
@testable import SubstrataNet

@Suite("Resource upload")
struct ResourceUploadTests {
    static func reply(_ code: UInt32, message: String? = nil) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(code)
        if let message { w.writeString(message) }
        return w.bytes
    }

    /// Hello with connection type 501, then the login, URL and length, then the file.
    static func expectedSent(url: String, file: [UInt8], sendsFile: Bool) -> [UInt8] {
        var w = BinaryWriter()
        w.writeUInt32(WireProtocol.cyberspaceHello)
        w.writeUInt32(WireProtocol.protocolVersion)
        w.writeUInt32(WireProtocol.connectionTypeUploadResource)
        w.writeString("steady")
        w.writeString("secret")
        w.writeString(url)
        w.writeUInt64(UInt64(file.count))
        return w.bytes + (sendsFile ? file : [])
    }

    @Test func sendsTheFileOnceAllowed() async throws {
        let file = (0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0) }
        let channel = ScriptedChannel(serverBytes: try DownloadServer.handshake() + Self.reply(ResourceUpload.uploadAllowed))
        try await ResourceUpload.upload(file, url: "avatar_123.bmesh", username: "steady", password: "secret",
                                        configuration: .init(), makeChannel: { _ in channel })
        #expect(channel.sentBytes == Self.expectedSent(url: "avatar_123.bmesh", file: file, sendsFile: true))
    }

    @Test func reportsTheServersReason() async throws {
        let channel = ScriptedChannel(serverBytes: try DownloadServer.handshake()
            + Self.reply(ResourceUpload.noWritePermissions, message: "someone else created a resource at this URL already."))
        await #expect(throws: ResourceUpload.Error.refused(code: 5103, message: "someone else created a resource at this URL already.")) {
            try await ResourceUpload.upload([1, 2, 3], url: "a_1.png", username: "steady", password: "secret",
                                            configuration: .init(), makeChannel: { _ in channel })
        }
        #expect(channel.sentBytes == Self.expectedSent(url: "a_1.png", file: [1, 2, 3], sendsFile: false))
    }

    @Test func refusesAnEmptyFile() async {
        await #expect(throws: ResourceUpload.Error.emptyFile) {
            try await ResourceUpload.upload([], url: "a_1.png", username: "", password: "", configuration: .init(),
                                            makeChannel: { _ in ScriptedChannel(serverBytes: []) })
        }
    }
}
