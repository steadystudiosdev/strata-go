import CryptoKit
import Foundation

/// Downloaded resources on disk (upstream `ResourceManager`), with a size cap. When the cap is
/// passed, the least recently used files go first.
///
/// Resource URLs carry a content hash (`brick_1234567.jpg`), so a cached file never goes stale.
public actor ResourceCache {
    public let directory: URL
    public let maxBytes: Int

    private struct Entry {
        var size: Int
        var lastUse: Date
    }
    private var entries: [String: Entry]?
    public private(set) var totalBytes = 0

    /// - Parameters:
    ///   - directory: created if missing. Use a folder under Caches, so iOS may clear it.
    ///   - maxBytes: default 2 GB.
    public init(directory: URL, maxBytes: Int = 2_000_000_000) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    /// The default cache folder: `Library/Caches/resources`.
    public static var defaultDirectory: URL {
        URL.cachesDirectory.appending(path: "resources", directoryHint: .isDirectory)
    }

    /// The cached bytes for `url`, or nil. Marks the file as just used.
    public func data(for url: String) -> [UInt8]? {
        loadIndexIfNeeded()
        let name = Self.fileName(for: url)
        guard entries?[name] != nil else { return nil }
        let path = directory.appending(path: name)
        guard let data = try? Data(contentsOf: path) else {
            forget(name)
            return nil
        }
        let now = Date()
        entries?[name]?.lastUse = now
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: path.path)
        return [UInt8](data)
    }

    public func contains(_ url: String) -> Bool {
        loadIndexIfNeeded()
        return entries?[Self.fileName(for: url)] != nil
    }

    /// Saves `bytes` for `url`, then evicts old files if the cache is over its cap.
    public func store(_ bytes: [UInt8], for url: String) throws {
        loadIndexIfNeeded()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = Self.fileName(for: url)
        try Data(bytes).write(to: directory.appending(path: name), options: .atomic)
        forget(name)
        entries?[name] = Entry(size: bytes.count, lastUse: Date())
        totalBytes += bytes.count
        evictIfNeeded(keeping: name)
    }

    /// Deletes every cached file.
    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        entries = [:]
        totalBytes = 0
    }

    /// The on-disk name for a URL. Upstream `escapeString`: letters, digits, `_` and `.` are
    /// kept and anything else becomes `_` and its byte value. Names that would be too long for
    /// the file system, or would start with a dot, are replaced by a hash of the URL.
    public static func fileName(for url: String) -> String {
        var name = ""
        for byte in url.utf8 {
            let c = Character(Unicode.Scalar(byte))
            if byte < 0x80, c.isLetter || c.isNumber || c == "_" || c == "." {
                name.append(c)
            } else {
                name += "_\(byte)"
            }
        }
        if name.isEmpty || name.hasPrefix(".") || name.utf8.count > 200 {
            let hash = SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            let ext = url.split(separator: ".").last.map(String.init) ?? ""
            let safeExt = ext.count <= 10 && ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) ? ext : ""
            return safeExt.isEmpty ? hash : "\(hash).\(safeExt)"
        }
        return name
    }

    // MARK: - Index

    private func loadIndexIfNeeded() {
        guard entries == nil else { return }
        var index: [String: Entry] = [:]
        var total = 0
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
        for file in files {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            index[file.lastPathComponent] = Entry(size: size, lastUse: values.contentModificationDate ?? .distantPast)
            total += size
        }
        entries = index
        totalBytes = total
        evictIfNeeded(keeping: nil)
    }

    private func forget(_ name: String) {
        if let old = entries?.removeValue(forKey: name) {
            totalBytes -= old.size
        }
    }

    private func evictIfNeeded(keeping kept: String?) {
        guard totalBytes > maxBytes, let entries else { return }
        let oldestFirst = entries.sorted { $0.value.lastUse < $1.value.lastUse }
        for (name, _) in oldestFirst where totalBytes > maxBytes && name != kept {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
            forget(name)
        }
    }
}
