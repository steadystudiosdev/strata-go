import Foundation
import Synchronization
import Testing
import SubstrataTestFixtures
import SubstrataProtocol
import SubstrataNet
@testable import SubstrataAssets

/// A server for download connections that answers `GetFiles` from a dictionary, and counts
/// what it was asked for.
final class FakeResourceServer: ByteChannel, Sendable {
    private struct State {
        var outgoing: [UInt8] = []
        var received: [UInt8] = []
        var requests: [[String]] = []
        var closed = false
    }
    private let files: [String: [UInt8]]
    private let state: Mutex<State>

    init(files: [String: [UInt8]]) throws {
        self.files = files
        state = Mutex(State(outgoing: Array(try GoldenFixtures.bytes("server_handshake_ok").dropLast(8))))
    }

    var requests: [[String]] { state.withLock { $0.requests } }

    func open() async throws {}

    func send(_ bytes: [UInt8]) async throws {
        try state.withLock { s in
            guard !s.closed else { throw ByteChannelError.closed }
            s.received += bytes
            parseRequests(&s)
        }
    }

    func receive(exactly count: Int) async throws -> [UInt8] {
        // Replies are queued as soon as a request arrives, so wait only for the scripted bytes.
        for _ in 0..<1000 {
            let chunk: [UInt8]? = try state.withLock { s in
                guard !s.closed else { throw ByteChannelError.closed }
                guard s.outgoing.count >= count else { return nil }
                let chunk = Array(s.outgoing.prefix(count))
                s.outgoing.removeFirst(count)
                return chunk
            }
            if let chunk { return chunk }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw ByteChannelError.closed
    }

    func close() { state.withLock { $0.closed = true } }

    /// Takes complete GetFiles requests off the front of what the client sent.
    private func parseRequests(_ s: inout State) {
        // The first 12 bytes are the hello.
        var r = BinaryReader(s.received)
        guard (try? r.skip(12)) != nil else { return }
        var requests: [[String]] = []
        var replies: [UInt8] = []
        while true {
            let start = r.offset
            guard let type = try? r.readUInt32(), type == 4001, let n = try? r.readUInt64() else { r = BinaryReader(s.received, offset: start); break }
            var urls: [String] = []
            for _ in 0..<n {
                guard let url = try? r.readString() else { break }
                urls.append(url)
            }
            guard urls.count == Int(n) else { r = BinaryReader(s.received, offset: start); break }
            requests.append(urls)
            for url in urls {
                var w = BinaryWriter()
                if let file = files[url] {
                    w.writeUInt32(0)
                    w.writeUInt64(UInt64(file.count))
                    replies += w.bytes + file
                } else {
                    w.writeUInt32(1)
                    replies += w.bytes
                }
            }
        }
        // Keep only the hello and anything not yet parsed.
        s.received = Array(s.received.prefix(12)) + Array(s.received[r.offset...])
        s.requests += requests
        s.outgoing += replies
    }
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "substrata-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
}

@Suite("Resource cache")
struct ResourceCacheTests {
    @Test func storesAndReadsBack() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ResourceCache(directory: dir)
        #expect(await cache.data(for: "cube_1.bmesh") == nil)
        try await cache.store([1, 2, 3], for: "cube_1.bmesh")
        #expect(await cache.data(for: "cube_1.bmesh") == [1, 2, 3])
        #expect(await cache.totalBytes == 3)

        // A new cache over the same folder finds the file.
        let reopened = ResourceCache(directory: dir)
        #expect(await reopened.contains("cube_1.bmesh"))
        #expect(await reopened.totalBytes == 3)
    }

    @Test func evictsLeastRecentlyUsed() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ResourceCache(directory: dir, maxBytes: 25)
        try await cache.store(Array(repeating: 1, count: 10), for: "a_1.jpg")
        try await Task.sleep(for: .milliseconds(20))
        try await cache.store(Array(repeating: 2, count: 10), for: "b_2.jpg")
        try await Task.sleep(for: .milliseconds(20))
        _ = await cache.data(for: "a_1.jpg") // a is now newer than b.
        try await cache.store(Array(repeating: 3, count: 10), for: "c_3.jpg")

