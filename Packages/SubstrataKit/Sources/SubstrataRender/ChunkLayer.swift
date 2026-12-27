#if canImport(RealityKit)
import Foundation
import RealityKit
import simd
import SubstrataAssets
import SubstrataProtocol
import SubstrataWorld

/// Draws the server's LOD chunks: each 128 m square of the world merged into one model, shown
/// in place of that square's objects once it is more than 150 m from the camera, as upstream
/// `GUIClient` does (`shouldDisplayLODChunk`). This is what lets the whole world be on screen:
/// a few hundred chunk models instead of tens of thousands of objects.
///
/// Chunks are loaded and drawn in groups of 3 x 3 squares, each group one entity whose mesh
/// holds its chunks one after another. With the whole world in view the phone's frame went on
/// preparing draws (one per chunk), not on triangles: groups make it about 20 entities rather
/// than 125. A group near the camera draws only its far squares, by changing the mesh's parts.
///
/// Each square also has a thinned-out set of triangles over the same vertices, at the end of
/// the group's indices. Squares past `Coarse.distance` are drawn from those, again by parts.
///
/// A square's objects only give way once its group has loaded, so nothing goes missing while
/// it downloads.
@MainActor
final class ChunkLayer {
    /// Upstream `CHUNK_DIST_THRESHOLD`: chunks are drawn when their centre is further than this
    /// from the camera, across the ground.
    nonisolated static let nearDistance: Double = 150
    /// A drawn chunk stays drawn until it is this much nearer than `nearDistance`, so moving
    /// about near the boundary doesn't swap the square between its chunk and its objects
    /// (each swap loads and places that square's objects).
    nonisolated static let hysteresis: Double = 20
    /// Squares along each side of a group.
    nonisolated static let groupWidth: Int32 = 3

    let root = Entity()
    private let loader: ResourceLoader
    private let origin: SIMD3<Double>
    /// Makes the material for a part: 0 opaque, 1 transparent.
    private let material: @MainActor (Int) -> any RealityKit.Material
    /// Called when a group finishes loading, so the objects it stands in for can go.
    var onLoaded: (@MainActor () -> Void)?
    /// Called when chunks kept on screen for squares that came near (`lingering`) were taken
    /// away because `linger` ran out, so objects held back for them can be shown.
    var onLingerEnded: (@MainActor () -> Void)?
    /// Called when a chunk's texture can't be had: the chunk is still drawn, in its
    /// materials' plain colours (mostly white, since textured materials are usually white).
    var onTextureFailure: (@MainActor (String, Error) -> Void)?
    var imageBasedLight: Entity?
    /// When set, groups built from now on have the light mixed into their colours
    /// (`ChunkMesh.bakeLight`), for the unlit material: the way to the sun, in the world (Z up).
    var bakedSun: SIMD3<Float>?
    /// Whether snow lies on the chunks (`SnowCover.lay`). It is in their colours, so changing it
    /// builds every group again, from the downloads kept; the old model stays until then.
    var snow = false {
        didSet {
            guard snow != oldValue else { return }
            var again = groups.mapValues(\.chunks)
            for (key, l) in loading { again[key] = l.chunks }
            for (key, chunks) in again { load(key, chunks) }
        }
    }

    /// How the far-off squares are thinned. With the whole world in view the phone drew 1.4
    /// million chunk triangles and fell to 40 fps; without the chunks past 600 m it held 60.
    /// Thinning whole groups past 600 m helped at the edge of the world but not in the
    /// middle, where hardly any group is wholly that far (33 fps, 1.25 of 1.4 million
    /// triangles still drawn), so each square now chooses for itself, and from nearer.
    struct Coarse: Sendable, Equatable {
        /// A square whose centre is further than this is drawn from its coarse triangles.
        var distance: Double = 300
        /// The share of the triangles the coarse set aims to keep.
        var keep: Float = 0.2
        /// How far a vertex may move in the coarse set, in metres.
        var maxError: Float = 1.5
        /// A square keeps the set it shows until it is this far past `distance` either way.
        static let hysteresis: Double = 40
    }
    /// Nil draws every square in full. `keep` and `maxError` are for groups built from now on.
    var coarse: Coarse? = Coarse()

