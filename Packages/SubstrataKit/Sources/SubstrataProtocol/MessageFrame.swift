/// The 8-byte header in front of every message on an updates connection
/// (protocol version 31 and later): message type, then total length including the header.
public struct MessageHeader: Hashable, Sendable {
    public var type: UInt32
    public var length: UInt32

    public init(type: UInt32, length: UInt32) {
        self.type = type
        self.length = length
    }

    /// Parses and validates a header. `bytes` must hold at least 8 bytes.
    public init(bytes: [UInt8]) throws {
        var r = BinaryReader(bytes)
        let type = try r.readUInt32()
        let length = try r.readUInt32()
        self.init(type: type, length: length)
        try validate()
    }

    /// Number of body bytes that follow the header.
    public var bodyLength: Int { Int(length) - WireProtocol.messageHeaderSize }

    /// Same limits as upstream `ClientThread::readAndHandleMessage`.
    public func validate() throws {
        guard Int(length) >= WireProtocol.messageHeaderSize else {
            throw BinaryReaderError.invalidValue("message \(type): length \(length) is shorter than its header")
        }
        let limit = type == MessageID.objectInitialSendCompressed
            ? WireProtocol.maxCompressedObjectMessageSize
            : WireProtocol.maxMessageSize
        guard Int(length) <= limit else {
            throw BinaryReaderError.invalidValue("message \(type): length \(length) is over the limit of \(limit)")
        }
    }
}

/// One whole message as read off the wire: its type and body (header removed).
public struct RawMessage: Hashable, Sendable {
    public var type: UInt32
    public var body: [UInt8]

    public init(type: UInt32, body: [UInt8]) {
        self.type = type
        self.body = body
    }

    /// Parses a complete framed message (header plus body) from `bytes`.
    public init(framed bytes: [UInt8]) throws {
        let header = try MessageHeader(bytes: Array(bytes.prefix(WireProtocol.messageHeaderSize)))
        guard bytes.count == Int(header.length) else {
            throw BinaryReaderError.invalidValue("message \(header.type): header says \(header.length) bytes, got \(bytes.count)")
        }
        self.init(type: header.type, body: Array(bytes[WireProtocol.messageHeaderSize...]))
    }

    /// Header plus body, ready to send (upstream `MessageUtils::initPacket` + `updatePacketLengthField`).
    public var framed: [UInt8] {
        var w = BinaryWriter(reservingCapacity: WireProtocol.messageHeaderSize + body.count)
        w.writeUInt32(type)
        w.writeUInt32(UInt32(WireProtocol.messageHeaderSize + body.count))
        w.writeBytes(body)
        return w.bytes
    }
}
