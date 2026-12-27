/// A two-way byte stream to a server. `NWByteChannel` is the real one (TLS over
/// Network.framework); tests use an in-memory channel fed with golden fixtures.
public protocol ByteChannel: AnyObject, Sendable {
    /// Connects. Returns once bytes can be sent and received.
    func open() async throws
    /// Sends all of `bytes`, in order with earlier sends.
    func send(_ bytes: [UInt8]) async throws
    /// Returns exactly `count` bytes, waiting for them as needed.
    /// Throws `ByteChannelError.closed` if the peer closes first.
    func receive(exactly count: Int) async throws -> [UInt8]
    /// Closes the channel. Pending and later calls throw.
    func close()
}

public enum ByteChannelError: Error, Equatable, CustomStringConvertible {
    case closed
    case notConnected

    public var description: String {
        switch self {
        case .closed: "the server closed the connection"
        case .notConnected: "not connected"
        }
    }
}