    private struct Group {
        /// The chunks in the mesh, in order, as they were when it was made.
        var chunks: [LODChunk]
        /// Each chunk's span of the mesh's indices.
        var ranges: [Range<Int>]
        /// Each chunk's thinned-out span, after all the full ones; the same as its full span
        /// for a chunk that has none.
        var coarseRanges: [Range<Int>]
        var low: LowLevelMesh
        var entity: ModelEntity
        var bounds: BoundingBox
        var triangles: Int
        /// The spans drawn now.
        var shown: [Range<Int>]
    }

    private var groups: [SIMD3<Int32>: Group] = [:]
    private var loading: [SIMD3<Int32>: (chunks: [LODChunk], task: Task<Void, Never>)] = [:]
    private var failed: Set<String> = []
    /// The squares whose chunk is on screen now: their objects are left out.
    private(set) var drawn: Set<SIMD3<Int32>> = []
    /// The squares with a loaded chunk that are too near for it, as of the last `update`:
    /// their objects stand in for it, so every one of them is drawn, however far it is from
    /// the camera (`WorldRenderer.candidates`).
    private(set) var near: Set<SIMD3<Int32>> = []
    /// Near squares whose chunk stays on screen all the same, because their objects don't fit
    /// in the renderer's object budget (`WorldRenderer.squaresOverBudget`): the nearest
    /// squares get their objects, and the rest keep their chunk, so nothing is left bare.
    /// Takes effect at the next `update`.
    var kept: Set<SIMD3<Int32>> = []
    /// The drawn squares shown from their coarse triangles now.
    private var thinned: Set<SIMD3<Int32>> = []
    /// Squares that have come near and are no longer in `drawn`, so their objects are being
    /// loaded, but whose chunk stays on screen until those objects are there (`release`) or
    /// `linger` has passed, with when each began. Hiding the chunk at once left a hole where
    /// the square had been for as long as its objects took to load: half a second or more
    /// while flying towards a built-up square.
    private var lingering: [SIMD3<Int32>: ContinuousClock.Instant] = [:]
    private var lingerTask: Task<Void, Never>?
    /// The longest a chunk stays on screen after its square came near
    /// (`-SubstrataChunkLinger <seconds>`, 0 for none, as before). Only a safety net: the
    /// renderer takes a chunk away as soon as its square's objects are on screen with their
    /// pictures. It was 5 s, and while flying, objects queued behind others often took longer,
    /// so the square went empty until they came.
    nonisolated static let linger: Duration = {
        let seconds = UserDefaults.standard.object(forKey: "SubstrataChunkLinger") == nil
            ? 20 : UserDefaults.standard.double(forKey: "SubstrataChunkLinger")
        return .milliseconds(Int(max(seconds, 0) * 1000))
    }()
    var lingeringSquares: Set<SIMD3<Int32>> { Set(lingering.keys) }
    func isLingering(_ square: SIMD3<Int32>) -> Bool { lingering[square] != nil }
    /// How often a lingering chunk was taken away because `linger` ran out, not because its
    /// square's objects were ready, since launch. Each is a square that may have shown a gap.
    private(set) var lingerExpired = 0

    /// Whether a chunk that is not far any more stays on screen: it was covering its square
    /// until now, or has been lingering (`since`) for less than `limit`.
    nonisolated static func lingers(wasDrawn: Bool, since: ContinuousClock.Instant?, now: ContinuousClock.Instant,
                                    limit: Duration) -> ContinuousClock.Instant? {
        guard limit > .zero else { return nil }
        if let since { return now - since < limit ? since : nil }
        return wasDrawn ? now : nil
    }

    /// Takes the lingering chunks off screen, except those of `pending` squares, whose
    /// objects are still loading.
    func release(keeping pending: Set<SIMD3<Int32>>) {
        let before = lingering.count
        lingering = lingering.filter { pending.contains($0.key) }
        guard lingering.count != before else { return }
        refresh()
    }

    /// Places everything again as `update` last did, keeping word of a change for the next one.
    private func refresh() {
        guard let lastCamera else { return }
        let changed = update(camera: lastCamera, maxDistance: lastMaxDistance)
        changedSinceUpdate = changed
    }

