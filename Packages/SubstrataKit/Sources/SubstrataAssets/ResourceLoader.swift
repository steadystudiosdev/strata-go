import SubstrataNet

/// Gets resources by URL: from the disk cache when it has them, otherwise from the server over
/// a resource download connection, saving what arrives.
///
/// Concurrent requests for one URL share a single download, and waiting URLs go to the server
/// in batches (upstream `DownloadResourcesThread` takes up to 4 per `GetFiles`). URLs the server
/// does not have are remembered for the session and not asked for again, as upstream.
public actor ResourceLoader {
    public enum LoadError: Error, Equatable, CustomStringConvertible {
        case notFound(String)
        /// The server is still generating it; try again in a while.
        case beingProcessed(String)
        case connectionFailed(String)

        public var description: String {
            switch self {
            case .notFound(let url): "the server has no resource \(url)"
            case .beingProcessed(let url): "the server is still processing \(url)"
            case .connectionFailed(let why): "resource download failed: \(why)"
            }
        }
    }

    public typealias ConnectionFactory = @Sendable () -> ResourceDownloadConnection

    public let cache: ResourceCache
    private let makeConnection: ConnectionFactory
    private let batchSize: Int
    private var connection: ResourceDownloadConnection?

    private var waiting: [String: [CheckedContinuation<[UInt8], any Error>]] = [:]
    /// Waiting URLs: priority (lower first), then the order they were asked for.
    private var queue: [String: (priority: Double, order: Int)] = [:]
    private var asked = 0
    private var pumping = false
    private var failedURLs: Set<String> = []
    /// Files the app brings itself, which servers don't have (the hoverboard's model).
    private var provided: [String: [UInt8]] = [:]

    public private(set) var downloadedCount = 0
    public private(set) var downloadedBytes = 0

    public init(cache: ResourceCache, batchSize: Int = 4, makeConnection: @escaping ConnectionFactory) {
        self.cache = cache
        self.batchSize = max(1, batchSize)
        self.makeConnection = makeConnection
    }

    /// The bytes of the resource at `url`.
    /// `urgent` ones go to the front of the queue, ahead of a world's worth of models: someone
    /// waves, and the wave should play now. Otherwise the lowest `priority` goes first, and
    /// equal ones in the order asked for.
    public func data(for url: String, urgent: Bool = false, priority: Double = 0) async throws -> [UInt8] {
        if let bytes = provided[url] { return bytes }
        if let cached = await cache.data(for: url) { return cached }
        if failedURLs.contains(url) { throw LoadError.notFound(url) }
        let priority = urgent ? -Double.infinity : priority

        return try await withCheckedThrowingContinuation { continuation in
            if waiting[url] != nil {
                waiting[url]!.append(continuation)
                if let queued = queue[url], priority < queued.priority { queue[url]!.priority = priority }
                return
            }
            waiting[url] = [continuation]
            asked += 1
            queue[url] = (priority, asked)
            if !pumping {
                pumping = true
                Task { await self.pump() }
            }
        }
    }

    /// Changes the priority of URLs still waiting to be asked for. Others are left alone.
    public func prioritize(_ priorities: [String: Double]) {
        for (url, priority) in priorities where queue[url] != nil {
            queue[url]!.priority = priority
        }
    }

    /// Takes waiting URLs out of the queue: everyone waiting for them gets `CancellationError`.
    /// One already being downloaded is left to finish (and is kept in the cache). Returns how
    /// many were taken out.
    @discardableResult
    public func withdraw(_ urls: [String]) -> Int {
        var count = 0
        for url in urls where queue.removeValue(forKey: url) != nil {
            count += 1
            resolve(url, with: .failure(CancellationError()))
        }
        withdrawnCount += count
        return count
    }

    /// How many URLs `withdraw` took out before they were asked for.
    public private(set) var withdrawnCount = 0
    /// How many URLs are waiting to be asked for.
    public var queuedCount: Int { queue.count }

    /// The `count` URLs to ask for next: lowest priority first, then the order asked for.
    static func next(_ count: Int, of queue: [String: (priority: Double, order: Int)]) -> [String] {
        func before(_ a: (priority: Double, order: Int), _ b: (priority: Double, order: Int)) -> Bool {
            a.priority != b.priority ? a.priority < b.priority : a.order < b.order
        }
        var picked: [(url: String, key: (priority: Double, order: Int))] = []
        for (url, key) in queue {
            if picked.count < count {
                picked.append((url, key))
                picked.sort { before($0.key, $1.key) }
            } else if before(key, picked[picked.count - 1].key) {
                picked[picked.count - 1] = (url, key)
                picked.sort { before($0.key, $1.key) }
            }
        }
        return picked.map(\.url)
    }

    /// Serves `bytes` for `url` from now on, without asking the server or the cache.
    public func provide(_ bytes: [UInt8], for url: String) {
        provided[url] = bytes
    }

    /// Closes the download connection. Later requests open a new one.
    public func disconnect() async {
        await connection?.close()
        connection = nil
    }

    private func pump() async {
        while !queue.isEmpty {
            let batch = Self.next(batchSize, of: queue)
            for url in batch { queue[url] = nil }

            let connection = self.connection ?? makeConnection()
            self.connection = connection
            do {
                let results = try await connection.fetch(batch)
                for url in batch {
                    switch results[url] {
                    case .found(let bytes):
                        downloadedCount += 1
                        downloadedBytes += bytes.count
                        // A full disk should not stop the resource being used now.
                        try? await cache.store(bytes, for: url)
                        resolve(url, with: .success(bytes))
                    case .beingProcessed:
                        resolve(url, with: .failure(LoadError.beingProcessed(url)))
                    case .notFound, nil:
                        failedURLs.insert(url)
                        resolve(url, with: .failure(LoadError.notFound(url)))
                    }
                }
            } catch {
                // The connection is finished; the next batch makes a new one.
                self.connection = nil
                for url in batch {
                    resolve(url, with: .failure(LoadError.connectionFailed(String(describing: error))))
                }
            }
        }
        pumping = false
    }

    private func resolve(_ url: String, with result: Result<[UInt8], any Error>) {
        for continuation in waiting.removeValue(forKey: url) ?? [] {
            continuation.resume(with: result)
        }
    }
}
