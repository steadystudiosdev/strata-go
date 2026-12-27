import Foundation
import Network
import Security
import Synchronization

/// A TLS connection to a Substrata server using Network.framework.
///
/// Certificates are verified, as in the upstream client. `allowInsecureTLS`
/// turns verification off and is meant only for a local test server
/// (upstream does the same for `localhost`). It has no effect in Release builds.
public final class NWByteChannel: ByteChannel, @unchecked Sendable {
    // @unchecked: NWConnection is thread-safe and all its callbacks run on `queue`.
    private let connection: NWConnection
    private let queue: DispatchQueue

    public init(host: String, port: UInt16, allowInsecureTLS: Bool = false) {
        let queue = DispatchQueue(label: "info.substrata.net.\(host)")
        self.queue = queue

        let tls = NWProtocolTLS.Options()
        #if DEBUG
        // Debug builds only: a Release build always checks certificates, whatever it is asked.
        if allowInsecureTLS {
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in
                complete(true)
            }, queue)
        }
        #endif
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)

        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 7600,
            using: parameters
        )
    }

    public func open() async throws {
        let once = Once()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if once.claim() { continuation.resume() }
                    case .failed(let error), .waiting(let error):
                        // .waiting means no route right now (for example no network). Fail
                        // fast and let the caller decide when to retry.
                        if once.claim() { continuation.resume(throwing: error) }
                    case .cancelled:
                        if once.claim() { continuation.resume(throwing: ByteChannelError.closed) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    public func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func receive(exactly count: Int) async throws -> [UInt8] {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(count)
        while buffer.count < count {
            buffer.append(contentsOf: try await receiveChunk(maxLength: count - buffer.count))
        }
        return buffer
    }

    private func receiveChunk(maxLength: Int) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: maxLength) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: [UInt8](data))
                } else if isComplete {
                    continuation.resume(throwing: ByteChannelError.closed)
                } else {
                    continuation.resume(returning: [])
                }
            }
        }
    }

    public func close() {
        connection.cancel()
    }
}

/// Lets exactly one caller through; used to resume a continuation once.
final class Once: Sendable {
    private let claimed = Mutex(false)

    func claim() -> Bool {
        claimed.withLock { claimed in
            if claimed { return false }
            claimed = true
            return true
        }
    }
}