    /// Where `update` last placed things, so a group that finishes loading can be placed
    /// straight away rather than flicker until the next update.
    private var lastCamera: SIMD3<Double>?
    private var lastMaxDistance = Double.infinity
    /// Whether a group placed between updates changed what is drawn.
    private var changedSinceUpdate = false

    private(set) var triangles = 0
    /// The chunk triangles on screen now.
    private(set) var drawnTriangles = 0
    /// How many squares are drawn from their coarse triangles now.
    var coarseCount: Int { thinned.count }
    var loadedCount: Int { groups.values.reduce(0) { $0 + $1.chunks.count } }
    var loadingCount: Int { loading.values.reduce(0) { $0 + $1.chunks.count } }
    var failedCount: Int { failed.count }
    var groupCount: Int { groups.count }

    init(loader: ResourceLoader, origin: SIMD3<Double>, material: @escaping @MainActor (Int) -> any RealityKit.Material) {
        self.loader = loader
        self.origin = origin
        self.material = material
        root.name = "chunks"
    }

    /// The group a square belongs to.
    nonisolated static func group(of coords: SIMD3<Int32>) -> SIMD3<Int32> {
        func down(_ v: Int32) -> Int32 { v >= 0 ? v / groupWidth : -((-v + groupWidth - 1) / groupWidth) }
        return SIMD3(down(coords.x), down(coords.y), coords.z)
    }

    /// The chunks the server has sent. Groups with new or rebuilt chunks load again; the old
    /// model stays until the new one is ready, as upstream.
    func set(_ chunks: [SIMD3<Int32>: LODChunk]) {
        var wanted: [SIMD3<Int32>: [LODChunk]] = [:]
        for (coords, chunk) in chunks where chunk.hasModel && !failed.contains(chunk.meshURL) {
            wanted[Self.group(of: coords), default: []].append(chunk)
        }
        for (key, members) in wanted {
            let sorted = members.sorted { ($0.coords.y, $0.coords.x) < ($1.coords.y, $1.coords.x) }
            if groups[key]?.chunks == sorted || loading[key]?.chunks == sorted { continue }
            load(key, sorted)
        }
        for key in loading.keys where wanted[key] == nil {
            loading[key]?.task.cancel()
            loading[key] = nil
        }
        for key in groups.keys where wanted[key] == nil { removeGroup(key) }
    }

    private func removeGroup(_ key: SIMD3<Int32>) {
        guard let g = groups[key] else { return }
        g.entity.removeFromParent()
        triangles -= g.triangles
        for c in g.chunks { drawn.remove(c.coords); thinned.remove(c.coords); lingering[c.coords] = nil }
        groups[key] = nil
    }

