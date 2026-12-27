import Foundation
import SwiftUI
import UIKit

/// One overhead image tile of the world map, as drawn by the server's screenshot bot and served
/// by the website at `/tile` (upstream server/Server.cpp `updateMapTiles` and
/// webserver/ScreenshotHandlers.cpp `handleMapTileRequest`).
///
/// Tiles are 256 px square. At zoom level `z` (0 to 6) a tile is 5120 / 2^z metres across, and
/// tile (x, y) covers world x from x·width to (x+1)·width, and the same for y. Tiles exist only
/// around the main world's districts.
struct MapTile: Hashable, Sendable {
    var x: Int
    var y: Int
    var z: Int

    static let zoomLevels = 0...6

    static func width(z: Int) -> Double { 5120 / Double(1 << z) }

    /// The tile's area in world metres (y up).
    var worldRect: CGRect {
        let w = Self.width(z: z)
        return CGRect(x: Double(x) * w, y: Double(y) * w, width: w, height: w)
    }

    /// The website's tile URL. Its y is flipped for leaflet.js, which counts tiles downwards.
    func url(host: String) -> URL? {
        URL(string: "https://\(host)/tile?x=\(x)&y=\(-y - 1)&z=\(z)")
    }

    /// The zoom level whose tiles are at least as sharp as the map at this many points per metre.
    static func zoomLevel(pointsPerMetre: Double) -> Int {
        // A tile is shown at its own size when points per metre = 256 / width = 2^z / 20.
        let ideal = log2(max(pointsPerMetre, 1e-9) * 20).rounded(.up)
        return Int(min(max(ideal, Double(zoomLevels.lowerBound)), Double(zoomLevels.upperBound)))
    }

    /// The tiles at level `z` that overlap a world rectangle.
    static func tiles(covering rect: CGRect, z: Int) -> [MapTile] {
        let w = width(z: z)
        let x0 = Int((rect.minX / w).rounded(.down)), x1 = Int((rect.maxX / w).rounded(.up)) - 1
        let y0 = Int((rect.minY / w).rounded(.down)), y1 = Int((rect.maxY / w).rounded(.up)) - 1
        guard x0 <= x1, y0 <= y1, (x1 - x0 + 1) * (y1 - y0 + 1) <= 400 else { return [] }
        var tiles: [MapTile] = []
        for y in y0...y1 {
            for x in x0...x1 { tiles.append(MapTile(x: x, y: y, z: z)) }
        }
        return tiles
    }

    /// The tile one level out that contains this one.
    var parent: MapTile? {
        z > 0 ? MapTile(x: x >> 1, y: y >> 1, z: z - 1) : nil
    }
}

/// Downloads map tiles and keeps them in memory. Tiles that the server doesn't have
/// (most of the world, away from the districts) are remembered so they aren't asked for again.
@MainActor
final class MapTileLoader: ObservableObject {
    /// Changes when a tile arrives, so the map redraws.
    @Published private(set) var revision = 0

    private var images: [MapTile: Image] = [:]
    private var requested: Set<MapTile> = []
    private var inFlight = 0
    private var queue: [MapTile] = []
    private var host = ""

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 200 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    func image(for tile: MapTile) -> Image? { images[tile] }

    /// Asks for any of these tiles not already asked for. Switching host forgets everything.
    func request(_ tiles: [MapTile], host: String) {
        if host != self.host {
            self.host = host
            images = [:]
            requested = []
            queue = []
            revision &+= 1
        }
        // Newest requests first: they are what is on screen now.
        let new = tiles.filter { requested.insert($0).inserted }
        queue.insert(contentsOf: new, at: 0)
        startDownloads()
    }

    private func startDownloads() {
        while inFlight < 6, !queue.isEmpty {
            let tile = queue.removeFirst()
            guard let url = tile.url(host: host) else { continue }
            inFlight += 1
            let host = self.host
            Task {
                let data = await Self.download(url)
                self.inFlight -= 1
                if host == self.host, let data, let uiImage = UIImage(data: data) {
                    self.images[tile] = Image(uiImage: uiImage)
                    self.revision &+= 1
                }
                self.startDownloads()
            }
        }
    }

    private nonisolated static func download(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }
}
