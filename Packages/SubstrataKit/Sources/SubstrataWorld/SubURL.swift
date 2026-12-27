import Foundation
import SubstrataProtocol

/// A `sub://` link to a place in Substrata, as upstream `URLParser::parseURL` reads it:
/// `sub://substrata.info/world?x=1&y=2&z=3&heading=90`, or `sub://substrata.info/parcel/10`.
/// The scheme may be left off.
public struct SubURL: Equatable, Sendable {
    public var host: String
    /// Empty for the main world.
    public var world: String
    /// Where to put our eyes. Nil when the link gives none of x, y and z, which means the
    /// world's spawn point; a coordinate left out of the others is 0, as upstream.
    public var position: SIMD3<Double>?
    /// Degrees from the x axis towards y. 90 (looking along y) unless given.
    public var heading: Double
    public var headingGiven: Bool
    public var parcel: Int?

    public init?(_ link: String) {
        var rest = Substring(link.trimmingCharacters(in: .whitespacesAndNewlines))
        if rest.contains(":") {
            guard let range = rest.range(of: "://"), rest[..<range.lowerBound].lowercased() == "sub" else { return nil }
            rest = rest[range.upperBound...]
        }
        let query: Substring?
        if let q = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: q)...]
            rest = rest[..<q]
        } else {
            query = nil
        }
        var path = ""
        if let slash = rest.firstIndex(of: "/") {
            host = String(rest[..<slash])
            path = String(rest[rest.index(after: slash)...])
        } else {
            host = String(rest)
        }
        // A link comes from an object anyone may have made, and the host is what we connect
        // to (and build web addresses from), so only a plain host name or address is taken:
        // nothing like `user@`, a port, or a path that would change what is reached.
        guard Self.isPlainHost(host) else { return nil }
        parcel = nil
        if path.hasPrefix("parcel/") {
            let digits = path.dropFirst("parcel/".count).prefix { $0.isNumber || $0 == "-" }
            guard let n = Int(digits) else { return nil }
            parcel = n
            path = String(path.dropFirst("parcel/".count + digits.count))
        }
        world = path.removingPercentEncoding ?? path
        heading = 90
        headingGiven = false
        position = nil

        var values: [String: String] = [:]
        for pair in (query ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let value = parts.count > 1 ? String(parts[1]).replacingOccurrences(of: "+", with: " ") : ""
            values[key] = value.removingPercentEncoding ?? value
        }
        func number(_ key: String) -> Double?? {
            guard let text = values[key] else { return .none }
            // "nan" and "inf" read as numbers; a camera sent there breaks the view.
            guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite else { return .some(nil) }
            return .some(value)
        }
        var p = SIMD3<Double>.zero
        var anyCoordinate = false
        for (i, key) in ["x", "y", "z"].enumerated() {
            if let value = number(key) {
                guard let value else { return nil }
                p[i] = value
                anyCoordinate = true
            }
        }
        if anyCoordinate { position = p }
        if let value = number("heading") {
            guard let value else { return nil }
            heading = value
            headingGiven = true
        }
        if let w = values["world"] { world = w }
        if let text = values["parcel"] {
            guard let n = Int(text) else { return nil }
            parcel = n
        }
    }

    /// Whether `host` is empty (this server) or only letters, digits, dots and hyphens, at most
    /// 253 characters: a DNS name or IPv4 address.
    public static func isPlainHost(_ host: String) -> Bool {
        host.utf8.count <= 253 && host.unicodeScalars.allSatisfy {
            $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-")
        }
    }

    /// A server host typed by a person, tidied (lowercased, `sub://` or `https://` and a
    /// trailing slash taken off), or nil unless it is a host name or IPv4 address we can
    /// connect to: dot-separated parts of 1 to 63 letters, digits and hyphens, not starting
    /// or ending with a hyphen. `localhost` is allowed, for a server on the same network.
    public static func serverHost(_ text: String) -> String? {
        var host = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["sub://", "https://", "http://"] where host.hasPrefix(scheme) {
            host.removeFirst(scheme.count)
        }
        while host.hasSuffix("/") { host.removeLast() }
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, isPlainHost(host) else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 || host == "localhost" else { return nil }
        for label in labels {
            guard (1...63).contains(label.count), label.first != "-", label.last != "-" else { return nil }
        }
        return host
    }

    /// Where upstream `Parcel::getVisitPosition` puts a visitor: the parcel's spawn point if
    /// set, else its middle and at least 2 m up.
    public static func visitPosition(of parcel: Parcel) -> SIMD3<Double> {
        if parcel.spawnPoint != .zero, abs(parcel.spawnPoint.x) < 100_000 {
            return parcel.spawnPoint
        }
        let middle = parcel.centre
        return SIMD3(middle.x, middle.y, max((parcel.zBounds.x + parcel.zBounds.y) / 2, 2))
    }
}