    /// Shows the loaded chunks far enough from `camera`, and hides the near ones. Returns
    /// whether the set of drawn squares changed. The renderer passes its focus point, not the
    /// orbiting eye: going round a 60 m orbit swung the eye 120 m and swapped squares in and
    /// out all the way round, a hitch each time.
    /// `maxDistance` leaves out chunks whose centre is further than this, to draw less.
    @discardableResult
    func update(camera: SIMD3<Double>, maxDistance: Double = .infinity) -> Bool {
        lastCamera = camera
        lastMaxDistance = maxDistance
        let placedBetween = changedSinceUpdate
        changedSinceUpdate = false
        var now: Set<SIMD3<Int32>> = []
        var nowThinned: Set<SIMD3<Int32>> = []
        var nowLingering: [SIMD3<Int32>: ContinuousClock.Instant] = [:]
        var nowNear: Set<SIMD3<Int32>> = []
        let time = ContinuousClock().now
        drawnTriangles = 0
        for key in groups.keys {
            guard var g = groups[key] else { continue }
            var spans: [Range<Int>] = []
            for (i, c) in g.chunks.enumerated() {
                guard Self.isWithin(c.coords, maxDistance, of: camera) else { continue }
                let wasDrawn = drawn.contains(c.coords)
                let far = Self.isFar(c.coords, from: camera, drawn: wasDrawn)
                if !far { nowNear.insert(c.coords) }
                guard far || kept.contains(c.coords) else {
                    // Come near: its objects are asked for from now, and the chunk stays on
                    // screen while they load.
                    if let since = Self.lingers(wasDrawn: wasDrawn, since: lingering[c.coords], now: time, limit: Self.linger) {
                        nowLingering[c.coords] = since
                        spans.append(g.ranges[i])
                    } else if lingering[c.coords] != nil {
                        // Its time ran out before its objects were all there: a gap.
                        lingerExpired += 1
                    }
                    continue
                }
                now.insert(c.coords)
                var thin = false
                if let coarse, g.coarseRanges[i] != g.ranges[i] {
                    thin = Self.isCoarse(c.coords, from: camera, distance: coarse.distance, shown: thinned.contains(c.coords))
                }
                if thin { nowThinned.insert(c.coords) }
                spans.append(thin ? g.coarseRanges[i] : g.ranges[i])
            }
            let runs = ChunkMesh.joined(spans)
            if runs != g.shown {
                if !runs.isEmpty { Self.setParts(g.low, runs, bounds: g.bounds) }
                g.shown = runs
                groups[key] = g
            }
            if runs.isEmpty {
                if g.entity.parent != nil { g.entity.removeFromParent() }
            } else if g.entity.parent == nil {
                root.addChild(g.entity)
            }
            drawnTriangles += runs.reduce(0) { $0 + $1.count } / 3
        }
        thinned = nowThinned
        lingering = nowLingering
        near = nowNear
        if !lingering.isEmpty, lingerTask == nil {
            // Nothing else may call `update` before the time is up.
            lingerTask = Task { [weak self] in
                try? await Task.sleep(for: Self.linger + .milliseconds(100))
                guard let self, !Task.isCancelled else { return }
                self.lingerTask = nil
                if !self.lingering.isEmpty {
                    self.refresh()
                    self.onLingerEnded?()
                }
            }
        }
        guard now != drawn else { return placedBetween }
        drawn = now
        return true
    }

    /// Whether a drawn square is far enough from `camera` for its coarse triangles. One that
    /// shows them already (`shown`) keeps them until it is `Coarse.hysteresis` nearer than
    /// `distance`, and one in full stays so until that much further, so standing near the
    /// line doesn't flick the square between the two.
    nonisolated static func isCoarse(_ coords: SIMD3<Int32>, from camera: SIMD3<Double>, distance: Double, shown: Bool) -> Bool {
        Self.distance(coords, to: camera) > distance + (shown ? -Coarse.hysteresis : Coarse.hysteresis)
    }

    nonisolated static func distance(_ coords: SIMD3<Int32>, to camera: SIMD3<Double>) -> Double {
        let c = LODChunk(coords: coords).centre
        let dx = c.x - camera.x, dy = c.y - camera.y
        return (dx * dx + dy * dy).squareRoot()
    }

    private static func setParts(_ low: LowLevelMesh, _ runs: [Range<Int>], bounds: BoundingBox) {
        low.parts.replaceAll(runs.map { r in
            LowLevelMesh.Part(indexOffset: r.lowerBound * 4, indexCount: r.count,
                              topology: .triangle, materialIndex: 0, bounds: bounds)
        })
    }

    /// Whether `ob` is left out because its square's chunk is drawn. Objects the server keeps
    /// out of chunks (moving ones, upstream `EXCLUDE_FROM_LOD_CHUNK_MESH`) never are.
    func covers(_ ob: WorldObject) -> Bool { Self.covers(ob, drawn: drawn) }

    nonisolated static func covers(_ ob: WorldObject, drawn: Set<SIMD3<Int32>>) -> Bool {
        guard !drawn.isEmpty, ob.flags & excludeFromChunkFlag == 0 else { return false }
        // The server leaves moving objects out of its chunks (upstream `ChunkGenThread`), and
        // parks ("biome: park" objects, the grass between neighbourhoods): with their square's
        // chunk drawn they were left out too, and the ground showed bare dirt.
        if FollowPath.of(ob) != nil || ParkMask.isPark(content: ob.content) { return false }
        return drawn.contains(LODChunk.coords(of: centre(of: ob)))
    }

    /// Upstream `WorldObject::EXCLUDE_FROM_LOD_CHUNK_MESH`.
    nonisolated static let excludeFromChunkFlag: UInt32 = 1 << 9

