/// Downloads and decodes resources and keeps a tally, by kind, of what worked. The Phase 5 check
/// that every resource in a world decodes on device, before there is a renderer to show them.
///
/// Each URL is checked once. Audio and video are counted but not downloaded.
public actor AssetChecker {
    public struct Tally: Sendable, Equatable {
        /// URLs seen of this kind.
        public var requested = 0
        /// Downloaded and decoded (or downloaded, for kinds with no decoder yet).
        public var loaded = 0
        /// Downloaded, but the decoder rejected it.
        public var failed = 0
        /// The server has no such resource.
        public var missing = 0
        /// The server is still making it, or the download failed. Not retried.
        public var unavailable = 0
        /// Counted only: no download for this kind yet.
        public var skipped = 0
        public var bytes = 0
        /// URLs seen, by lowercased file extension ("" for none), so the check page can say
        /// what a kind holds.
        public var extensions: [String: Int] = [:]

        public var finished: Int { loaded + failed + missing + unavailable + skipped }
    }

    public struct Failure: Sendable, Equatable, Identifiable {
        public var url: String
        public var reason: String
        public var id: String { url }
    }

    public struct Report: Sendable, Equatable {
        public var tallies: [ResourceKind: Tally] = [:]
        /// The first failures, oldest first.
        public var failures: [Failure] = []
        public var queued = 0
        public var inFlight = 0

        public init() {}

        public var total: Tally {
            tallies.values.reduce(into: Tally()) { sum, t in
                sum.requested += t.requested
                sum.loaded += t.loaded
                sum.failed += t.failed
                sum.missing += t.missing
                sum.unavailable += t.unavailable
                sum.skipped += t.skipped
                sum.bytes += t.bytes
            }
        }

        public var isIdle: Bool { queued == 0 && inFlight == 0 }
    }

    public static let maxFailuresKept = 50

    private let loader: ResourceLoader
    private let maxConcurrent: Int
    private let decode: @Sendable (ResourceKind, [UInt8]) throws -> Void

    private var seen: Set<String> = []
    private var queue: [String] = []
    private var running = 0
    public private(set) var report = Report()

    /// - Parameter decode: checks the bytes of one resource; throws if they don't decode.
    ///   Defaults to `AssetChecker.decode(kind:bytes:)`.
    public init(loader: ResourceLoader, maxConcurrent: Int = 8,
                decode: (@Sendable (ResourceKind, [UInt8]) throws -> Void)? = nil) {
        self.loader = loader
        self.maxConcurrent = max(1, maxConcurrent)
        self.decode = decode ?? { try AssetChecker.decode(kind: $0, bytes: $1) }
    }

    /// Adds URLs to check. URLs already seen are ignored.
    public func check(_ urls: [String]) {
        for url in urls where seen.insert(url).inserted {
            let kind = ResourceKind(url: url)
            report.tallies[kind, default: Tally()].requested += 1
            report.tallies[kind, default: Tally()].extensions[Self.fileExtension(url), default: 0] += 1
            if kind == .audio || kind == .video {
                report.tallies[kind, default: Tally()].skipped += 1
            } else {
                queue.append(url)
            }
        }
        report.queued = queue.count
        startWorkers()
    }

    /// Decompresses and meshes a voxel group (a voxel object's `compressedVoxels`), at the
    /// subsampling upstream uses for the object's level of detail. `id` names it in the tally and failures, and each
    /// id is checked once.
    public func checkVoxelGroup(id: String, compressed: [UInt8], lodLevel: Int) async {
        guard seen.insert(id).inserted else { return }
        report.tallies[.voxels, default: Tally()].requested += 1
        running += 1
        report.inFlight = running
        let result = await Task.detached(priority: .utility) { () -> String? in
            do {
                let voxels = try VoxelGroup.decompress(compressed)
                let subsample = VoxelMesh.subsample(forLODLevel: lodLevel, voxelCount: voxels.count)
                _ = try VoxelMesh.build(voxels, subsample: subsample)
                return nil
            } catch {
                return String(describing: error)
            }
        }.value
        record(id, .voxels, result.map { .failed($0, compressed.count) } ?? .loaded(compressed.count))
        running -= 1
        report.inFlight = running
        startWorkers()
    }

    /// Stops checking queued URLs. Downloads already started finish.
    public func cancelQueued() {
        for url in queue { seen.remove(url) }
        for url in queue {
            let kind = ResourceKind(url: url)
            report.tallies[kind, default: Tally()].requested -= 1
            report.tallies[kind, default: Tally()].extensions[Self.fileExtension(url), default: 0] -= 1
            if report.tallies[kind]?.extensions[Self.fileExtension(url)] == 0 {
                report.tallies[kind]?.extensions[Self.fileExtension(url)] = nil
            }
        }
        queue.removeAll()
        report.queued = 0
    }

    /// Waits until nothing is queued or downloading. For tests.
    public func waitUntilIdle() async {
        while !report.isIdle {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The lowercased text after the last dot of the last path component, or "".
    static func fileExtension(_ url: String) -> String {
        let name = url.split(separator: "/").last.map(String.init) ?? url
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    private func startWorkers() {
        while running < maxConcurrent, !queue.isEmpty {
            let url = queue.removeFirst()
            running += 1
            report.queued = queue.count
            report.inFlight = running
            Task { await self.run(url) }
        }
    }

    private func run(_ url: String) async {
        let kind = ResourceKind(url: url)
        let outcome: Outcome
        do {
            let bytes = try await loader.data(for: url)
            let decode = self.decode
            let result = await Task.detached(priority: .utility) { () -> String? in
                do {
                    try decode(kind, bytes)
                    return nil
                } catch {
                    return String(describing: error)
                }
            }.value
            outcome = result.map { .failed($0, bytes.count) } ?? .loaded(bytes.count)
        } catch ResourceLoader.LoadError.notFound {
            outcome = .missing
        } catch {
            outcome = .unavailable(String(describing: error))
        }
        record(url, kind, outcome)
        running -= 1
        report.inFlight = running
        startWorkers()
    }

    private enum Outcome {
        case loaded(Int)
        case failed(String, Int)
        case missing
        case unavailable(String)
    }

    private func record(_ url: String, _ kind: ResourceKind, _ outcome: Outcome) {
        var tally = report.tallies[kind, default: Tally()]
        switch outcome {
        case .loaded(let n):
            tally.loaded += 1
            tally.bytes += n
        case .failed(let why, let n):
            tally.failed += 1
            tally.bytes += n
            noteFailure(url, why)
        case .missing:
            tally.missing += 1
        case .unavailable(let why):
            tally.unavailable += 1
            noteFailure(url, why)
        }
        report.tallies[kind] = tally
    }

    private func noteFailure(_ url: String, _ reason: String) {
        guard report.failures.count < Self.maxFailuresKept else { return }
        report.failures.append(Failure(url: url, reason: reason))
    }

    /// Decodes with the client's decoders, and throws what they throw. Kinds with no decoder
    /// yet pass.
    public static func decode(kind: ResourceKind, bytes: [UInt8]) throws {
        switch kind {
        case .mesh:
            let mesh = try BatchedMesh.decode(bytes)
            try mesh.validate()
        case .basisTexture:
            _ = try BasisTexture.decode(bytes, target: .etc)
        case .ktxTexture:
            _ = try KTXTexture.decode(bytes)
        case .imageTexture:
            #if canImport(ImageIO)
            _ = try ImageTexture.decode(bytes)
            #endif
        default:
            break
        }
    }
}