        #expect(await cache.contains("a_1.jpg"))
        #expect(await !cache.contains("b_2.jpg"))
        #expect(await cache.contains("c_3.jpg"))
        #expect(await cache.totalBytes == 20)
    }

    @Test func fileNamesAreSafe() {
        #expect(ResourceCache.fileName(for: "brick_9876.jpg") == "brick_9876.jpg")
        #expect(ResourceCache.fileName(for: "a b/c.png") == "a_32b_47c.png")
        #expect(!ResourceCache.fileName(for: "..").hasPrefix("."))
        #expect(!ResourceCache.fileName(for: "../../etc/passwd").contains("/"))
        let long = String(repeating: "x", count: 300) + ".ktx2"
        #expect(ResourceCache.fileName(for: long).hasSuffix(".ktx2"))
        #expect(ResourceCache.fileName(for: long).count < 100)
    }
}

@Suite("Resource loader")
struct ResourceLoaderTests {
    @Test func downloadsOnceThenUsesTheCache() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mesh = try GoldenFixtures.mesh("Cube_obj_11907297875084081315")
        let server = try FakeResourceServer(files: ["cube_1.bmesh": mesh])
        let loader = ResourceLoader(cache: ResourceCache(directory: dir)) {
            ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in server })
        }

        // Several callers at once share one download.
        async let a = loader.data(for: "cube_1.bmesh")
        async let b = loader.data(for: "cube_1.bmesh")
        let (first, second) = try await (a, b)
        #expect(first == mesh && second == mesh)
        #expect(server.requests.flatMap { $0 } == ["cube_1.bmesh"])

        // Later it comes from disk, and decodes.
        let again = try await loader.data(for: "cube_1.bmesh")
        #expect(again == mesh)
        #expect(server.requests.count == 1)
        #expect(try BatchedMesh.decode(again).vertexCount == 24)
        #expect(await loader.downloadedCount == 1)
    }

    @Test func batchesAndRemembersMisses() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = Dictionary(uniqueKeysWithValues: (0..<6).map { ("tex_\($0).jpg", [UInt8($0)]) })
        let server = try FakeResourceServer(files: files)
        let loader = ResourceLoader(cache: ResourceCache(directory: dir), batchSize: 4) {
            ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in server })
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<6 {
                group.addTask {
                    let bytes = try await loader.data(for: "tex_\(i).jpg")
                    #expect(bytes == [UInt8(i)])
                }
            }
            try await group.waitForAll()
        }
        #expect(server.requests.allSatisfy { $0.count <= 4 })
        #expect(Set(server.requests.flatMap { $0 }) == Set(files.keys))

        await #expect(throws: ResourceLoader.LoadError.notFound("gone_1.jpg")) { try await loader.data(for: "gone_1.jpg") }
        let asked = server.requests.count
        await #expect(throws: ResourceLoader.LoadError.notFound("gone_1.jpg")) { try await loader.data(for: "gone_1.jpg") }
        #expect(server.requests.count == asked) // Not asked again.
    }
}

@Suite("Download order")
struct DownloadOrderTests {
    @Test func nearestGoesFirstThenTheOrderAsked() {
        let queue: [String: (priority: Double, order: Int)] = [
            "far.bmesh": (300, 1), "near.bmesh": (20, 4), "ahead.bmesh": (20, 2),
            "avatar.bmesh": (-.infinity, 5), "mid.bmesh": (90, 3),
        ]
        #expect(ResourceLoader.next(3, of: queue) == ["avatar.bmesh", "ahead.bmesh", "near.bmesh"])
        #expect(ResourceLoader.next(10, of: queue) == ["avatar.bmesh", "ahead.bmesh", "near.bmesh", "mid.bmesh", "far.bmesh"])
        #expect(ResourceLoader.next(4, of: [:]).isEmpty)
    }

    @Test func withdrawingWhatIsNotWaitingDoesNothing() async throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let server = try FakeResourceServer(files: ["a.jpg": [1]])
        let loader = ResourceLoader(cache: ResourceCache(directory: dir)) {
            ResourceDownloadConnection(configuration: .init(), makeChannel: { _ in server })
        }
        #expect(await loader.withdraw(["nothing.jpg"]) == 0)
        #expect(try await loader.data(for: "a.jpg", priority: 50) == [1])
        // Done and cached: nothing left to take back.
        #expect(await loader.withdraw(["a.jpg"]) == 0)
        #expect(await loader.queuedCount == 0)
    }
}