    nonisolated static func isWithin(_ coords: SIMD3<Int32>, _ distance: Double, of camera: SIMD3<Double>) -> Bool {
        guard distance.isFinite else { return true }
        let c = LODChunk(coords: coords).centre
        let dx = c.x - camera.x, dy = c.y - camera.y
        return dx * dx + dy * dy <= distance * distance
    }

    /// Whether the chunk's centre is far enough from `camera` to draw it. One that is `drawn`
    /// already stays until it is `hysteresis` nearer than that.
    nonisolated static func isFar(_ coords: SIMD3<Int32>, from camera: SIMD3<Double>, drawn: Bool = false) -> Bool {
        let c = LODChunk(coords: coords).centre
        let dx = c.x - camera.x, dy = c.y - camera.y
        let near = drawn ? nearDistance - hysteresis : nearDistance
        return dx * dx + dy * dy > near * near
    }

    /// The middle of the object's world bounding box (upstream `getCentroidWS`), which decides
    /// its square.
    nonisolated static func centre(of ob: WorldObject) -> SIMD3<Double> {
        let local = (ob.boundsMin + ob.boundsMax) / 2 * SceneSpace.useScale(ob.scale)
        let turned = SceneSpace.rotation(of: ob).act(local)
        return ob.position + SIMD3<Double>(turned)
    }

    /// Gives every group fresh materials, for when the vertex colour material arrives after
    /// the first groups: until then they have the plain fallback, which shows white.
    func rematerial() {
        for (_, g) in groups {
            guard var model = g.entity.model else { continue }
            model.materials = (0..<model.materials.count).map { material($0) }
            g.entity.model = model
        }
    }

    func removeAll() {
        for (_, l) in loading { l.task.cancel() }
        loading = [:]
        for (_, g) in groups { g.entity.removeFromParent() }
        groups = [:]
        drawnTriangles = 0
        drawn = []
        lingering = [:]
        lingerTask?.cancel()
        lingerTask = nil
        thinned = []
        triangles = 0
    }

    private func load(_ key: SIMD3<Int32>, _ chunks: [LODChunk]) {
        loading[key]?.task.cancel()
        let loader = self.loader, bakedSun = self.bakedSun, coarse = self.coarse, snow = self.snow
        // Downloads share one queue with the objects', nearest first: a group goes by its
        // nearest square's distance (none yet: straight away).
        let priority = lastCamera.map { camera in chunks.map { Self.distance($0.coords, to: camera) }.min() ?? 0 } ?? 0
        let task = Task { [weak self] in
            let built = await Self.build(chunks, loader: loader, bakedSun: bakedSun, snow: snow, coarse: coarse, priority: priority)
            guard !Task.isCancelled else { return }
            self?.finish(key, chunks, built)
        }
        loading[key] = (chunks, task)
    }

    private struct Built: Sendable {
        /// The chunks that made it into the mesh.
        var chunks: [LODChunk]
        /// Every chunk's vertices, and its indices: each chunk's full triangles, then each
        /// chunk's coarse ones.
        var mesh: MeshData
        var ranges: [Range<Int>]
        var coarseRanges: [Range<Int>]
        var packed: [Float]
        var failedMeshes: [String]
        var textureErrors: [(url: String, error: any Error)]
    }

    /// Downloads and decodes each chunk, and merges them, off the main actor. A chunk whose
    /// mesh fails is left out of the group.
    private nonisolated static func build(_ chunks: [LODChunk], loader: ResourceLoader, bakedSun: SIMD3<Float>?, snow: Bool, coarse: Coarse?,
                                          priority: Double) async -> Built {
        var made: [(LODChunk, MeshData)] = []
        var failedMeshes: [String] = []
        var textureErrors: [(url: String, error: any Error)] = []
        for chunk in chunks {
            if Task.isCancelled { break }
            do {
                let (mesh, textureError) = try await buildOne(chunk, loader: loader, priority: priority)
                if let textureError { textureErrors.append((chunk.combinedArrayTextureURL, textureError)) }
                if mesh.triangleCount > 0 { made.append((chunk, mesh)) } else { failedMeshes.append(chunk.meshURL) }
            } catch {
                failedMeshes.append(chunk.meshURL)
            }
        }
        let parts = made
        return await Task.detached(priority: .utility) {
            let merged = ChunkMesh.merge(parts.map { $0.1 })
            var mesh = merged.mesh
            let ranges = merged.ranges
            if snow { SnowCover.lay(on: &mesh) }
            if let bakedSun { ChunkMesh.bakeLight(&mesh, towardsSun: bakedSun) }
            var coarseRanges = ranges
            if let coarse {
                coarseRanges = ChunkMesh.appendCoarse(to: &mesh, of: parts.map { $0.1 }, ranges: ranges,
                                                      keep: coarse.keep, maxError: coarse.maxError)
            }
            return Built(chunks: parts.map { $0.0 }, mesh: mesh, ranges: ranges, coarseRanges: coarseRanges,
                         packed: RealityMesh.packVertices(mesh),
                         failedMeshes: failedMeshes, textureErrors: textureErrors)
        }.value
    }

    /// One chunk's mesh, coloured, and why its texture couldn't be used if it couldn't.
    private nonisolated static func buildOne(_ chunk: LODChunk, loader: ResourceLoader, priority: Double) async throws -> (MeshData, (any Error)?) {
        let meshBytes = try await loader.data(for: chunk.meshURL, priority: priority)
        // The texture only tints the colours: a chunk is still worth drawing without it.
        var textureBytes: [UInt8]?
        var textureError: (any Error)?
        if !chunk.combinedArrayTextureURL.isEmpty {
            do { textureBytes = try await loader.data(for: chunk.combinedArrayTextureURL, priority: priority) } catch { textureError = error }
        }
        let downloaded = textureBytes, downloadError = textureError
        return try await Task.detached(priority: .utility) {
            let materials = try chunk.materials()
            var textureError = downloadError
            var texture: GPUTexture?
            if let downloaded {
                do { texture = try BasisTexture.decode(downloaded, target: .rgba8) } catch { textureError = error }
            }
            if let texture, ChunkMesh.layerAverages(texture).isEmpty {
                textureError = ChunkMesh.BuildError.unusableTexture("\(texture.format)", levels: texture.levels.count, depth: texture.depth)
            }
            let colours = ChunkMesh.colours(of: materials, texture: texture)
            let mesh = try ChunkMesh.meshData(try BatchedMesh.decode(meshBytes), materialColours: colours)
            return (mesh, textureError)
        }.value
    }

    private func finish(_ key: SIMD3<Int32>, _ chunks: [LODChunk], _ built: Built) {
        guard loading[key]?.chunks == chunks else { return }
        loading[key] = nil
        for e in built.textureErrors { onTextureFailure?(e.url, e.error) }
        failed.formUnion(built.failedMeshes)
        let fullTriangles = built.ranges.reduce(0) { $0 + $1.count } / 3
        guard fullTriangles > 0,
              let low = try? RealityMesh.lowLevelMesh(for: built.mesh, packedVertices: built.packed),
              let resource = try? MeshResource(from: low) else {
            removeGroup(key)
            return
        }
        let entity = makeEntity(resource, name: "chunks \(key.x),\(key.y)")
        let bounds = BoundingBox(min: built.mesh.boundsMin, max: built.mesh.boundsMax)
        // The old model (of a rebuilt chunk) goes as the new one is placed. Its squares stay
        // in `drawn` until then, so they keep their hysteresis.
        if let old = groups[key] {
            old.entity.removeFromParent()
            triangles -= old.triangles
        }
        groups[key] = Group(chunks: built.chunks, ranges: built.ranges, coarseRanges: built.coarseRanges,
                            low: low, entity: entity, bounds: bounds, triangles: fullTriangles, shown: [])
        triangles += fullTriangles
        if let lastCamera {
            let changed = update(camera: lastCamera, maxDistance: lastMaxDistance)
            changedSinceUpdate = changed
        }
        onLoaded?()
    }

    private func makeEntity(_ resource: MeshResource, name: String) -> ModelEntity {
        let entity = ModelEntity(mesh: resource, materials: [material(0)])
        entity.name = name
        // Mesh positions are already in the world, Z up.
        entity.transform = Transform(scale: SIMD3(repeating: 1), rotation: SceneSpace.zUpToYUp,
                                     translation: SIMD3<Float>(SceneSpace.toScene(-origin)))
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        if let imageBasedLight, bakedSun == nil { entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: imageBasedLight)) }
        return entity
    }
}
#endif
