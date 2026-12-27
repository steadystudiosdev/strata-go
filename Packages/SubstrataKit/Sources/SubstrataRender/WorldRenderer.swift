#if canImport(RealityKit)
import Foundation
import Metal
import OSLog
import RealityKit
import simd
import SubstrataAssets
import SubstrataProtocol
import SubstrataWorld

/// Keeps a RealityKit entity per world object near the camera: adds entities as objects load
/// and come into range, moves them when objects move, and removes them when objects go.
@MainActor
public final class WorldRenderer {
    public struct Options: Sendable {
        /// Objects further than this from the focus point, in metres, are not drawn.
        public var drawDistance: Double = 200
        /// At most this many objects are drawn: the nearest to the focus point. Each object is
        /// at least one draw call, and thousands of them sink the frame rate on a phone.
        public var maxObjects: Int = 1500
        /// Objects further than this from the focus point, in metres, cast no shadow.
        /// Measured on an iPhone 14 Pro Max while orbiting 1,428 objects: every object
        /// casting gave 41 fps, these values 54.5 fps, and no shadows at all 56.9 fps.
        ///
        /// 30 m (was 60): at the world centre a cool phone's GPU
        /// needed ~20 ms a frame, shadows were ~10% of it, and on a hot phone 30 m had gained
        /// about as much as no shadows at all. `-SubstrataShadowDistance 60` is the old reach.
        public var shadowDistance: Double = 30
        /// Objects smaller than this, in metres along their longest side, cast no shadow.
        /// The shadow pass sets up every caster again, so only buildings and other big
        /// things are worth it.
        public var minShadowSize: Float = 5
        /// How the server names model URLs.
        public var urls: ObjectDependencies.Options
        /// Objects left out of the scene, for finding which ones make a view slow on device.
        public var hiddenObjects: Set<UID> = []
        /// Whether to draw the server's LOD chunks (`setChunks`) beyond 150 m from the camera,
        /// in place of the objects in those squares. Off with `-SubstrataLODChunks NO`.
        public var chunks = true
        /// How far out chunks are drawn, in metres from the camera to a chunk's centre.
        /// Infinite draws every one: the whole world.
        public var chunkDistance: Double = .infinity
        /// Draws chunks unlit, with the light mixed into their colours when they load: far
        /// cheaper for the GPU, without shadows or reflections on the far city. The way to
        /// the sun, in the world (Z up); nil draws them lit. Set before chunks load:
        /// `-SubstrataChunkBaked YES`.
        public var chunkBakedSun: SIMD3<Float>?
        /// Works out how each object's parts face this direction to the sun (in the scene,
        /// Y up), to draw them with RealityKit's unlit material, brighter where they face the
        /// sun (`BakedLight`). Nil never does. Set before objects load. Each object's shades are worked out as it loads; they are
        /// drawn while `bakedLightActive` is set.
        public var bakedLightSun: SIMD3<Float>?
        /// Chunks further than this are drawn from thinned-out triangles; 0 draws every chunk
        /// in full. Set before chunks load: `-SubstrataChunkCoarse 300`.
        public var chunkCoarseDistance: Double = 300
        /// The share of its triangles a thinned-out chunk keeps: `-SubstrataChunkCoarseKeep 0.2`.
        public var chunkCoarseKeep: Float = 0.2

        public init(drawDistance: Double = 200, maxObjects: Int = 1500, urls: ObjectDependencies.Options) {
            self.drawDistance = drawDistance
            self.maxObjects = maxObjects
            self.urls = urls
        }
    }

    public struct Stats: Sendable, Equatable {
        public var objects = 0
        public var entities = 0
        public var loading = 0
        public var failed = 0
        public var triangles = 0
        public var meshes = 0
        public var textures = 0
        /// The colour textures held, by the size of what was sent to the GPU, in MB, and the
        /// most that has been. Lightmaps and avatars' textures are not counted.
        public var textureMB = 0.0
        public var textureMBPeak = 0.0
        public var texturesLoading = 0
        public var textureFailures = 0
        /// Objects in range left out for looking too small (`minAngle`, an experiment).
        public var objectsTooSmall = 0
        /// The ways a part that names a picture can end up without one and without a failure
        /// being counted, each since launch: the picture was marked unusable earlier, is a
        /// kind that isn't drawn, its load was cancelled, or it arrived for an object that
        /// could not take it.
        public var texturesSkippedAsFailed = 0
        public var texturesNotDrawable = 0
        public var texturesCancelled = 0
        public var texturesNotTaken = 0
        /// Parts given their usual material while baked light is on, because their colour
        /// comes from the vertices, counted each time one is made.
        public var bakedLightVertexColouredParts = 0
        /// Objects drawn with their lightmap.
        public var lightmaps = 0
        /// Shared entities that draw several objects at once with GPU instancing.
        public var batches = 0
        /// Objects drawn through those batches instead of an entity of their own.
        public var batchedObjects = 0
        /// Server LOD chunk models: loaded, on screen now, still loading, failed, and the
        /// triangles of those loaded.
        public var chunksLoaded = 0
        public var chunksDrawn = 0
        public var chunksLoading = 0
        public var chunksFailed = 0
        public var chunkTriangles = 0
        /// The chunk triangles on screen now: fewer than loaded, as far chunks are thinned.
        public var chunkTrianglesDrawn = 0
        /// `-SubstrataBakedLight YES`: objects drawn with baked light, the parts their meshes
        /// had before and have now (each part is a draw), and materials made for them.
        public var bakedLightActive = false
        /// Main-thread time finding the objects in range (`WorldRenderer.candidates`), in all
        /// and the longest, since `resetTimings`.
        /// Parts that arrived in a plain material because their object had too many to make
        /// materials for in one frame, since launch.
        public var materialsDeferred = 0
        /// Model and texture loads whose object left before they finished, and whose decoded
        /// copy was let go, since launch.
        public var loadsAbandoned = 0
        public var selectMs = 0.0
        public var slowestSelectMs = 0.0
        /// Plain (lit) materials built since launch, not counting ones found already made.
        public var materialsMade = 0
        /// Whether snow lies on what faces up, and the snow materials made for it.
        public var snowCover = false
        public var snowMaterials = 0
        public var bakedLightObjects = 0
        public var bakedLightPartsBefore = 0
        public var bakedLightParts = 0
        public var bakedLightMaterials = 0
        /// Of those materials, the ones cut out by their picture's alpha (blended, so dearer),
        /// and how often a see-through part kept its lit material. `-SubstrataCutouts NO`
        /// draws the cut-outs solid.
        public var bakedLightCutOutMaterials = 0
        public var bakedLightSeeThroughParts = 0
        /// How many chunks are drawn from their thinned-out triangles now.
        public var chunksCoarse = 0
        /// Chunks kept on screen for squares that have come near, while their objects load,
        /// and the most there have been at once.
        public var chunksLingering = 0
        public var chunksLingeringMost = 0
        /// Objects whose model is in the scene but not yet shown, waiting for their pictures
        /// or for the chunk still standing in for their square (`WorldRenderer.heldBack`),
        /// and the most there have been at once.
        /// Lingering chunks taken away because their time ran out before their square's
        /// objects were ready (each a possible gap), since launch.
        public var chunksLingerExpired = 0
        /// Objects that could be drawn past `maxObjects`, at the last update, and the most there
        /// have been: the furthest are left out, and where their square's chunk has gone, that
        /// part of the square is empty.
        /// Near squares whose chunk stays on screen because their objects don't fit in
        /// `maxObjects` (`squaresOverBudget`).
        public var chunksKeptForBudget = 0
        public var candidatesOverCap = 0
        public var candidatesOverCapMost = 0
        public var objectsHeldBack = 0
        public var objectsHeldBackMost = 0
        /// Downloads taken back before they were asked for, because every object that wanted
        /// them had gone, since launch.
        public var downloadsWithdrawn = 0
        /// Why the most recent models and textures failed, newest last (at most
        /// `maxFailureReasons`).
        public var failureReasons: [String] = []

        public static let maxFailureReasons = 20

        /// How often the renderer has changed what is drawn since it started, for tracking
        /// down flicker: models put in the scene and taken out, instanced batches rebuilt,
        /// objects starting or stopping casting a shadow, and objects that moved or were edited.
        public var attached = 0
        public var released = 0
        public var batchBuilds = 0
        public var shadowChanges = 0
        public var objectChanges = 0
        /// The most recent of those changes, newest last, each with the time of day (UTC) to
        /// the millisecond, to match against a screen recording.
        public var recentChanges: [String] = []

        public static let maxRecentChanges = 60

        /// Main-thread time spent bringing entities in line with the objects (`update`) and
        /// regrouping instanced batches, for tracking down hitches: how many passes, the
        /// slowest, and all of them together, in milliseconds.
        public var updates = 0
        public var slowestUpdateMs = 0.0
        public var updateMs = 0.0
        public var rebatches = 0
        public var slowestRebatchMs = 0.0
        public var rebatchMs = 0.0

        public init() {}

        mutating func noteChange(_ text: String) {
            let t = Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 86400)
            let stamp = String(format: "%02d:%02d:%06.3f", Int(t) / 3600, Int(t) % 3600 / 60, t.truncatingRemainder(dividingBy: 60))
            recentChanges.append("\(stamp) \(text)")
            if recentChanges.count > Self.maxRecentChanges {
                recentChanges.removeFirst(recentChanges.count - Self.maxRecentChanges)
            }
        }

        mutating func noteFailure(_ url: String, _ error: Error) {
            failureReasons.append("\(url): \(error)")
            if failureReasons.count > Self.maxFailureReasons {
                failureReasons.removeFirst(failureReasons.count - Self.maxFailureReasons)
            }
        }
    }

    /// Add this to the scene. Its children are the objects.
    public let root = Entity()
    public private(set) var stats = Stats()
    /// Where the scene's origin is in the world. Objects are placed relative to it.
    public private(set) var origin: SIMD3<Double>

    /// Where models come from.
    public let loader: ResourceLoader
    /// Whether to load lightmaps and draw with them (`LightmapMaterial`).
    public let lightmaps: Bool
    /// Scales lightmaps (upstream: 1/π). Changing it redraws the lightmapped objects.
    public var lightmapBrightness: Float = 1 / .pi {
        didSet { if lightmapBrightness != oldValue { relightLightmapped() } }
    }
    private var lightmapTemplate: ShaderGraphMaterial?
    private var vertexColourTemplate: ShaderGraphMaterial?
    private var chunkUnlitMaterial: ShaderGraphMaterial?
    /// Whether objects are drawn with their baked light (`Options.bakedLightSun`) now: the app
    /// turns it on while the phone is warm and slow. Changing it gives every object new
    /// materials; meshes are not touched.
    private var rematerialTask: Task<Void, Never>?
    public var bakedLightActive = false {
        didSet {
            guard bakedLightActive != oldValue else { return }
            stats.bakedLightActive = bakedLightActive
            rematerialGradually()
        }
    }
    /// Lays snow on what faces up (`SnowCover`), lit from this way to the sun (in the scene, Y
    /// up); nil for none. Changing it gives the objects new materials and builds the far chunks
    /// again.
    public var snowSun: SIMD3<Float>? {
        didSet {
            guard snowSun != oldValue else { return }
            stats.snowCover = snowSun != nil
            if options.chunks { chunkLayer.snow = snowSun != nil }
            snowTask?.cancel()
            guard let sun = snowSun else {
                snowMaterial = nil
                snowCache = [:]
                rematerialGradually()
                return
            }
            snowTask = Task { [weak self] in
                do {
                    let material = try await SnowMaterial.load(towardsSun: sun)
                    guard let self, !Task.isCancelled else { return }
                    self.snowMaterial = material
                    self.snowCache = [:]
                    self.rematerialGradually()
                } catch {
                    self?.stats.noteFailure("snow material", error)
                }
            }
        }
    }
    private var snowTask: Task<Void, Never>?
    /// Set once snow is on and its materials have loaded: objects have none until then.
    private var snowMaterial: SnowMaterial?
    private var vertexColourMaterialFailed = false
    private var lightmapMaterialFailed = false
    /// The entity whose `ImageBasedLightComponent` lights the objects, when the view has its
    /// own sky in place of RealityKit's default lighting.
    public var imageBasedLight: Entity?
    private let source: ModelSource
    /// The server's merged models of far-away squares.
    private lazy var chunkLayer: ChunkLayer = {
        let layer = ChunkLayer(loader: loader, origin: origin) { [unowned self] part in self.chunkMaterial(part: part) }
        layer.onLoaded = { [weak self] in
            self?.noteChunkStats()
            self?.onChunksLoaded?()
        }
        layer.onTextureFailure = { [weak self] url, error in self?.stats.noteFailure(url, error) }
        layer.onLingerEnded = { [weak self] in
            self?.revealReady()
            self?.noteChunkStats()
        }
        layer.bakedSun = options.chunkBakedSun
        if options.chunkCoarseDistance > 0 {
            layer.coarse = ChunkLayer.Coarse(distance: options.chunkCoarseDistance, keep: options.chunkCoarseKeep)
        } else {
            layer.coarse = nil
        }
        root.addChild(layer.root)
        return layer
    }()
    /// Called when a chunk model has loaded: call `update` again so the objects it stands in
    /// for can go once it is far enough away.
    public var onChunksLoaded: (@MainActor () -> Void)?
    /// Takes effect at the next `update`.
    public var options: Options
    private var shown: [UID: Shown] = [:]
    /// The objects shown, as triangles to tap, and the collidable ones to walk into and on.
    public let collision = CollisionWorld()
    /// Entities kept on screen while their object's model loads at a new level of detail, so
    /// the object doesn't vanish in between.
    private var retiring: [UID: Shown] = [:]
    private var meshes: [String: MeshResource] = [:]
    private var meshUsers: [String: Int] = [:]
    private var meshTriangles: [String: Int] = [:]
    /// How many objects are waiting for each model to load.
    private var modelWaiters: [String: Int] = [:]
    /// The size of each colour texture held, as sent to the GPU, for `Stats.textureMB`.
    private var textureBytes: [String: Int] = [:]
    private var textureBytesHeld = 0
    private var failedURLs: Set<String> = []

    private struct Shown {
        var object: WorldObject
        var modelKey: String?
        var entity: Entity?
        var task: Task<Void, Never>?
        var lodLevel = 0
        /// Colour texture URLs this entity holds, so the cache knows when they are unused.
        var textureKeys: [String] = []
        var textureTasks: [Task<Void, Never>] = []
        /// Colour textures that have arrived, by material.
        var colourTextures: [Int: TextureResource] = [:]
        var hasLightmapUVs = false
        var hasVertexColours = false
        /// Set when the mesh is this object's own, cut by light (`BakedLight`): what each of
        /// its parts draws.
        var baked: BakedLight.Layout?
        /// How snow lies on each of its materials (`SnowCover`); empty for objects that take none.
        var snow: [SnowCover.Lie] = []
        /// The longest side of the placed model, in metres.
        var size: Float = 0
        var castsShadow = true
        var lightmap: TextureResource?
        var lightmapTask: Task<Void, Never>?
        /// Tells this record from a later one for the same object, for loads that finish late.
        var token = 0
        /// The URLs this record's model and pictures are being downloaded from (with their
        /// fallbacks), so a download nobody wants any more can be taken back.
        var loadingURLs: [String] = []
        /// Pictures asked for and not yet arrived (or failed).
        var picturesPending = 0
        /// The entity is in the scene but hidden (`heldBack`).
        var heldBack = false
    }

    private var textures: [String: TextureResource] = [:]
    private var textureUsers: [String: Int] = [:]
    private var nextToken = 0
    /// How many records are downloading each URL (`Shown.loadingURLs`).
    private var urlWaiters: [String: Int] = [:]
    /// Objects whose new model is attached but hidden, with when: until their pictures have
    /// come (or `pictureWait` has passed), so a new level of detail doesn't replace the old
    /// one with a plain white model; and until the chunk standing in for their square has
    /// gone, so the square swaps from chunk to objects in one frame rather than drawing both.
    private var heldBack: [UID: ContinuousClock.Instant] = [:]
    private var revealTask: Task<Void, Never>?
    /// The longest an attached object waits for its pictures before it is shown anyway.
    static let pictureWait: Duration = .seconds(6)
    /// Where the focus is heading, from how it has been moving: downloads ahead of it go
    /// sooner (`loadPriority`).
    private var travel = TravelEstimate()
    private var lastAhead: SIMD3<Double> = .zero
    private var lastPrioritized: ContinuousClock.Instant?
    /// Added to the priority of a new level of detail for an object already on screen, in
    /// metres: filling an empty spot goes before sharpening one that has something.
    static let levelChangePenalty = 60.0
    private var failedTextures: Set<String> = []

    public init(loader: ResourceLoader, options: Options, origin: SIMD3<Double>, lightmaps: Bool = true) {
        self.loader = loader
        source = ModelSource(loader: loader)
        self.options = options
        self.origin = origin
        self.lightmaps = lightmaps
        root.name = "world"
        if options.chunks { _ = chunkLayer }
        Task { [weak self] in
            do {
                let template = try await VertexColourMaterial.loadTemplate()
                self?.vertexColourTemplate = template
                self?.recolourVertexColoured()
                // Chunks loaded from the cache can beat the template and would stay white.
                if self?.options.chunks == true { self?.chunkLayer.rematerial() }
            } catch {
                self?.noteVertexColourMaterialFailure(error)
            }
        }
        if options.chunks, options.chunkBakedSun != nil {
            Task { [weak self] in
                do {
                    let material = try await ChunkUnlitMaterial.load()
                    self?.chunkUnlitMaterial = material
                    self?.chunkLayer.rematerial()
                } catch {
                    self?.stats.noteFailure("chunk unlit material", error)
                }
            }
        }
        if lightmaps {
            Task { [weak self] in
                do {
                    let template = try await LightmapMaterial.loadTemplate()
                    self?.lightmapTemplate = template
                    self?.relightLightmapped()
                } catch {
                    self?.noteLightmapMaterialFailure(error)
                }
            }
        }
    }

    private func noteVertexColourMaterialFailure(_ error: Error) {
        guard !vertexColourMaterialFailed else { return }
        vertexColourMaterialFailed = true
        stats.noteFailure("vertex colour material", error)
    }

    private func noteLightmapMaterialFailure(_ error: Error) {
        guard !lightmapMaterialFailed else { return }
        lightmapMaterialFailed = true
        stats.noteFailure("lightmap material", error)
    }

    /// Brings the entities in line with the objects: those within the draw distance of
    /// `focus` are shown, the rest are removed. Levels of detail follow the distance from
    /// `camera` (`focus` when not given), as upstream picks them from the camera.
    ///
    /// `live` gives the objects as they are now. With it, nothing here holds on to `objects`
    /// after returning. Holding it while the choice was made in the background meant the next
    /// message from the server copied the whole dictionary, every object in it, on the main
    /// thread: 8% of its time while flying on a phone, in pauses of tens of milliseconds.
    public func update(objects: [UID: WorldObject], focus: SIMD3<Double>, camera: SIMD3<Double>? = nil,
                       live: (@MainActor () -> [UID: WorldObject])? = nil) {
        let eye = camera ?? focus
        lastFocus = focus
        lastAhead = travel.ahead(of: focus, at: ContinuousClock().now)
        // Far squares whose chunk model is drawn leave their objects out, as upstream. Measured
        // from the focus, like the object choice, so orbiting doesn't swap squares.
        var chunksChanged = false
        if options.chunks {
            chunkLayer.imageBasedLight = imageBasedLight
            chunksChanged = chunkLayer.update(camera: focus, maxDistance: options.chunkDistance)
            noteChunkStats()
        }
        var covered: Set<SIMD3<Int32>> = options.chunks ? chunkLayer.drawn : []
        var near: Set<SIMD3<Int32>> = options.chunks ? chunkLayer.near : []
        let range = options.drawDistance, maxObjects = options.maxObjects, hidden = options.hiddenObjects
        // Choosing the objects looks at every one the server sent. Which are in range is
        // worked out here, leaving only ids and distances; picking the nearest of those, a
        // sort, runs in the background.
        let clock = ContinuousClock(), began = clock.now
        var choice = Self.choose(objects, focus: focus, range: range, hidden: hidden, covered: covered, near: near)
        if options.chunks {
            // Near squares, nearest first, get their objects while they all fit in
            // `maxObjects`; the rest keep their chunk. Choosing again only when that changes.
            let full = near.subtracting(chunkLayer.kept)
            let budget = Self.squareBudget(choice.squareCounts, others: choice.others, maxObjects: maxObjects, focus: focus,
                                           full: full)
            let over = budget.over
            alwaysFullExtra = budget.extra
            if over != chunkLayer.kept {
                chunkLayer.kept = over
                chunksChanged = chunkLayer.update(camera: focus, maxDistance: options.chunkDistance) || chunksChanged
                covered = chunkLayer.drawn
                near = chunkLayer.near
                choice = Self.choose(objects, focus: focus, range: range, hidden: hidden, covered: covered, near: near)
                noteChunkStats()
            }
            stats.chunksKeptForBudget = over.count
        }
        stats.objectsTooSmall = choice.tooSmall
        let candidates = choice.candidates
        // Far parks come on top of the budget, so they don't push the squares near the camera
        // over it: counting them in it left the road under the camera drawn by its chunk.
        let cap = maxObjects + choice.farParks + (options.chunks ? alwaysFullExtra : 0)
        stats.candidatesOverCap = max(0, candidates.count - cap)
        stats.candidatesOverCapMost = max(stats.candidatesOverCapMost, stats.candidatesOverCap)
        let ms = (clock.now - began) / .milliseconds(1)
        stats.selectMs += ms
        stats.slowestSelectMs = max(stats.slowestSelectMs, ms)
        let live = RealityMesh.RenderDebug.selectLive ? live : nil
        let kept = live == nil ? objects : nil
        // A choice is dropped only when a newer one has already been applied. Dropping it
        // whenever a newer update had merely started meant that updates arriving faster than
        // choices finish (objects streaming in, chunks loading) could leave nothing applied.
        selection += 1
        let current = selection
        if chunksChanged { chunkChangeSelection = current }
        pendingChunkChange = pendingChunkChange || chunksChanged
        Task { [weak self] in
            let chosen = candidates.count <= cap ? candidates : await Task.detached(priority: .userInitiated) {
                Self.nearest(candidates, cap)
            }.value
            guard let self, current > self.appliedSelection else { return }
            self.appliedSelection = current
            // From the objects as they are now: one that has gone since is left out.
            let source = live?() ?? kept ?? [:]
            var wanted: [UID: WorldObject] = [:]
            wanted.reserveCapacity(chosen.count)
            for c in chosen { wanted[c.uid] = source[c.uid] }
            let changed = self.pendingChunkChange
            self.pendingChunkChange = false
            self.apply(wanted, focus: focus, eye: eye, changed: changed)
        }
    }

    /// Counts `update` calls, and which of them was last applied: a background choice that an
    /// applied newer one overtook is dropped.
    private var selection = 0
    private var appliedSelection = 0
    /// Whether the drawn chunks changed in an update whose choice hasn't been applied yet.
    private var pendingChunkChange = false
    /// The update in which the drawn chunks last changed. Until its choice is applied, the
    /// objects of a square that has just come near haven't been asked for yet.
    private var chunkChangeSelection = 0

    /// Takes away the chunks kept on screen for squares that have come near, once every
    /// object of theirs that is wanted has its entity with its pictures (or can't be had).
    /// The objects held back for them are shown in the same frame (`revealReady`).
    private func settleChunks() {
        guard options.chunks else { return }
        let lingering = chunkLayer.lingeringSquares
        guard !lingering.isEmpty else {
            squaresReady = []
            return
        }
        // Until the choice made when the chunks changed is applied, a square that came near
        // hasn't asked for its objects yet: none is ready.
        guard appliedSelection >= chunkChangeSelection else {
            squaresReady = []
            return
        }
        let attaching = Set(pendingAttaches.map(\.uid))
        var loadingSquares: Set<SIMD3<Int32>> = []
        var waiting: [SIMD3<Int32>: [Double]] = [:]
        var totals: [SIMD3<Int32>: Int] = [:]
        let now = ContinuousClock().now
        for (uid, s) in shown {
            let sq = square(of: s.object)
            guard lingering.contains(sq) else { continue }
            totals[sq, default: 0] += 1
            let loading = s.entity == nil && (s.task != nil || attaching.contains(uid))
            // Attached and hidden, still waiting for its pictures.
            let unready = s.heldBack && !picturesIn(s, since: heldBack[uid], now: now)
            guard loading || unready else { continue }
            loadingSquares.insert(sq)
            waiting[sq, default: []].append(min(Self.distance(s.object, lastFocus), Self.distance(s.object, lastAhead)))
        }
        // Squares whose objects are there: shown a few dozen at a time (`revealReady`), and
        // the chunk goes with the last of them. A busy square near the camera doesn't wait
        // for its last far, small objects (`squareIsReady`).
        squaresReady = lingering.filter { sq in
            Self.squareIsReady(waiting: waiting[sq] ?? [], total: totals[sq] ?? 0)
        }
        loadingSquares.subtract(squaresReady)
        revealReady()
        var pending = loadingSquares
        for uid in heldBack.keys {
            guard let s = shown[uid] else { continue }
            let sq = square(of: s.object)
            if lingering.contains(sq) { pending.insert(sq) }
        }
        chunkLayer.release(keeping: pending)
        noteChunkStats()
    }

    /// Within this of the camera, every object of a square must be in before its chunk goes.
    nonisolated static let readyReach = 60.0
    /// Past `readyReach`, this share of a square's objects may still be loading when its chunk
    /// goes; they show as they come. Waiting for all ~1,000 objects of a city square kept
    /// the flat chunk road under the camera for a long time.
    nonisolated static let readyStragglers = 0.15

    /// Whether a lingering square may give up its chunk, given the distances of its objects
    /// still loading (`waiting`) and how many objects it has in all.
    nonisolated static func squareIsReady(waiting: [Double], total: Int) -> Bool {
        if waiting.isEmpty { return true }
        guard waiting.allSatisfy({ $0 > readyReach }) else { return false }
        return Double(waiting.count) <= readyStragglers * Double(total)
    }

    /// Lingering squares whose objects are loaded with their pictures, as of the last
    /// `settleChunks`: their held-back objects may be shown.
    private var squaresReady: Set<SIMD3<Int32>> = []
    /// The most held-back objects shown in one pass. Showing nearly a thousand at once, a
    /// whole square's worth, stalled the phone for seconds.
    static let revealsPerPass = 40

    /// The objects to draw: within `range` of `focus`, not hidden, not stood in for by a drawn
    /// chunk, and the nearest `maxObjects` of those.
    nonisolated static func select(_ objects: [UID: WorldObject], focus: SIMD3<Double>, range: Double, maxObjects: Int,
                                   hidden: Set<UID>, covered: Set<SIMD3<Int32>>) -> [UID: WorldObject] {
        let chosen = nearest(candidates(objects, focus: focus, range: range, hidden: hidden, covered: covered), maxObjects)
        var wanted: [UID: WorldObject] = [:]
        wanted.reserveCapacity(chosen.count)
        for c in chosen { wanted[c.uid] = objects[c.uid] }
        return wanted
    }

    /// An object that could be drawn, and how far it is from the focus.
    struct Candidate: Sendable {
        var uid: UID
        var distance: Double
        /// Lower is kept first when there are more than `maxObjects` (`rank(distance:size:)`).
        var rank: Double

        init(uid: UID, distance: Double, size: Double = 1) {
            self.uid = uid
            self.distance = distance
            rank = Self.rank(distance: distance, size: size)
        }

        /// Within this distance objects are kept first, nearest first, however small.
        static let alwaysNear = 30.0

        /// How much an object shows on screen, inverted: its distance over its size. Ranking
        /// by distance alone filled the 1,500 places at the city centre with everything
        /// within 111 m, half of it smaller than half a metre, and left the buildings from
        /// there to 200 m out, in squares whose chunk had already gone: bare ground.
        static func rank(distance: Double, size: Double) -> Double {
            distance <= alwaysNear ? distance - 1_000_000 : distance / max(size, 0.2)
        }
    }

    /// The longest side of `ob`'s box as placed, in metres.
    nonisolated static func size(of ob: WorldObject) -> Double {
        let extent = (ob.boundsMax - ob.boundsMin) * abs(SceneSpace.useScale(ob.scale))
        return Double(extent.max())
    }

    /// The objects within `range` of `focus`, not hidden and not stood in for by a drawn chunk.
    /// Only ids and distances: objects are big, and copying them around showed up on device.
    /// Nearest to the focus, not to the camera: the camera orbits the focus, and ranking by
    /// the camera swapped buildings in and out at the limit as it went round.
    ///
    /// Objects in a `near` square (one with a chunk too near to draw) are taken whatever their
    /// distance. A chunk goes when its square's centre comes within 130-150 m across the
    /// ground, but the square reaches 90 m further, and the range (200 m) is measured in 3D:
    /// the far side of the square, or all of it when flying high, had neither its chunk nor
    /// its objects until the camera came nearer.
    nonisolated static func candidates(_ objects: [UID: WorldObject], focus: SIMD3<Double>, range: Double,
                                       hidden: Set<UID>, covered: Set<SIMD3<Int32>>,
                                       near: Set<SIMD3<Int32>> = []) -> [Candidate] {
        choose(objects, focus: focus, range: range, hidden: hidden, covered: covered, near: near).candidates
    }

    nonisolated static let budgetHysteresis = 40.0
    /// Experiment, off by default: objects whose longest side over their distance is below
    /// this aren't drawn (`-SubstrataMinAngle 0.004`: about 2 px on the phone's screen).
    nonisolated static let minAngle = UserDefaults.standard.double(forKey: "SubstrataMinAngle")
    /// Experiment: levels of detail are chosen as if objects were this many times further
    /// away (`-SubstrataLODDistanceScale f`; 1, the default, is upstream's choice). 2 drew
    /// 400k triangles instead of 663k and held ~125 MB less at the world centre with the
    /// same frame rate, but the level also picks each picture's size, so signs and other
    /// text went blurry.
    nonisolated static let lodDistanceScale: Double = {
        let v = UserDefaults.standard.double(forKey: "SubstrataLODDistanceScale")
        return v > 0 ? v : 1
    }()
    /// Objects the squares beside the camera need beyond `maxObjects` (`squareBudget`).
    private var alwaysFullExtra = 0
    /// How far park objects ("biome: park" grass) are drawn. The server leaves them out of its
    /// chunks, so past the object range they were bare dirt until flown over. As far as trees
    /// are drawn (`TreeRenderer.Reach.cool`), so a park's trees never stand on bare ground.
    nonisolated static let parkRange = 1500.0

    struct Choice: Sendable {
        var candidates: [Candidate] = []
        /// How many objects each near square holds, drawn or not.
        var squareCounts: [SIMD3<Int32>: Int] = [:]
        /// Candidates not in a near square (in range, where no chunk stands in).
        var others = 0
        /// Parks beyond the range, taken on top of the budget: a few big flat objects.
        var farParks = 0
        /// Objects left out for looking too small from where they are (`minAngle`).
        var tooSmall = 0
    }

    /// `candidates`, and what `squaresOverBudget` needs.
    nonisolated static func choose(_ objects: [UID: WorldObject], focus: SIMD3<Double>, range: Double,
                                   hidden: Set<UID>, covered: Set<SIMD3<Int32>>,
                                   near: Set<SIMD3<Int32>>) -> Choice {
        var choice = Choice()
        // No object of a near square is further than this from the focus across the ground
        // (by its centre; its position may be off that by its size, hence the margin).
        let squareReach = ChunkLayer.nearDistance + LODChunk.width * 0.75 + 100
        for (uid, ob) in objects {
            guard !hidden.contains(uid) else { continue }
            let d = distance(ob, focus)
            var square: SIMD3<Int32>?
            if !near.isEmpty, d <= range || groundDistance(ob, focus) <= squareReach {
                let s = LODChunk.coords(of: ChunkLayer.centre(of: ob))
                if near.contains(s) {
                    square = s
                    choice.squareCounts[s, default: 0] += 1
                }
            }
            guard d <= range || square != nil else {
                // Parks have no chunk to stand in for them, so they are drawn further out.
                if d <= parkRange, ParkMask.isPark(content: ob.content) {
                    choice.candidates.append(Candidate(uid: uid, distance: d, size: size(of: ob)))
                    choice.farParks += 1
                }
                continue
            }
            if !covered.isEmpty && ChunkLayer.covers(ob, drawn: covered) { continue }
            let obSize = size(of: ob)
            // Experiment (`-SubstrataMinAngle`): an object that would cover only a pixel or two
            // from here isn't drawn until the camera comes nearer.
            if minAngle > 0, d > 30, obSize / d < minAngle {
                choice.tooSmall += 1
                continue
            }
            choice.candidates.append(Candidate(uid: uid, distance: d, size: obSize))
            if square == nil { choice.others += 1 }
        }
        return choice
    }

    /// The near squares whose objects don't fit in `maxObjects`: squares are taken nearest
    /// first, after `others`, until the next one's objects would not fit; it and every square
    /// beyond it keep their chunk. So the nearest squares are drawn in full and the rest by
    /// their chunk, and no square is left half drawn: with the nearest 1,500 objects drawn
    /// and the chunks of their squares gone, everything from 111 m out at the city centre was
    /// bare ground.
    ///
    /// Squares drawn in `full` now count as `budgetHysteresis` metres nearer, so a park whose
    /// square sits at the edge of the budget doesn't swap between its objects and its chunk
    /// as the camera moves. The budget itself is never exceeded: letting full squares use 10%
    /// more put more objects in than the cap, so the furthest were cut and squares were left
    /// half drawn, and the phone sat at the cap all the time. The one exception is the square
    /// under the camera, always drawn in full.
    nonisolated static func squaresOverBudget(_ counts: [SIMD3<Int32>: Int], others: Int, maxObjects: Int,
                                              focus: SIMD3<Double>, full: Set<SIMD3<Int32>> = []) -> Set<SIMD3<Int32>> {
        squareBudget(counts, others: others, maxObjects: maxObjects, focus: focus, full: full).over
    }

    /// How near a square's edge must come to the camera for it to be drawn in full whatever
    /// the budget: a square's chunk has no pictures, so a road a few metres ahead drawn by
    /// it shows as a flat grey slab.
    ///
    /// 60 m (was 32): standing on the plaza, more than 32 m from the next
    /// squares, the buildings 40 to 100 m away were their chunk (plain boxes, the cafe a black
    /// slab, glass flat blue), which looked blocky.
    nonisolated static let alwaysFullReach = 60.0
    /// A square already in full stays so until its edge is this much further off, so
    /// hovering at the limit doesn't swap a thousand objects for a chunk and back.
    nonisolated static let alwaysFullHysteresis = 24.0
    // The cap grows by all those squares need. Clamping it (500 over) left ~1,850
    // objects of those squares, chunk already gone, undrawn at the world centre: holes. The
    // frame rate was no better for it (26 / 27 fps hot vs 29 / 25 unclamped).

    /// How far `focus` is from the nearest point of a square, across the ground (0 inside it).
    nonisolated static func edgeDistance(_ s: SIMD3<Int32>, to focus: SIMD3<Double>) -> Double {
        let w = LODChunk.width
        let x0 = Double(s.x) * w, y0 = Double(s.y) * w
        let dx = max(x0 - focus.x, 0, focus.x - (x0 + w))
        let dy = max(y0 - focus.y, 0, focus.y - (y0 + w))
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Which near squares keep their chunk (`over`), and how many objects the squares drawn
    /// in full regardless (`alwaysFullReach`) need beyond `maxObjects` (`extra`).
    nonisolated static func squareBudget(_ counts: [SIMD3<Int32>: Int], others: Int, maxObjects: Int,
                                         focus: SIMD3<Double>, full: Set<SIMD3<Int32>> = [])
        -> (over: Set<SIMD3<Int32>>, extra: Int) {
        func key(_ s: SIMD3<Int32>) -> Double {
            ChunkLayer.distance(s, to: focus) - (full.contains(s) ? budgetHysteresis : 0)
        }
        let order = counts.keys.sorted { (key($0), $0.x, $0.y) < (key($1), $1.x, $1.y) }
        var left = maxObjects - others
        var over: Set<SIMD3<Int32>> = []
        // The squares under and right beside the camera are always drawn in full, however
        // many objects they have: their chunks, without pictures, are no stand-in close up.
        func always(_ s: SIMD3<Int32>) -> Bool {
            edgeDistance(s, to: focus) <= alwaysFullReach + (full.contains(s) ? alwaysFullHysteresis : 0)
        }
        for square in order where always(square) {
            left -= counts[square] ?? 0
        }
        let extra = max(0, -left)
        for square in order where !always(square) {
            let n = counts[square] ?? 0
            if over.isEmpty && n <= left {
                left -= n
            } else {
                over.insert(square)
            }
        }
        return (over, extra)
    }

    nonisolated static func groundDistance(_ ob: WorldObject, _ p: SIMD3<Double>) -> Double {
        let dx = ob.position.x - p.x, dy = ob.position.y - p.y
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The `maxObjects` of `candidates` that show most (`Candidate.rank`).
    nonisolated static func nearest(_ candidates: [Candidate], _ maxObjects: Int) -> [Candidate] {
        guard candidates.count > maxObjects else { return candidates }
        var sorted = candidates
        sorted.sort { $0.rank < $1.rank }
        sorted.removeLast(sorted.count - max(maxObjects, 0))
        return sorted
    }

    /// Brings the entities in line with `wanted` (from `select`).
    private func apply(_ wanted: [UID: WorldObject], focus: SIMD3<Double>, eye: SIMD3<Double>, changed chunksChanged: Bool) {
        let clock = ContinuousClock(), began = clock.now
        defer {
            let ms = (clock.now - began) / .milliseconds(1)
            stats.updates += 1
            stats.updateMs += ms
            stats.slowestUpdateMs = max(stats.slowestUpdateMs, ms)
        }
        // Whether anything drawn changed. A pass that changes nothing leaves the batches and
        // the animated set alone: regrouping 1,500 objects on the main thread is a hitch.
        var changed = chunksChanged
        for uid in shown.keys where wanted[uid] == nil {
            remove(uid)
            changed = true
        }
        for (uid, ob) in wanted {
            let level = lodLevel(of: ob, focus: focus, camera: eye, current: shown[uid]?.lodLevel)
            let key = modelKey(for: ob, lodLevel: level)
            if var s = shown[uid] {
                var ob = ob
                // Vehicles being driven are placed by `move` each frame, between the updates
                // the world copy gets, and path objects by `animate`. (A script edited to no
                // longer follow a path puts the object back where the world says.)
                let onPath = FollowPath.of(ob) != nil
                if onPath { pathOwn[uid] = (ob.axis, ob.angle) }
                if driven.contains(uid) || onPath {
                    ob.position = s.object.position
                    ob.axis = s.object.axis
                    ob.angle = s.object.angle
                }
                if s.object != ob {
                    let wasSolid = Self.isCollidable(s.object)
                    s.object = ob
                    if let e = s.entity { place(e, ob) }
                    if Self.isCollidable(ob) != wasSolid {
                        collision.setSolid(uid, Self.isCollidable(ob))
                    }
                    collision.move(uid, to: CollisionWorld.Placement(ob))
                    shown[uid] = s
                    if let k = batchOf[uid] { batches[k]?.dirty = true }
                    stats.objectChanges += 1
                    changed = true
                }
                if let e = s.entity {
                    let casts = wantsShadow(ob, size: s.size)
                    if casts != s.castsShadow {
                        s.castsShadow = casts
                        setCastsShadow(e, casts)
                        stats.shadowChanges += 1
                        note("shadow \(casts ? "on" : "off") \(uid)")
                        shown[uid] = s
                        // Casters leave their batch, and objects that stop casting can join one.
                        changed = true
                    }
                }
                // A new model (edited, or a different level of detail) replaces the old one. The
                // old entity stays until the new one is ready; an edited object's goes at once.
                if s.modelKey != key {
                    let sameModel = s.object.modelURL == ob.modelURL && s.object.compressedVoxels == ob.compressedVoxels
                    shown[uid] = nil
                    // One still held back never showed: whatever is on screen for it (in
                    // `retiring`, or its square's chunk) stays until the next is ready.
                    if sameModel, s.entity != nil, !s.heldBack {
                        if let older = retiring.updateValue(s, forKey: uid) { release(older) }
                    } else {
                        release(s)
                    }
                    show(uid, ob, key: key, lodLevel: level)
                    changed = true
                }
            } else {
                show(uid, ob, key: key, lodLevel: level)
                changed = true
            }
        }
        stats.objects = shown.count
        stats.entities = shown.values.filter { $0.entity != nil }.count + retiring.count
        settleChunks()
        revealReady()
        prioritizeDownloads()
        guard changed else { return }
        animated = [:]
        var paths: [UID: FollowPath] = [:]
        for (uid, s) in shown {
            if let script = WinterScript.cached(s.object.script), script.changesWithTime { animated[uid] = script }
            if let path = FollowPath.of(s.object) { paths[uid] = path }
        }
        for uid in self.paths.keys where paths[uid] == nil { pathOwn[uid] = nil }
        self.paths = paths
        scheduleRebatch()
    }

    /// Takes away the entity a new level of detail replaced, once the new one is on screen
    /// (or can't be loaded).
    private func retire(_ uid: UID) {
        if let old = retiring.removeValue(forKey: uid) { release(old) }
    }

    /// Starts the update and rebatch timings (`Stats.updates` and the rest) again from zero,
    /// so a stretch of a benchmark can be measured on its own.
    public func resetTimings() {
        stats.updates = 0
        stats.slowestUpdateMs = 0
        stats.updateMs = 0
        stats.rebatches = 0
        stats.slowestRebatchMs = 0
        stats.rebatchMs = 0
        stats.selectMs = 0
        stats.slowestSelectMs = 0
    }

    /// Removes every entity, for a new connection or world.
    public func removeAll() {
        for uid in Array(shown.keys) { remove(uid) }
        for uid in Array(retiring.keys) { retire(uid) }
        for key in Array(batches.keys) { dissolve(key) }
        collision.removeAll()
        if options.chunks { chunkLayer.removeAll() }
        pendingAttaches = []
        arrivals = []
        heldBack = [:]
        urlWaiters = [:]
        materialBacklog = []
        meshes = [:]
        meshUsers = [:]
        meshTriangles = [:]
        modelWaiters = [:]
        textureBytes = [:]
        textureBytesHeld = 0
        stats.textureMB = 0
        failedURLs = []
        for texture in textures.values { RealityTexture.forgetOpacity(of: texture) }
        textures = [:]
        materialCache = [:]
        materialKeysByTexture = [:]
        vertexColourCache = [:]
        snowCache = [:]
        textureUsers = [:]
        failedTextures = []
        stats = Stats()
    }

    // MARK: -

    private var lastFocus: SIMD3<Double> = .zero

    private static let changeLog = Logger(subsystem: "SubstrataKit", category: "changes")

    /// Records a change to what is drawn, in `stats.recentChanges` and the device log
    /// (category "changes").
    private func note(_ text: String) {
        stats.noteChange(text)
        Self.changeLog.debug("\(text, privacy: .public)")
    }

    /// The level of detail to draw `ob` at. Upstream's follows each object's distance from the
    /// camera; but upstream's camera walks through the world, and ours circles a point, so that
    /// swapped models, and with them their shadows, on every turn round (`steadyLODDistance`).
    private func lodLevel(of ob: WorldObject, focus: SIMD3<Double>, camera: SIMD3<Double>, current: Int?) -> Int {
        var ob = ob
        // A path object is where its path put it, not where its own position says.
        if paths[ob.uid] != nil, let placed = shown[ob.uid]?.object { ob.position = placed.position }
        return Self.lodLevel(of: ob, distance: Self.steadyLODDistance(ob, focus: focus, camera: camera) * Self.lodDistanceScale,
                             current: current)
    }

    /// The level of detail at `distance`, keeping `current` until the distance is clearly past
    /// the boundary (`lodHysteresis`). Without the margin an object sitting at a boundary
    /// swapped models every second on device as the camera wobbled, loading and dropping
    /// meshes each time.
    nonisolated static func lodLevel(of ob: WorldObject, distance: Double, current: Int?) -> Int {
        lodLevel(of: ob, distance: distance, current: current, minLevel: minObjectLODLevel)
    }

    /// As above, never nearer than `minLevel` (see `minObjectLODLevel`).
    nonisolated static func lodLevel(of ob: WorldObject, distance: Double, current: Int?, minLevel: Int) -> Int {
        func level(_ d: Double) -> Int { max(minLevel, ObjectDependencies.lodLevel(of: ob, distance: d)) }
        let chosen = level(distance)
        guard let current, current != chosen else { return chosen }
        let nearer = level(distance / lodHysteresis)
        let further = level(distance * lodHysteresis)
        return (nearer...further).contains(current) ? current : chosen
    }

    /// Experiment, off by default: the nearest level of detail objects are drawn at.
    /// Upstream's web client on phones (Dec 9 2026, "low memory mode") asks for level 0 at
    /// nearest, so close objects never fetch level -1: the original model and pictures, up to
    /// 4096 px. Level 0 pictures are at most 1024 px. `-SubstrataMinObjectLOD 0` does the same
    /// here; -1 (the default) is upstream's desktop choice.
    public nonisolated static let minObjectLODLevel: Int = {
        guard UserDefaults.standard.object(forKey: "SubstrataMinObjectLOD") != nil else { return -1 }
        return min(2, max(-1, UserDefaults.standard.integer(forKey: "SubstrataMinObjectLOD")))
    }()

    /// How far past a level-of-detail boundary, as a ratio of distances, before an object
    /// changes level.
    nonisolated static let lodHysteresis = 1.15

    /// A distance for choosing the level of detail that stays the same as the camera orbits:
    /// as if the camera sat at its distance from the focus, straight above it. It is the
    /// object's true distance when the camera is square on to it, and the middle of the range
    /// it sweeps through over an orbit.
    nonisolated static func steadyLODDistance(_ ob: WorldObject, focus: SIMD3<Double>, camera: SIMD3<Double>) -> Double {
        let fromFocus = ObjectDependencies.lodCentre(of: ob) - focus
        let orbit = camera - focus
        return ((fromFocus * fromFocus).sum() + (orbit * orbit).sum()).squareRoot()
    }

    /// Whether an object is worth a place in the shadow pass (see `Options`).
    private func wantsShadow(_ ob: WorldObject, size: Float) -> Bool {
        size >= options.minShadowSize && Self.distance(ob, lastFocus) - Double(size) <= options.shadowDistance
            && MaterialStyle.castsShadow(ob.materials)
    }

    /// A margin on a shadow caster's culling bounds big enough that it always counts as in
    /// view. RealityKit leaves objects outside the camera's view out of the shadow pass too.
    /// A screen recording from an iPhone showed part of an off-screen building's shadow
    /// switching on and off every few frames with the camera still, with a margin of the
    /// caster's longest side, which is about as far as its shadow reaches, so its bounds
    /// ended near the edge of the view. In metres.
    static let shadowCasterMargin: Float = 2000

    /// Sets whether `entity` casts a shadow, and with it the margin on its culling bounds
    /// (`shadowCasterMargin`).
    private func setCastsShadow(_ entity: Entity, _ casts: Bool) {
        entity.components.set(DynamicLightShadowComponent(castsShadow: casts))
        guard var model = entity.components[ModelComponent.self] else { return }
        // The margin is in the model's own units, before the entity's scale.
        let smallestScale = max(abs(entity.scale).min(), 0.001)
        let margin = casts ? Self.shadowCasterMargin / smallestScale : 0
        if model.boundsMargin != margin {
            model.boundsMargin = margin
            entity.components.set(model)
        }
    }

    nonisolated static func distance(_ ob: WorldObject, _ p: SIMD3<Double>) -> Double {
        // A path object (a monorail carriage) may be anywhere along its path, not where its
        // own position says: the nearest point of the box round its path.
        if let path = FollowPath.of(ob) {
            let b = path.bounds
            let d = pointwiseMin(pointwiseMax(p, b.min), b.max) - p
            return (d * d).sum().squareRoot()
        }
        let d = ob.position - p
        return (d * d).sum().squareRoot()
    }

    /// What identifies the model an object shows: its mesh URL, or its voxels at a subsampling.
    private func modelKey(for ob: WorldObject, lodLevel: Int) -> String? {
        if ob.type == .voxelGroup {
            return ob.compressedVoxels.isEmpty ? nil : "voxels:\(ob.uid):\(lodLevel)"
        }
        guard !ob.modelURL.isEmpty else { return nil }
        // The app's own hoverboard model has no optimised or LOD versions.
        if ob.modelURL == SummonedVehicle.hoverboardModelURL { return ob.modelURL }
        let minLevel = ObjectDependencies.minModelLODLevel(of: ob)
        let level = min(max(lodLevel, minLevel), Int(ob.maxModelLODLevel))
        return AssetURLs.modelURL(base: ob.modelURL, minLODLevel: minLevel, lodLevel: level,
                                  optimised: options.urls.optimisedMeshes, optimisedVersion: options.urls.optimisedMeshVersion)
    }

    /// What to try when the server has no file for an object's model at its level of detail:
    /// the levels below, down to the object's lowest, each optimised then plain. Some uploads
    /// never got every level made. Upstream shows nothing for these.
    private func modelFallbacks(for ob: WorldObject, lodLevel: Int, key: String) -> [String] {
        guard !ob.modelURL.isEmpty else { return [] }
        let minLevel = ObjectDependencies.minModelLODLevel(of: ob)
        let level = min(max(lodLevel, minLevel), Int(ob.maxModelLODLevel))
        var urls: [String] = []
        for l in stride(from: level, through: minLevel, by: -1) {
            for optimised in [options.urls.optimisedMeshes, false] {
                let url = AssetURLs.modelURL(base: ob.modelURL, minLODLevel: minLevel, lodLevel: l, optimised: optimised,
                                             optimisedVersion: options.urls.optimisedMeshVersion)
                if url != key && !urls.contains(url) { urls.append(url) }
            }
        }
        return urls
    }

    /// The same for a colour texture: the levels below, down to the material's lowest.
    private func textureFallbacks(base: String, minLODLevel: Int, lodLevel: Int, hasAlpha: Bool, url: String) -> [String] {
        var urls: [String] = []
        guard lodLevel > minLODLevel else { return urls }
        for l in stride(from: lodLevel - 1, through: minLODLevel, by: -1) {
            let candidate = AssetURLs.textureURL(base: base, minLODLevel: minLODLevel, lodLevel: l, hasAlpha: hasAlpha,
                                                 basis: options.urls.basisTextures)
            if candidate != url && !urls.contains(candidate) { urls.append(candidate) }
        }
        return urls
    }

    private func show(_ uid: UID, _ ob: WorldObject, key: String?, lodLevel: Int) {
        var s = Shown(object: ob, modelKey: key)
        s.lodLevel = lodLevel
        nextToken += 1
        s.token = nextToken
        guard let key, !failedURLs.contains(key) else {
            shown[uid] = s
            return
        }
        stats.loading += 1
        let fallbacks = ob.type == .voxelGroup ? [] : modelFallbacks(for: ob, lodLevel: lodLevel, key: key)
        let priority = loadPriority(uid, ob)
        let token = s.token
        let modelURLs = ob.type == .voxelGroup ? [] : [key] + fallbacks
        startLoading(&s.loadingURLs, modelURLs)
        // Voxel objects have no stored lightmap coordinates; make them only when they will be used.
        let placement = ob.type != .voxelGroup || ob.lightmapURL.isEmpty || !lightmaps ? nil
            : ModelSource.Placement(position: ob.position, axis: ob.axis, angle: ob.angle, scale: ob.scale)
        let bakeSun = Self.isAnimated(ob) ? nil : options.bakedLightSun
        modelWaiters[key, default: 0] += 1
        s.task = Task { [weak self, source] in
            var result: Result<ModelSource.Model, Error>
            do {
                if ob.type == .voxelGroup {
                    let transparent = ob.materials.map { MaterialStyle($0).isTransparent }
                    result = .success(try await source.voxels(ob.compressedVoxels, lodLevel: lodLevel, transparentMaterials: transparent,
                                                              lightmapPlacement: placement))
                } else {
                    result = .success(try await Self.retryingWithdrawn {
                        try await source.mesh(url: key, fallbacks: fallbacks, priority: priority)
                    })
                }
            } catch {
                result = .failure(error)
            }
            // Baked light: each part's shade, by how it faces the sun as this object is turned.
            var baked: BakedLight.Layout?
            if let bakeSun, case .success(.mesh(let data)) = result, data.triangleCount > 0, !Task.isCancelled {
                let placement = SceneSpace.placement(of: ob, origin: .zero)
                let sun = placement.rotation.inverse.act(bakeSun), scale = placement.scale
                baked = await Task.detached(priority: .utility) {
                    BakedLight.shade(data, towardsSun: sun, scale: scale)
                }.value
            }
            // How snow lies on each part, as this object is turned. Worked out with snow off
            // too, since the world can switch it on at any time.
            var snow: [SnowCover.Lie] = []
            if SnowCover.lies(on: ob), case .success(.mesh(let data)) = result, data.triangleCount > 0, !Task.isCancelled {
                let placement = SceneSpace.placement(of: ob, origin: .zero)
                let up = placement.rotation.inverse.act(SIMD3<Float>(0, 1, 0)), scale = placement.scale
                snow = await Task.detached(priority: .utility) { SnowCover.lie(on: data, up: up, scale: scale) }.value
            }
            // Interleave the vertices here, off the main actor, so attaching only copies them.
            var packed: [Float]?
            if case .success(.mesh(let data)) = result, data.triangleCount > 0, !Task.isCancelled {
                packed = await Task.detached(priority: .utility) { RealityMesh.packVertices(data) }.value
            }
            // A removed object already took itself off the loading count.
            guard let self else { return }
            self.modelWaiters[key, default: 1] -= 1
            if self.modelWaiters[key] == 0 { self.modelWaiters[key] = nil }
            guard !Task.isCancelled else {
                // Nobody shows this model and nobody else is waiting for it: let the decoded
                // copy go. Flying past a built-up area starts hundreds of loads and abandons
                // most of them, and each one's decoded mesh used to be kept for good.
                if self.modelWaiters[key] == nil, self.meshUsers[key] == nil {
                    self.stats.loadsAbandoned += 1
                    await source.forget(url: key)
                }
                return
            }
            self.stats.loading -= 1
            self.shown[uid]?.task = nil
            self.doneLoading(uid, token: token, modelURLs)
            switch result {
            case .success(let model):
                self.enqueueAttach(uid, model: model, key: key, packed: packed, baked: baked, snow: snow)
            case .failure(let error):
                self.stats.failed += 1
                self.stats.noteFailure(key, error)
                // The server may finish making it; try again when the object is next shown. A
                // download taken back (`retryingWithdrawn` gave up) is not the model's fault.
                if case ResourceLoader.LoadError.beingProcessed = error {} else if error is CancellationError {} else {
                    self.failedURLs.insert(key)
                }
            }
        }
        shown[uid] = s
    }

    // MARK: - Download order

    /// How soon `ob`'s downloads should go, lower first: its distance from the focus or from
    /// where the focus is heading, whichever is nearer, so what lies ahead of travel loads
    /// before what is being left behind. A new level of detail for an object already drawn
    /// waits a little behind objects that have nothing on screen yet.
    private func loadPriority(_ uid: UID, _ ob: WorldObject) -> Double {
        let d = min(Self.distance(ob, lastFocus), Self.distance(ob, lastAhead))
        return retiring[uid] != nil ? d + Self.levelChangePenalty : d
    }

    private func startLoading(_ list: inout [String], _ urls: [String]) {
        list += urls
        for url in urls { urlWaiters[url, default: 0] += 1 }
    }

    /// For a load that finished: the record it was for (by `token`) stops counting its URLs.
    private func doneLoading(_ uid: UID, token: Int, _ urls: [String]) {
        guard !urls.isEmpty, var s = shown[uid], s.token == token else { return }
        for url in urls {
            guard let i = s.loadingURLs.firstIndex(of: url) else { continue }
            s.loadingURLs.remove(at: i)
            unwait(url)
        }
        shown[uid] = s
    }

    /// One fewer record downloading `url`; true when that was the last.
    @discardableResult
    private func unwait(_ url: String) -> Bool {
        let left = (urlWaiters[url] ?? 1) - 1
        urlWaiters[url] = left > 0 ? left : nil
        return left <= 0
    }

    /// Takes back the downloads of `urls` that nobody is waiting for by the time this runs, so
    /// they don't hold up the ones still wanted.
    private func withdraw(_ urls: [String]) {
        guard !urls.isEmpty else { return }
        let loader = self.loader
        Task { [weak self] in
            guard let self else { return }
            let unwanted = urls.filter { self.urlWaiters[$0] == nil }
            guard !unwanted.isEmpty else { return }
            self.stats.downloadsWithdrawn += await loader.withdraw(unwanted)
        }
    }

    /// Runs `load` again when it ended only because its download was taken back while
    /// another object still wanted it (the two shared one request).
    nonisolated static func retryingWithdrawn<T: Sendable>(_ load: @Sendable () async throws -> T) async throws -> T {
        var attempts = 0
        while true {
            do {
                return try await load()
            } catch is CancellationError where !Task.isCancelled && attempts < 3 {
                attempts += 1
            }
        }
    }

    /// Brings the priorities of downloads still waiting in line with where the focus is now
    /// and where it is heading. At most four times a second.
    private func prioritizeDownloads() {
        let now = ContinuousClock().now
        if let lastPrioritized, now - lastPrioritized < .milliseconds(250) { return }
        lastPrioritized = now
        var priorities: [String: Double] = [:]
        for (uid, s) in shown where !s.loadingURLs.isEmpty {
            let p = loadPriority(uid, s.object)
            for url in s.loadingURLs { priorities[url] = min(priorities[url] ?? .infinity, p) }
        }
        guard !priorities.isEmpty else { return }
        let loader = self.loader
        Task { await loader.prioritize(priorities) }
    }

    // MARK: - Holding back until ready

    private func square(of ob: WorldObject) -> SIMD3<Int32> {
        LODChunk.coords(of: ChunkLayer.centre(of: ob))
    }

    /// Whether a held-back object has its pictures, or has waited long enough for them.
    private func picturesIn(_ s: Shown, since: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        s.picturesPending <= 0 || since.map { now - $0 >= Self.pictureWait } ?? true
    }

    /// Hides a just-attached entity until it is ready to show (`heldBack`).
    private func holdBack(_ uid: UID, _ entity: Entity, _ s: inout Shown) {
        entity.isEnabled = false
        s.heldBack = true
        heldBack[uid] = ContinuousClock().now
        stats.objectsHeldBack = heldBack.count
        stats.objectsHeldBackMost = max(stats.objectsHeldBackMost, heldBack.count)
        guard revealTask == nil else { return }
        // Pictures arrive one by one and the chunks are settled from here, so check on a
        // timer rather than after every arrival.
        revealTask = Task { [weak self] in
            while let self, !self.heldBack.isEmpty {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { break }
                self.settleChunks()
                self.revealReady()
            }
            self?.revealTask = nil
        }
    }

    /// Shows the held-back objects that are ready, `revealsPerPass` at most: their pictures
    /// are in, and if a chunk still stands in for their square, every object of the square
    /// is ready (`squaresReady`; the chunk goes once they are all shown). A new level of
    /// detail takes the old one's place here.
    private func revealReady() {
        guard !heldBack.isEmpty else { return }
        let lingering: Set<SIMD3<Int32>> = options.chunks ? chunkLayer.lingeringSquares : []
        let now = ContinuousClock().now
        var revealed = false
        var count = 0
        for (uid, since) in heldBack {
            guard count < Self.revealsPerPass else { break }
            guard var s = shown[uid], s.heldBack, let entity = s.entity else {
                heldBack[uid] = nil
                continue
            }
            guard picturesIn(s, since: since, now: now) else { continue }
            if !lingering.isEmpty {
                let sq = square(of: s.object)
                guard !lingering.contains(sq) || squaresReady.contains(sq) else { continue }
            }
            count += 1
            entity.isEnabled = true
            s.heldBack = false
            shown[uid] = s
            heldBack[uid] = nil
            retire(uid)
            note("reveal \(uid)")
            revealed = true
        }
        stats.objectsHeldBack = heldBack.count
        if revealed { scheduleRebatch() }
    }

    private struct PendingAttach {
        var uid: UID
        var model: ModelSource.Model
        var key: String
        var packed: [Float]?
        var baked: BakedLight.Layout?
        var snow: [SnowCover.Lie]
    }

    /// Loaded models waiting to become entities. Attaching thousands at once blocks the main
    /// thread for seconds, so they are attached a few milliseconds' worth at a time.
    private var pendingAttaches: [PendingAttach] = []
    private var attachTask: Task<Void, Never>?
    /// Main-thread time spent attaching before letting a frame through.
    static let attachBudget: Duration = .milliseconds(4)
    /// Attaching, materials and pictures share one allowance of main-thread time: at most
    /// `workPerWindow` in each `workWindow`. Each pausing on its own wasn't enough: with all
    /// three busy their slices ran back to back, and flying fast round the city the main
    /// thread was busy for 2.2 s without a break.
    static let workWindow: Duration = .milliseconds(16)
    static let workPerWindow: Duration = .milliseconds(5)
    /// How long a loop waits when the allowance is spent, or between its slices.
    static let workPause: Duration = .milliseconds(4)
    private var workWindowStart: ContinuousClock.Instant?
    private var workUsed: Duration = .zero

    /// `items` with those of the objects nearest the focus (or where it is heading) first, so
    /// with the main thread's allowance shared out, the road under the camera gets its model
    /// and pictures before a park a kilometre off.
    private func nearestFirst<T>(_ items: [T], uid: (T) -> UID) -> [T] {
        guard items.count > 1 else { return items }
        let keyed = items.map { item -> (Double, T) in
            let id = uid(item)
            return (shown[id].map { loadPriority(id, $0.object) } ?? .infinity, item)
        }
        return keyed.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// The main-thread time that may be spent on loading work now; zero means wait.
    private func workAllowance() -> Duration {
        let now = ContinuousClock().now
        if let start = workWindowStart, now - start < Self.workWindow {
            return max(.zero, Self.workPerWindow - workUsed)
        }
        workWindowStart = now
        workUsed = .zero
        return Self.workPerWindow
    }

    private func enqueueAttach(_ uid: UID, model: ModelSource.Model, key: String, packed: [Float]?, baked: BakedLight.Layout? = nil,
                               snow: [SnowCover.Lie] = []) {
        pendingAttaches.append(PendingAttach(uid: uid, model: model, key: key, packed: packed, baked: baked, snow: snow))
        guard attachTask == nil else { return }
        attachTask = Task { [weak self] in
            let clock = ContinuousClock()
            while let self, !self.pendingAttaches.isEmpty {
                let allowance = self.workAllowance()
                guard allowance > .zero else {
                    try? await Task.sleep(for: Self.workPause)
                    continue
                }
                let start = clock.now
                self.pendingAttaches = self.nearestFirst(self.pendingAttaches, uid: \.uid)
                var next = 0
                while next < self.pendingAttaches.count, clock.now - start < allowance {
                    let p = self.pendingAttaches[next]
                    next += 1
                    self.attach(p.uid, model: p.model, key: p.key, packed: p.packed, baked: p.baked, snow: p.snow)
                }
                self.workUsed += clock.now - start
                self.pendingAttaches.removeFirst(next)
                if self.pendingAttaches.isEmpty { break }
                try? await Task.sleep(for: Self.workPause)
            }
            self?.attachTask = nil
            self?.settleChunks()
            self?.scheduleRebatch()
        }
    }

    private func attach(_ uid: UID, model: ModelSource.Model, key: String, packed: [Float]? = nil, baked: BakedLight.Layout? = nil,
                        snow: [SnowCover.Lie] = []) {
        guard var s = shown[uid], s.modelKey == key, s.entity == nil else { return }
        guard case .mesh(let data) = model, data.triangleCount > 0 else { return }
        let resource: MeshResource
        if let cached = meshes[key] {
            resource = cached
        } else {
            do {
                resource = try packed.map { try RealityMesh.resource(for: data, packedVertices: $0) }
                    ?? RealityMesh.resource(for: data)
            } catch {
                stats.failed += 1
                stats.noteFailure(key, error)
                failedURLs.insert(key)
                return
            }
            meshes[key] = resource
            meshTriangles[key] = data.triangleCount
            stats.meshes = meshes.count
            stats.triangles += data.triangleCount
        }
        meshUsers[key, default: 0] += 1
        if let baked {
            s.baked = baked
            stats.bakedLightObjects += 1
            stats.bakedLightPartsBefore += baked.partsBefore
            stats.bakedLightParts += baked.partsBefore
        }
        s.snow = snow
        s.hasVertexColours = data.colours != nil
        let styles = s.object.materials.map(MaterialStyle.init)
        // A model of hundreds of parts can need hundreds of new materials, at about a
        // millisecond each on a phone: one such model arriving froze flying for half a second.
        // Past a few milliseconds the remaining parts start in one plain material, and get
        // their own over the next frames (`fillMaterials`).
        let partCount = max(data.materialCount, 1)
        let materialClock = ContinuousClock(), materialsBegan = materialClock.now
        var materials: [any RealityKit.Material] = []
        materials.reserveCapacity(partCount)
        var deferredFrom: Int?
        for part in 0..<partCount {
            if deferredFrom == nil, part > 0, RealityMesh.RenderDebug.materialSpread,
               materialClock.now - materialsBegan > Self.attachBudget { deferredFrom = part }
            materials.append(deferredFrom == nil ? makeMaterial(s, part: part) : plainMaterial(for: .missing, colourTexture: nil))
        }
        let entity = ModelEntity(mesh: resource, materials: materials)
        if let imageBasedLight { entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: imageBasedLight)) }
        entity.name = "\(uid)"
        place(entity, s.object)
        // Kept hidden until ready when it replaces another level of detail (which stays on
        // screen meanwhile), or its square's chunk is still on screen in its place.
        let replacesLevel = retiring[uid] != nil && RealityMesh.RenderDebug.keepPictures
        if replacesLevel || (options.chunks && chunkLayer.isLingering(square(of: s.object))) {
            holdBack(uid, entity, &s)
        }
        root.addChild(entity)
        s.entity = entity
        s.task = nil
        s.hasLightmapUVs = data.lightmapUVs != nil
        // Every object can be tapped; collidable ones are walked into too.
        collision.set(uid, positions: data.positions, indices: data.indices, placement: CollisionWorld.Placement(s.object),
                      solid: Self.isCollidable(s.object))
        s.size = (resource.bounds.extents * abs(entity.scale)).max()
        s.castsShadow = wantsShadow(s.object, size: s.size)
        setCastsShadow(entity, s.castsShadow)
        shown[uid] = s
        stats.attached += 1
        note("attach \(uid) level \(s.lodLevel)\(s.castsShadow ? " casts" : "")")
        stats.entities += 1
        // Pictures before the old level of detail goes: the two levels mostly use the same
        // ones, and taking the old entity away first let go of any that only this object
        // used, so they were loaded and decoded again and the object drew plain meanwhile.
        if !RealityMesh.RenderDebug.keepPictures { retire(uid) }
        loadTextures(uid, styles: styles, partCount: materials.count)
        if shown[uid]?.heldBack == true {
            // Pictures already loaded were put on just now: it may be ready at once.
            revealReady()
        } else {
            retire(uid)
        }
        loadLightmap(uid)
        if let deferredFrom {
            stats.materialsDeferred += partCount - deferredFrom
            materialBacklog.append((uid, deferredFrom))
            fillMaterials()
        }
    }

    /// Objects whose parts from `next` on still wear the plain material they arrived in.
    private var materialBacklog: [(uid: UID, next: Int)] = []
    private var materialBacklogTask: Task<Void, Never>?

    /// Gives the parts in `materialBacklog` their materials, a few milliseconds' worth a frame.
    private func fillMaterials() {
        guard materialBacklogTask == nil else { return }
        materialBacklogTask = Task { [weak self] in
            let clock = ContinuousClock()
            while let self, !self.materialBacklog.isEmpty {
                let allowance = self.workAllowance()
                guard allowance > .zero else {
                    try? await Task.sleep(for: Self.workPause)
                    continue
                }
                let began = clock.now
                repeat {
                    let (uid, from) = self.materialBacklog[0]
                    guard let s = self.shown[uid], let entity = s.entity as? ModelEntity, var model = entity.model,
                          from < model.materials.count else {
                        self.materialBacklog.removeFirst()
                        continue
                    }
                    var part = from
                    repeat {
                        model.materials[part] = self.makeMaterial(s, part: part)
                        part += 1
                    } while part < model.materials.count && clock.now - began < allowance
                    entity.model = model
                    if part < model.materials.count {
                        self.materialBacklog[0].next = part
                    } else {
                        self.materialBacklog.removeFirst()
                        // A batch it joined meanwhile was built from the plain materials.
                        if let key = self.batchOf[uid] {
                            self.batches[key]?.dirty = true
                            self.scheduleRebatch()
                        }
                    }
                } while !self.materialBacklog.isEmpty && clock.now - began < allowance
                self.workUsed += clock.now - began
                try? await Task.sleep(for: Self.workPause)
            }
            self?.materialBacklogTask = nil
        }
    }

    /// Starts loading each material's colour texture, and swaps in a textured material as each
    /// arrives.
    private func loadTextures(_ uid: UID, styles: [MaterialStyle], partCount: Int) {
        guard let s = shown[uid] else { return }
        let ob = s.object
        let token = s.token
        let priority = loadPriority(uid, ob)
        // The URLs this pass downloads, added to the record at the end.
        var loadingURLs: [String] = []
        var tasks: [Task<Void, Never>] = []
        for (i, style) in styles.enumerated() where i < partCount && !style.colourTextureURL.isEmpty && !style.hologram {
            let material = ob.materials[i]
            let url = AssetURLs.textureURL(base: style.colourTextureURL, minLODLevel: ObjectDependencies.minLODLevel(of: material),
                                           lodLevel: s.lodLevel, hasAlpha: style.colourTextureHasAlpha,
                                           basis: options.urls.basisTextures)
            guard !failedTextures.contains(url) else {
                stats.texturesSkippedAsFailed += 1
                continue
            }
            let fallbacks = textureFallbacks(base: style.colourTextureURL, minLODLevel: ObjectDependencies.minLODLevel(of: material),
                                             lodLevel: s.lodLevel, hasAlpha: style.colourTextureHasAlpha, url: url)
            if let cached = textures[url] {
                useTexture(cached, url: url, on: uid, part: i, style: style)
                continue
            }
            stats.texturesLoading += 1
            let urls = [url] + fallbacks
            startLoading(&loadingURLs, urls)
            let task = Task { [weak self, source] in
                let result: Result<GPUTexture?, Error>
                do {
                    result = .success(try await Self.retryingWithdrawn {
                        try await source.texture(url: url, fallbacks: fallbacks, priority: priority)
                    })
                } catch {
                    result = .failure(error)
                }
                guard let self else { return }
                self.stats.texturesLoading -= 1
                guard !Task.isCancelled else {
                    self.stats.texturesCancelled += 1
                    // Not on the GPU and no longer wanted here: let the decoded copy go, as for
                    // abandoned models. Another object still waiting for it keeps its own hold.
                    if self.textures[url] == nil {
                        self.stats.loadsAbandoned += 1
                        await source.forgetTexture(url: url)
                    }
                    self.pictureDone(uid, token: token, urls)
                    return
                }
                // Put on in turn, a few milliseconds' worth at a time (`drainArrivals`).
                self.arrivals.append(Arrival(uid: uid, token: token, url: url, urls: urls, part: i, style: style, result: result))
                self.drainArrivals()
            }
            tasks.append(task)
        }
        // Onto the object as it is now, not as it was above: `useTexture` has since recorded
        // the pictures that were already loaded. Writing the earlier copy back lost those, so
        // any later remake of the object's materials (baked light, a second picture arriving
        // on an object with baked light, a big model's parts filling in) drew those parts
        // without their pictures, and the pictures were never counted as let go.
        shown[uid]?.textureTasks.append(contentsOf: tasks)
        shown[uid]?.picturesPending += tasks.count
        shown[uid]?.loadingURLs += loadingURLs
    }

    private struct Arrival {
        var uid: UID
        var token: Int
        var url: String
        var urls: [String]
        var part: Int
        var style: MaterialStyle
        var result: Result<GPUTexture?, Error>
    }

    /// Pictures downloaded and decoded, waiting to be sent to the GPU and put on their
    /// objects. Each one makes a material (a millisecond or more on a phone), and finished
    /// downloads used to run back to back on the main thread: flying fast round the city
    /// a burst of them held it for half a second and more at a time.
    private var arrivals: [Arrival] = []
    private var arrivalsTask: Task<Void, Never>?

    private func drainArrivals() {
        guard arrivalsTask == nil else { return }
        arrivalsTask = Task { [weak self] in
            let clock = ContinuousClock()
            while let self, !self.arrivals.isEmpty {
                let allowance = self.workAllowance()
                guard allowance > .zero else {
                    try? await Task.sleep(for: Self.workPause)
                    continue
                }
                let start = clock.now
                self.arrivals = self.nearestFirst(self.arrivals, uid: \.uid)
                var next = 0
                while next < self.arrivals.count, clock.now - start < allowance {
                    let a = self.arrivals[next]
                    next += 1
                    self.applyArrival(a)
                }
                self.workUsed += clock.now - start
                self.arrivals.removeFirst(next)
                if self.arrivals.isEmpty { break }
                try? await Task.sleep(for: Self.workPause)
            }
            self?.arrivalsTask = nil
        }
    }

    /// Sends an arrived picture to the GPU and puts it on its object, if the object still
    /// wants it.
    private func applyArrival(_ a: Arrival) {
        defer { pictureDone(a.uid, token: a.token, a.urls) }
        let url = a.url
        guard shown[a.uid]?.token == a.token else {
            // Its object went while it waited: don't upload it for nobody.
            stats.texturesNotTaken += 1
            if textures[url] == nil {
                let source = self.source
                Task { await source.forgetTexture(url: url) }
            }
            return
        }
        switch a.result {
        case .success(let texture?):
            let resource: TextureResource
            if let cached = textures[url] {
                resource = cached
            } else {
                do {
                    resource = try RealityTexture.resource(for: texture, srgb: true)
                } catch {
                    stats.textureFailures += 1
                    stats.noteFailure(url, error)
                    failedTextures.insert(url)
                    return
                }
                textures[url] = resource
                let bytes = texture.data.count + RealityTexture.opacityBytes(of: texture, srgb: true)
                textureBytes[url] = bytes
                textureBytesHeld += bytes
                stats.textureMB = Double(textureBytesHeld) / 1_048_576
                stats.textureMBPeak = max(stats.textureMBPeak, stats.textureMB)
                stats.textures = textures.count
                let source = self.source
                Task { await source.forgetTexture(url: url) }
            }
            useTexture(resource, url: url, on: a.uid, part: a.part, style: a.style)
        case .success(nil):
            stats.texturesNotDrawable += 1
            failedTextures.insert(url)
        case .failure(let error) where error is CancellationError:
            break
        case .failure(let error):
            stats.textureFailures += 1
            stats.noteFailure(url, error)
            failedTextures.insert(url)
        }
    }

    /// A picture load of the record `token` ended, however it ended.
    private func pictureDone(_ uid: UID, token: Int, _ urls: [String]) {
        guard shown[uid]?.token == token else { return }
        shown[uid]?.picturesPending -= 1
        doneLoading(uid, token: token, urls)
        // A new level of detail waiting only for its pictures can replace the old one now;
        // one waiting for its square's chunk goes on the timer with the rest of the square.
        if shown[uid]?.heldBack == true, shown[uid]?.picturesPending == 0 { revealReady() }
    }

    private func useTexture(_ texture: TextureResource, url: String, on uid: UID, part: Int, style: MaterialStyle) {
        guard var s = shown[uid], let entity = s.entity as? ModelEntity, var model = entity.model,
              s.baked != nil || part < model.materials.count else {
            stats.texturesNotTaken += 1
            return
        }
        s.colourTextures[part] = texture
        s.textureKeys.append(url)
        shown[uid] = s
        if s.baked != nil {
            // `part` is the object's material; any of the cut mesh's parts may draw it.
            model.materials = (0..<model.materials.count).map { makeMaterial(s, part: $0) }
        } else {
            model.materials[part] = makeMaterial(s, part: part)
        }
        entity.model = model
        textureUsers[url, default: 0] += 1
        scheduleRebatch()
    }

    /// Starts loading the object's lightmap, if it has one and its mesh has lightmap
    /// coordinates, and redraws the object with it when it arrives.
    private func loadLightmap(_ uid: UID) {
        guard var s = shown[uid], s.hasLightmapUVs, lightmaps, !lightmapMaterialFailed, !s.object.lightmapURL.isEmpty else { return }
        let url = AssetURLs.lightmapURL(base: s.object.lightmapURL, lodLevel: s.lodLevel)
        guard !failedTextures.contains(url) else { return }
        stats.texturesLoading += 1
        let bc = RealityTexture.supportsBC
        s.lightmapTask = Task { [weak self, source] in
            let result: Result<GPUTexture?, Error>
            do { result = .success(try await source.lightmap(url: url, bc: bc)) } catch { result = .failure(error) }
            guard let self else { return }
            self.stats.texturesLoading -= 1
            guard !Task.isCancelled else { return }
            self.shown[uid]?.lightmapTask = nil
            switch result {
            case .success(let texture?):
                do {
                    let resource = try RealityTexture.resource(for: texture, srgb: false)
                    self.useLightmap(resource, on: uid)
                } catch {
                    self.stats.textureFailures += 1
                    self.stats.noteFailure(url, error)
                    self.failedTextures.insert(url)
                }
            case .success(nil):
                self.failedTextures.insert(url)
            case .failure(let error):
                self.stats.textureFailures += 1
                self.stats.noteFailure(url, error)
                self.failedTextures.insert(url)
            }
        }
        shown[uid] = s
    }

    private func useLightmap(_ lightmap: TextureResource, on uid: UID) {
        guard var s = shown[uid], s.lightmap == nil, let entity = s.entity as? ModelEntity, var model = entity.model else { return }
        s.lightmap = lightmap
        shown[uid] = s
        model.materials = (0..<model.materials.count).map { makeMaterial(s, part: $0) }
        entity.model = model
        stats.lightmaps += 1
    }

    /// Once the vertex colour material has loaded: gives it to the models that were shown first.
    /// The chunks the server has sent (`WorldState.lodChunks`). New and rebuilt ones load in
    /// the background; `onChunksLoaded` says when one is ready.
    public func setChunks(_ chunks: [SIMD3<Int32>: LODChunk]) {
        guard options.chunks else { return }
        chunkLayer.set(chunks)
        noteChunkStats()
    }

    private func noteChunkStats() {
        guard options.chunks else { return }
        stats.chunksLoaded = chunkLayer.loadedCount
        stats.chunksDrawn = chunkLayer.drawn.count
        stats.chunksLoading = chunkLayer.loadingCount
        stats.chunksFailed = chunkLayer.failedCount
        stats.chunkTriangles = chunkLayer.triangles
        stats.chunkTrianglesDrawn = chunkLayer.drawnTriangles
        stats.chunksCoarse = chunkLayer.coarseCount
        stats.chunksLingering = chunkLayer.lingeringSquares.count
        stats.chunksLingeringMost = max(stats.chunksLingeringMost, stats.chunksLingering)
        stats.chunksLingerExpired = chunkLayer.lingerExpired
    }

    /// A chunk's material: its colours are in the vertices. Part 1 holds the transparent
    /// triangles (upstream's second chunk batch).
    private func chunkMaterial(part: Int) -> any RealityKit.Material {
        if options.chunkBakedSun != nil, let chunkUnlitMaterial { return chunkUnlitMaterial }
        var m = WorldMaterial()
        m.colour = SIMD3(repeating: 1)
        m.roughness = ScalarValue(0.7)
        if part == 1 { m.opacity = ScalarValue(0.5) }
        let style = MaterialStyle(m)
        if let template = vertexColourTemplate, let material = try? VertexColourMaterial.make(template: template, style: style, colourTexture: nil) {
            return material
        }
        return plainMaterial(for: style, colourTexture: nil)
    }

    private func recolourVertexColoured() {
        for (_, s) in shown where s.hasVertexColours {
            guard let entity = s.entity as? ModelEntity, var model = entity.model else { continue }
            model.materials = (0..<model.materials.count).map { makeMaterial(s, part: $0) }
            entity.model = model
        }
        scheduleRebatch()
    }

    /// Gives every shown object fresh materials, for when a material template arrives late.
    private func rematerialAll() {
        for (_, s) in shown {
            guard let entity = s.entity as? ModelEntity, var model = entity.model else { continue }
            model.materials = (0..<model.materials.count).map { makeMaterial(s, part: $0) }
            entity.model = model
        }
        scheduleRebatch()
    }

    /// The same, a few milliseconds' worth each frame: on a phone, giving some 1,400 objects
    /// new materials in one go took 100 to 110 ms, a frame of about 140 ms when baked light
    /// came on. Objects change over about half a second instead, in no particular order; ones
    /// that arrive meanwhile get the new look at once.
    private func rematerialGradually() {
        rematerialTask?.cancel()
        let uids = Array(shown.keys)
        rematerialTask = Task { [weak self] in
            let clock = ContinuousClock()
            var next = 0
            while next < uids.count {
                guard let self, !Task.isCancelled else { return }
                let began = clock.now
                while next < uids.count, clock.now - began < .milliseconds(4) {
                    defer { next += 1 }
                    guard let s = self.shown[uids[next]], let entity = s.entity as? ModelEntity, var model = entity.model else { continue }
                    model.materials = (0..<model.materials.count).map { self.makeMaterial(s, part: $0) }
                    entity.model = model
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard let self, !Task.isCancelled else { return }
            self.rematerialTask = nil
            // One grouped while this ran may have been built from materials not yet changed.
            for batch in self.batches.values { batch.dirty = true }
            self.scheduleRebatch()
        }
    }

    private func relightLightmapped() {
        for (_, s) in shown where s.lightmap != nil {
            guard let entity = s.entity as? ModelEntity, var model = entity.model else { continue }
            model.materials = (0..<model.materials.count).map { makeMaterial(s, part: $0) }
            entity.model = model
        }
    }

    /// The material for one part of a shown object, with whichever of its colour texture and
    /// lightmap have arrived.
    private func makeMaterial(_ s: Shown, part meshPart: Int) -> any RealityKit.Material {
        let materials = s.object.materials
        // Shades are used only while baked light is on.
        let bakedPart = s.baked.flatMap { bakedLightActive && meshPart < $0.parts.count ? $0.parts[meshPart] : nil }
        let part = bakedPart?.material ?? meshPart
        let style = part < materials.count ? MaterialStyle(materials[part]) : .missing
        let colour = s.colourTextures[part]
        let lie: SnowCover.Lie = snowMaterial != nil && part < s.snow.count && SnowMaterial.supports(style) && SnowCover.lies(on: s.object)
            ? s.snow[part] : .none
        // A model coloured by its vertices has nothing else to show: the unlit material baked
        // light uses reads no vertex colours, so such models turned plain white whenever a
        // warm phone switched it on. They keep their usual material.
        let colouredByVertices = s.hasVertexColours && !style.vertexColoursAreWind
        if colouredByVertices, bakedPart != nil { stats.bakedLightVertexColouredParts += 1 }
        if let bakedPart, !colouredByVertices {
            // See-through surfaces and holograms keep their own materials.
            guard LightmapMaterial.supports(style) else {
                stats.bakedLightSeeThroughParts += 1
                return plainMaterial(for: style, colourTexture: colour)
            }
            // Under snow, a part that nearly all faces up is plain white, as bright as level
            // ground; one that partly does keeps its lit material, which can tell the snowy
            // sides from the others, so the snow stays when a phone warms up.
            if lie == .all, !style.colourTextureHasAlpha { return unlitSnow(doubleSided: style.doubleSided) }
            if lie != .none, let material = snowyMaterial(for: style, colourTexture: colour) { return material }
            let key = BakedKey(key: MaterialKey(style: style, texture: colour.map(ObjectIdentifier.init)), level: bakedPart.level)
            if let cached = bakedCache[key] { return cached }
            let light = BakedLight.light(level: bakedPart.level, levels: s.baked?.levels ?? BakedLight.shades, sky: BakedLight.sky,
                                         sun: BakedLight.sun, gain: BakedLight.gain)
            let material = RealityMesh.unlitMaterial(for: style, colourTexture: colour, textureScale: style.textureScale,
                                                     light: light, cutOuts: RealityMesh.RenderDebug.cutouts)
            bakedCache[key] = material
            stats.bakedLightMaterials += 1
            if colour != nil, style.colourTextureHasAlpha, RealityMesh.RenderDebug.cutouts { stats.bakedLightCutOutMaterials += 1 }
            return material
        }
        if RealityMesh.RenderDebug.flat { return plainMaterial(for: style, colourTexture: colour) }
        // `-SubstrataGraphs NO`: no shader graph materials, so lightmapped and vertex coloured
        // objects are drawn with RealityKit's own PBR material, to measure what the graphs cost.
        if !RealityMesh.RenderDebug.graphs { return plainMaterial(for: style, colourTexture: colour) }
        if let lightmap = s.lightmap, let template = lightmapTemplate, LightmapMaterial.supports(style) {
            do {
                return try LightmapMaterial.make(template: template, style: style, colourTexture: colour,
                                                 lightmap: lightmap, brightness: lightmapBrightness, snow: lie != .none)
            } catch {
                noteLightmapMaterialFailure(error)
            }
        }
        // A model with both keeps its lightmap; the lightmap graph doesn't read vertex colours yet.
        if s.hasVertexColours, let template = vertexColourTemplate, VertexColourMaterial.supports(style) {
            let key = MaterialKey(style: style, texture: colour.map(ObjectIdentifier.init), snow: lie != .none)
            if let cached = vertexColourCache[key] { return cached }
            do {
                let material = try VertexColourMaterial.make(template: template, style: style, colourTexture: colour, snow: lie != .none)
                vertexColourCache[key] = material
                return material
            } catch {
                noteVertexColourMaterialFailure(error)
                vertexColourTemplate = nil
            }
        }
        if lie != .none, let material = snowyMaterial(for: style, colourTexture: colour) { return material }
        return plainMaterial(for: style, colourTexture: colour)
    }

    /// `style` with snow on what faces up, or nil if it can't be drawn so.
    private func snowyMaterial(for style: MaterialStyle, colourTexture: TextureResource?) -> (any RealityKit.Material)? {
        guard let snowMaterial, SnowMaterial.replacesPlain(style) else { return nil }
        let style = colourTexture == nil ? style.withoutPictures : style
        let key = MaterialKey(style: style, texture: colourTexture.map(ObjectIdentifier.init), snow: true)
        if let cached = snowCache[key] { return cached }
        do {
            let material = try snowMaterial.make(style: style, colourTexture: colourTexture)
            snowCache[key] = material
            stats.snowMaterials += 1
            return material
        } catch {
            stats.noteFailure("snow material", error)
            self.snowMaterial = nil
            return nil
        }
    }

    /// Snow on level ground, with its light baked in, for warm phones.
    private func unlitSnow(doubleSided: Bool) -> any RealityKit.Material {
        var style = MaterialStyle.missing
        style.colour = SnowCover.colour
        style.doubleSided = doubleSided
        let key = MaterialKey(style: style, texture: nil, snow: true)
        if let cached = unlitSnowCache[key] { return cached }
        let light = (BakedLight.sky + BakedLight.sun * max(snowSun?.y ?? 1, 0)) * BakedLight.gain
        let material = RealityMesh.unlitMaterial(for: style, light: light)
        unlitSnowCache[key] = material
        return material
    }

    /// Snow materials already made, like `materialCache`, for the current `snowSun`.
    private var snowCache: [MaterialKey: any RealityKit.Material] = [:] {
        didSet { if snowCache.isEmpty { unlitSnowCache = [:] } }
    }
    private var unlitSnowCache: [MaterialKey: any RealityKit.Material] = [:]

    /// Vertex colour materials already made, like `materialCache`.
    private var vertexColourCache: [MaterialKey: any RealityKit.Material] = [:]

    private struct MaterialKey: Hashable {
        var style: MaterialStyle
        var texture: ObjectIdentifier?
        /// Drawn with snow on what faces up.
        var snow = false
    }

    private struct BakedKey: Hashable {
        var key: MaterialKey
        var level: Int
    }

    /// Baked light materials already made, like `materialCache`.
    private var bakedCache: [BakedKey: any RealityKit.Material] = [:]

    /// Materials already made, by look and colour texture. Making a material compiles or
    /// looks up its shader, which took a quarter of the main thread on device when every
    /// object made its own; the world reuses a few looks over and over.
    private var materialCache: [MaterialKey: any RealityKit.Material] = [:]
    private var materialKeysByTexture: [ObjectIdentifier: [MaterialKey]] = [:]

    private func plainMaterial(for style: MaterialStyle, colourTexture: TextureResource?) -> any RealityKit.Material {
        // Without a picture, looks that differ only in their pictures are one material.
        let style = colourTexture == nil && !RealityMesh.RenderDebug.flat ? style.withoutPictures : style
        let key = MaterialKey(style: style, texture: colourTexture.map(ObjectIdentifier.init))
        if let cached = materialCache[key] { return cached }
        stats.materialsMade += 1
        let material = colourTexture == nil
            ? RealityMesh.material(for: style)
            : RealityMesh.material(for: style, colourTexture: colourTexture, textureScale: style.textureScale)
        materialCache[key] = material
        if let id = key.texture { materialKeysByTexture[id, default: []].append(key) }
        return material
    }

    /// Forgets the materials that hold `texture`, so it can be freed.
    private func forgetMaterials(using texture: TextureResource) {
        for key in materialKeysByTexture.removeValue(forKey: ObjectIdentifier(texture)) ?? [] {
            materialCache[key] = nil
        }
        let id = ObjectIdentifier(texture)
        vertexColourCache = vertexColourCache.filter { $0.key.texture != id }
        bakedCache = bakedCache.filter { $0.key.key.texture != id }
        if !snowCache.isEmpty { snowCache = snowCache.filter { $0.key.texture != id } }
    }

    /// The parts of `s` that name a picture and are drawn without it, each with why as far as
    /// can be told now: its picture is marked unusable, is on the GPU all the same (so it
    /// was dropped or never asked for), or neither (still loading, or lost).
    private func partsWithoutPicture(_ s: Shown) -> [String] {
        guard let model = (s.entity as? ModelEntity)?.model else { return [] }
        // Only materials the mesh draws: a model can use fewer than its object lists, and
        // the rest are never asked for.
        let drawn = model.materials.count
        return s.object.materials.enumerated().compactMap { i, m in
            let style = MaterialStyle(m)
            guard i < drawn, !style.colourTextureURL.isEmpty, !style.hologram, s.colourTextures[i] == nil else { return nil }
            let url = AssetURLs.textureURL(base: style.colourTextureURL, minLODLevel: ObjectDependencies.minLODLevel(of: m),
                                           lodLevel: s.lodLevel, hasAlpha: style.colourTextureHasAlpha,
                                           basis: options.urls.basisTextures)
            let why = failedTextures.contains(url) ? "unusable" : textures[url] != nil ? "on GPU, not used" : "not on GPU"
            return "\(i) \(url) (\(why), users \(textureUsers[url] ?? 0))"
        }
    }

    /// For the statistics overlay: how many parts are drawn without the picture they name,
    /// the counts of every way that can happen without a failure being recorded, and a few
    /// of the parts. An object whose pictures are still loading counts until they arrive.
    public func pictureProblems(examples limit: Int = 4) -> [String] {
        var count = 0, objects = 0, examples: [String] = []
        for (uid, s) in shown {
            let without = partsWithoutPicture(s)
            guard !without.isEmpty else { continue }
            count += without.count
            objects += 1
            if examples.count < limit, let first = without.first {
                examples.append("\(uid.value) level \(s.lodLevel), \(s.colourTextures.count) of \(s.textureTasks.count) asked: part \(first)")
            }
        }
        return ["\(count) parts of \(objects) objects without their picture; \(failedTextures.count) unusable, "
            + "\(stats.texturesSkippedAsFailed) skipped, \(stats.texturesNotDrawable) not drawable, "
            + "\(stats.texturesCancelled) cancelled, \(stats.texturesNotTaken) not taken"] + examples
    }

    /// Every shown object as a tab-separated table, one row per object: what the server sent
    /// (position, rotation, scale, model, materials) and what is drawn for it. For comparing
    /// an object that looks wrong with the same object in the desktop client's editor.
    public func objectReport() -> String {
        func f(_ v: SIMD3<Float>) -> String { String(format: "%.4f,%.4f,%.4f", v.x, v.y, v.z) }
        var rows = ["uid\ttype\tposition\taxis\tangle\tscale\tboundsMin\tboundsMax\tmodel\tshown\tlevel\tmeshMin\tmeshMax"
            + "\tsize\tcasts\tbatched\tvertexColours\tlightmap\tscript\tflags\ttriangles\tparts\tmaterials\tpictures\twithoutPicture"]
        for (uid, s) in shown.sorted(by: { $0.key.value < $1.key.value }) {
            let ob = s.object
            let mesh = (s.entity as? ModelEntity)?.model?.mesh.bounds
            let materials = ob.materials.map { m in
                String(format: "[rgb %.3f,%.3f,%.3f flags %u opacity %.2f rough %.2f metal %.2f emission %.3f,%.3f,%.3f lum %.1f emissionTex %@ tex %@ matrix %.2f,%.2f,%.2f,%.2f]",
                       m.colour.x, m.colour.y, m.colour.z, m.flags, m.opacity.value, m.roughness.value, m.metallicFraction.value,
                       m.emission.x, m.emission.y, m.emission.z, m.emissionLuminousFluxOrLuminance, m.emissionTextureURL, m.colourTextureURL,
                       m.textureMatrix.x, m.textureMatrix.y, m.textureMatrix.z, m.textureMatrix.w)
            }.joined(separator: " ")
            let position = String(format: "%.4f,%.4f,%.4f", ob.position.x, ob.position.y, ob.position.z)
            let loading = s.textureTasks.count
            let without = partsWithoutPicture(s)
            let fields: [String] = [
                "\(uid.value)", "\(ob.type)", position, f(ob.axis), String(format: "%.5f", ob.angle), f(ob.scale),
                f(ob.boundsMin), f(ob.boundsMax), ob.modelURL.isEmpty ? "(voxels \(ob.compressedVoxels.count) B)" : ob.modelURL,
                s.modelKey ?? "", "\(s.lodLevel)", mesh.map { f($0.min) } ?? "", mesh.map { f($0.max) } ?? "",
                String(format: "%.2f", s.size), s.castsShadow ? "1" : "0", batchOf[uid] != nil ? "1" : "0",
                s.hasVertexColours ? "1" : "0", s.lightmap != nil ? "1" : "0",
                Self.scriptReport(ob.script), "\(ob.flags)", "\(s.modelKey.flatMap { meshTriangles[$0] } ?? 0)",
                "\((s.entity as? ModelEntity)?.model?.mesh.contents.models.reduce(0) { $0 + $1.parts.count } ?? 0)", materials,
                "\(s.colourTextures.keys.sorted().map(String.init).joined(separator: ",")) of \(loading) asked for",
                without.joined(separator: "; "),
            ]
            rows.append(fields.map { $0.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t"))
        }
        rows.append("# pictures: \(textures.count) on GPU, \(stats.texturesLoading) loading, \(stats.textureFailures) failed, "
            + "\(failedTextures.count) marked unusable, \(stats.texturesSkippedAsFailed) skipped as unusable, "
            + "\(stats.texturesNotDrawable) not drawable, \(stats.texturesCancelled) cancelled, \(stats.texturesNotTaken) not taken")
        return rows.joined(separator: "\n") + "\n"
    }

    /// Every object the server sent whose position or box comes within `radius` of `focus`,
    /// shown or not, with why it is or isn't drawn: for finding objects that should be on
    /// screen and aren't (`-SubstrataBench` writes it as nearby.tsv).
    public func nearbyReport(objects: [UID: WorldObject], focus: SIMD3<Double>, radius: Double = 400) -> String {
        func f(_ v: SIMD3<Double>) -> String { String(format: "%.1f,%.1f,%.1f", v.x, v.y, v.z) }
        let covered: Set<SIMD3<Int32>> = options.chunks ? chunkLayer.drawn : []
        var rows = ["uid\ttype\tmodel\tposition\tscale\tboxCentre\tboxSize\tbyPosition\tbyBox\tinRange\tcoveredByChunk"
            + "\tshown\tentity\tloading\tlevel\tmodelKey\tfailedModel\tflags\tmaxLOD\tmaterials"]
        var lines: [(Double, String)] = []
        for (uid, ob) in objects {
            let byPosition = Self.distance(ob, focus)
            let centre = ChunkLayer.centre(of: ob)
            let size = SIMD3<Double>((ob.boundsMax - ob.boundsMin) * abs(SceneSpace.useScale(ob.scale)))
            let halfDiagonal = (size * size).sum().squareRoot() / 2
            let c = centre - focus
            let byBox = max((c * c).sum().squareRoot() - halfDiagonal, 0)
            guard byPosition <= radius || byBox <= radius else { continue }
            let s = shown[uid]
            let key = s?.modelKey
            let fields: [String] = [
                "\(uid.value)", "\(ob.type)", ob.modelURL.isEmpty ? "(voxels \(ob.compressedVoxels.count) B)" : ob.modelURL,
                f(ob.position), String(format: "%.3f,%.3f,%.3f", ob.scale.x, ob.scale.y, ob.scale.z), f(centre), f(size),
                String(format: "%.1f", byPosition), String(format: "%.1f", byBox),
                byPosition <= options.drawDistance ? "1" : "0",
                !covered.isEmpty && ChunkLayer.covers(ob, drawn: covered) ? "1" : "0",
                s != nil ? "1" : "0", s?.entity != nil ? "1" : "0", s?.task != nil ? "1" : "0",
                s.map { "\($0.lodLevel)" } ?? "", key ?? "", key.map { failedURLs.contains($0) ? "1" : "0" } ?? "",
                "\(ob.flags)", "\(ob.maxModelLODLevel)", "\(ob.materials.count)",
            ]
            lines.append((byPosition, fields.map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t")))
        }
        rows += lines.sorted { $0.0 < $1.0 }.map { $0.1 }
        rows.append("# focus \(f(focus)), draw distance \(options.drawDistance), max objects \(options.maxObjects), "
            + "shown \(shown.count), chunks drawn \(covered.count); recent failures: \(stats.failureReasons.joined(separator: " | "))")
        return rows.joined(separator: "\n") + "\n"
    }

    /// The script itself when it is short, with what placement made of it.
    private static func scriptReport(_ source: String) -> String {
        if source.isEmpty { return "" }
        let script = WinterScript.cached(source)
        var applied = "ignored"
        if let script {
            var parts: [String] = []
            if let t = script.fixedTranslation { parts.append(String(format: "moved %.3f,%.3f,%.3f", t.x, t.y, t.z)) }
            else if script.translation != nil { parts.append("moves with time") }
            if script.fixedRotation != nil { parts.append("turned") }
            else if script.rotation != nil { parts.append("turns with time") }
            applied = parts.joined(separator: "; ")
        }
        let text = source.count <= 300 ? source : String(source.prefix(300)) + "…"
        return "\(source.count) chars (\(applied)): \(text)"
    }

    /// Objects whose scripts move or turn them as time passes. They are placed again every
    /// frame, and stay out of instanced batches. Each with its parsed script, so a frame doesn't
    /// look every script up again by its whole text (`WinterScript.cached`).
    private var animated: [UID: WinterScript] = [:]
    private var scriptTime: Float?

    /// Moves scripted objects to where they are at `globalTime`, the server's clock. Call
    /// once a frame.
    public func animate(globalTime: Double) {
        scriptTime = WinterScript.scriptTime(globalTime: globalTime)
        for (uid, script) in animated {
            if let s = shown[uid], let e = s.entity { place(e, s.object, script: script) }
        }
        movePaths(globalTime: globalTime)
    }

    // MARK: - Paths

    /// Objects with `<follow_path>` scripts (the monorail's carriages), placed each frame by
    /// `animate` from the server's clock, as upstream's `ObjectPathController`.
    private var paths: [UID: FollowPath] = [:]

    /// How a path object moved in the last `animate`, so whoever stands on it moves with it.
    public struct PathMove: Sendable {
        public var from: (position: SIMD3<Double>, rotation: simd_quatd)
        public var to: (position: SIMD3<Double>, rotation: simd_quatd)

        /// Where a point carried on the object goes.
        public func carry(_ p: SIMD3<Double>) -> SIMD3<Double> {
            to.position + (to.rotation * from.rotation.inverse).act(p - from.position)
        }

        /// How far the object turned about z, in radians.
        public var yaw: Double {
            let x = (to.rotation * from.rotation.inverse).act(SIMD3<Double>(1, 0, 0))
            return atan2(x.y, x.x)
        }
    }

    /// The path objects that moved in the last `animate`.
    public private(set) var pathMoves: [UID: PathMove] = [:]

    /// For a frame with no `animate` (scripted objects held still): nothing moved.
    public func forgetPathMoves() { pathMoves = [:] }

    private func movePaths(globalTime: Double) {
        pathMoves = [:]
        guard !paths.isEmpty else { return }
        // Leaders first, so a carriage follows where its leader is now (upstream sorts its
        // path controllers so).
        var progress: [UID: FollowPath.Progress] = [:]
        var placed: [(UID, FollowPath.Pose, FollowPath)] = []
        for (uid, path) in paths where path.follows == nil {
            let (pose, at) = path.pose(at: globalTime)
            progress[uid] = at
            placed.append((uid, pose, path))
        }
        for (uid, path) in paths {
            guard let leader = path.follows else { continue }
            // Upstream's carriage follows its leader's place on the path. A leader that itself
            // follows never has one set, so is taken to be at the start; one not loaded leaves
            // the carriage at the first waypoint.
            let at = progress[leader] ?? (paths[leader] != nil ? FollowPath.Progress() : nil)
            placed.append((uid, path.pose(following: at), path))
        }
        for (uid, pose, path) in placed {
            guard var s = shown[uid] else { continue }
            if pathOwn[uid] == nil { pathOwn[uid] = (s.object.axis, s.object.angle) }
            var ownOb = s.object
            if let o = pathOwn[uid] { ownOb.axis = o.axis; ownOb.angle = o.angle }
            let own = ownOb.orientation
            let rotation = path.rotation(facing: pose.direction, own: own).normalized
            let before = (position: s.object.position, rotation: s.object.orientation)
            guard pose.position.x.isFinite, pose.position.y.isFinite, pose.position.z.isFinite else { continue }
            let (axis, angle) = Self.axisAngle(rotation)
            s.object.position = pose.position
            s.object.axis = axis
            s.object.angle = angle
            shown[uid] = s
            if let e = s.entity { place(e, s.object, script: nil) }
            collision.move(uid, to: CollisionWorld.Placement(s.object))
            if before.position != pose.position || before.rotation != rotation {
                pathMoves[uid] = PathMove(from: before, to: (pose.position, rotation))
            }
        }
    }

    /// Path objects' own rotations, from the world's copy, which a path turns to face along it
    /// (the drawn copy is already turned).
    private var pathOwn: [UID: (axis: SIMD3<Float>, angle: Float)] = [:]

    private static func axisAngle(_ q: simd_quatd) -> (SIMD3<Float>, Float) {
        let (axis, angle) = ObjectPhysicsTransform(
            uid: .invalid, position: .zero,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)), clientTime: 0).axisAngle
        return (axis, angle)
    }

    /// Objects moved by physics (vehicles being driven, by us or anyone), placed by `move`
    /// rather than `update`, and kept out of instanced batches.
    private var driven: Set<UID> = []

    /// Puts an object moved by physics where it is this frame: `rotation` without scale.
    public func move(_ uid: UID, position: SIMD3<Double>, rotation: simd_quatd) {
        guard var s = shown[uid] else { return }
        let q = rotation.normalized
        let (axis, angle) = ObjectPhysicsTransform(
            uid: uid, position: position,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)), clientTime: 0).axisAngle
        s.object.position = position
        s.object.axis = axis
        s.object.angle = angle
        shown[uid] = s
        if driven.insert(uid).inserted, batchOf[uid] != nil {
            unbatch(uid)
            scheduleRebatch()
        }
        if let e = s.entity { place(e, s.object) }
        collision.move(uid, to: CollisionWorld.Placement(s.object))
    }

    /// Objects placed by `move` rather than by their world copy.
    public var drivenObjects: Set<UID> { driven }

    /// Puts an object moved by `move` back where its world copy says (a vehicle nobody drives
    /// any more, or one just summoned), and lets `update` place it from then on.
    public func stopDriving(_ uid: UID, at ob: WorldObject) {
        guard driven.remove(uid) != nil, var s = shown[uid] else { return }
        s.object.position = ob.position
        s.object.axis = ob.axis
        s.object.angle = ob.angle
        shown[uid] = s
        if let e = s.entity { place(e, s.object) }
        collision.move(uid, to: CollisionWorld.Placement(s.object))
    }

    /// Where an object is drawn now, for objects moved by `move`.
    public func placement(of uid: UID) -> (position: SIMD3<Double>, rotation: simd_quatd)? {
        shown[uid].map { (position: $0.object.position, rotation: $0.object.orientation) }
    }

    /// The entity an object is drawn with, for one whose parts we move ourselves (a ridden
    /// motorbike's), and materials for a skinned copy of its mesh, by the object's material:
    /// its own where they fit any mesh of it, plain ones (with its pictures) where it is drawn
    /// cut by light, with a lightmap or by vertex colours, which the copy hasn't got. Nil while
    /// it loads.
    public func partsTarget(of uid: UID) -> (entity: ModelEntity, materials: [any RealityKit.Material])? {
        guard let s = shown[uid], let entity = s.entity as? ModelEntity, let model = entity.model else { return nil }
        let count = max(s.object.materials.count, model.materials.count)
        if s.lightmap == nil, !s.hasVertexColours, model.materials.count >= s.object.materials.count {
            return (entity, model.materials)
        }
        let materials = (0 ..< count).map { i in
            plainMaterial(for: i < s.object.materials.count ? MaterialStyle(s.object.materials[i]) : .missing,
                          colourTexture: s.colourTextures[i])
        }
        return (entity, materials)
    }

    private static func isAnimated(_ ob: WorldObject) -> Bool {
        (WinterScript.cached(ob.script)?.changesWithTime ?? false) || FollowPath.of(ob) != nil
    }

    private func place(_ entity: Entity, _ ob: WorldObject) {
        place(entity, ob, script: WinterScript.cached(ob.script))
    }

    private func place(_ entity: Entity, _ ob: WorldObject, script: WinterScript?) {
        let p = SceneSpace.placement(of: ob, origin: origin, script: script, scriptTime: scriptTime)
        entity.transform = Transform(scale: p.scale, rotation: p.rotation, translation: p.translation)
    }

    /// Upstream `WorldObject::COLLIDABLE_FLAG`: solid to walk into.
    static func isCollidable(_ ob: WorldObject) -> Bool { ob.flags & 1 != 0 }

    private func remove(_ uid: UID) {
        driven.remove(uid)
        pathOwn[uid] = nil
        collision.remove(uid)
        retire(uid)
        guard let s = shown.removeValue(forKey: uid) else { return }
        release(s)
    }

    /// Cancels what `s` was loading and takes its entity away, freeing the mesh and textures
    /// once nothing else uses them.
    private func release(_ s: Shown) {
        s.task?.cancel()
        s.lightmapTask?.cancel()
        if s.lightmap != nil { stats.lightmaps -= 1 }
        for t in s.textureTasks { t.cancel() }
        // Downloads nobody else waits for are taken out of the line.
        withdraw(s.loadingURLs.filter { unwait($0) })
        if s.heldBack, heldBack[s.object.uid] != nil, shown[s.object.uid]?.token ?? s.token == s.token {
            heldBack[s.object.uid] = nil
            stats.objectsHeldBack = heldBack.count
        }
        for url in s.textureKeys {
            textureUsers[url, default: 1] -= 1
            if textureUsers[url] == 0 {
                textureUsers[url] = nil
                if let texture = textures.removeValue(forKey: url) {
                    forgetMaterials(using: texture)
                    RealityTexture.forgetOpacity(of: texture)
                }
                textureBytesHeld -= textureBytes.removeValue(forKey: url) ?? 0
                stats.textureMB = Double(textureBytesHeld) / 1_048_576
            }
        }
        stats.textures = textures.count
        if s.task != nil && s.entity == nil { stats.loading = max(0, stats.loading - 1) }
        if let e = s.entity {
            dropFromBatch(s.object.uid, entity: e)
            e.removeFromParent()
            stats.entities -= 1
            stats.released += 1
            note("release \(s.object.uid)")
            if let key = s.modelKey {
                meshUsers[key, default: 1] -= 1
                if meshUsers[key] == 0 {
                    meshUsers[key] = nil
                    meshes[key] = nil
                    stats.triangles -= meshTriangles.removeValue(forKey: key) ?? 0
                    stats.meshes = meshes.count
                    let source = self.source
                    Task { await source.forget(url: key) }
                }
            }
        }
    }

    // MARK: - Instancing

    // Objects that look the same (one model at one level of detail, the same materials, the
    // same colour textures arrived, and no lightmap) are drawn by one shared entity with
    // `MeshInstancesComponent`, one instance each. RealityKit's cost is mostly per entity,
    // and the main world repeats a lot of models. Needs iOS, macOS or visionOS 26; earlier
    // systems keep an entity per object.

    private struct BatchKey: Hashable {
        var modelKey: String
        var materials: [WorldMaterial]
        var texturedParts: [Int]
        var castsShadow: Bool
        /// Each part's shade, for objects drawn with baked light: only ones lit alike share.
        var shades: [BakedLight.Part]? = nil
        /// How snow lies on each part, while there is snow: a model lying on its side has it
        /// elsewhere than one standing up.
        var snow: [SnowCover.Lie]? = nil
    }

    @MainActor
    private final class Batch {
        let entity = Entity()
        /// Each object's own entity, kept out of the scene while the batch draws it. Its
        /// transform says where the instance goes.
        var members: [UID: Entity] = [:]
        var dirty = true
    }

    private var batches: [BatchKey: Batch] = [:]
    private var batchOf: [UID: BatchKey] = [:]
    private var rebatchTask: Task<Void, Never>?
    private var instancingFailed = false

    static var instancingAvailable: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) { return true }
        #endif
        return false
    }

    /// Regroups at most twice a second, so a burst of loads or textures is one pass.
    private func scheduleRebatch() {
        guard rebatchTask == nil else { return }
        rebatchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled else { return }
            self.rebatchTask = nil
            self.rebatch()
        }
    }

    private func batchKey(_ s: Shown) -> BatchKey? {
        // Shadow casters keep their own entities. RealityKit's shadow pass ignores a batch's
        // instance transforms: it draws the mesh once, unscaled, at the batch's own origin, so
        // the instances cast nothing and a stray shadow lands on the middle of the scene
        // (`InstancedShadowTests`).
        guard let key = s.modelKey, s.entity is ModelEntity, !s.heldBack, s.lightmap == nil, s.lightmapTask == nil,
              !s.castsShadow, !Self.isAnimated(s.object), !driven.contains(s.object.uid), paths[s.object.uid] == nil else { return nil }
        return BatchKey(modelKey: key, materials: s.object.materials, texturedParts: s.colourTextures.keys.sorted(),
                        castsShadow: s.castsShadow, shades: bakedLightActive ? s.baked?.parts : nil,
                        snow: snowMaterial != nil && SnowCover.lies(on: s.object) ? s.snow : nil)
    }

    private func rebatch() {
        let clock = ContinuousClock(), began = clock.now
        defer {
            let ms = (clock.now - began) / .milliseconds(1)
            stats.rebatches += 1
            stats.rebatchMs += ms
            stats.slowestRebatchMs = max(stats.slowestRebatchMs, ms)
        }
        var groups: [BatchKey: Set<UID>] = [:]
        if !instancingFailed, Self.instancingAvailable {
            for (uid, s) in shown {
                if let key = batchKey(s) { groups[key, default: []].insert(uid) }
            }
            groups = groups.filter { $0.value.count >= 2 }
        }
        // Objects whose look or entity changed leave their batch.
        for (uid, key) in batchOf {
            let current = shown[uid]?.entity
            let stays = groups[key]?.contains(uid) == true && current != nil && batches[key]?.members[uid] === current
            if !stays { unbatch(uid) }
        }
        for (key, uids) in groups {
            let batch: Batch
            if let existing = batches[key] {
                batch = existing
            } else {
                batch = Batch()
                batch.entity.name = "batch \(key.modelKey)"
                batches[key] = batch
                root.addChild(batch.entity)
            }
            for uid in uids where batch.members[uid] == nil {
                guard let e = shown[uid]?.entity else { continue }
                e.removeFromParent()
                batch.members[uid] = e
                batchOf[uid] = key
                batch.dirty = true
            }
        }
        for (key, batch) in batches {
            if batch.members.count < 2 {
                dissolve(key)
            } else if batch.dirty {
                build(batch, key: key)
            }
        }
        stats.batches = batches.count
        stats.batchedObjects = batchOf.count
    }

    /// Takes `uid` out of its batch, and puts its own entity back in the scene if the object
    /// still uses it.
    private func unbatch(_ uid: UID) {
        guard let key = batchOf.removeValue(forKey: uid), let batch = batches[key],
              let e = batch.members.removeValue(forKey: uid) else { return }
        batch.dirty = true
        if shown[uid]?.entity === e || retiring[uid]?.entity === e { root.addChild(e) }
    }

    /// For an entity being released: out of its batch without going back in the scene.
    private func dropFromBatch(_ uid: UID, entity: Entity) {
        guard let key = batchOf[uid], let batch = batches[key], batch.members[uid] === entity else { return }
        batchOf[uid] = nil
        batch.members[uid] = nil
        batch.dirty = true
        scheduleRebatch()
    }

    private func dissolve(_ key: BatchKey) {
        guard let batch = batches[key] else { return }
        for uid in Array(batch.members.keys) { unbatch(uid) }
        batch.entity.removeFromParent()
        batches[key] = nil
    }

    private func build(_ batch: Batch, key: BatchKey) {
        batch.dirty = false
        let members = Array(batch.members.values)
        guard let first = members.first as? ModelEntity, let model = first.model else { return }
        #if compiler(>=6.2)
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            do {
                let data = try LowLevelInstanceData(instanceCount: members.count)
                data.withMutableTransforms { transforms in
                    for (i, e) in members.enumerated() { transforms[i] = e.transform.matrix }
                }
                let modelID = model.mesh.contents.models.count > 1 ? model.mesh.contents.models.first?.id : nil
                // Bounds over every instance. Without them the group is culled by the mesh's own
                // bounds at the batch's origin, and its objects blink out as the camera turns.
                let meshBounds = model.mesh.bounds
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                for e in members {
                    let m = e.transform.matrix
                    var memberLo = SIMD3<Float>(repeating: .infinity), memberHi = SIMD3<Float>(repeating: -.infinity)
                    for corner in 0..<8 {
                        let p = SIMD3<Float>(corner & 1 == 0 ? meshBounds.min.x : meshBounds.max.x,
                                             corner & 2 == 0 ? meshBounds.min.y : meshBounds.max.y,
                                             corner & 4 == 0 ? meshBounds.min.z : meshBounds.max.z)
                        let w = m * SIMD4<Float>(p, 1)
                        memberLo = simd_min(memberLo, SIMD3(w.x, w.y, w.z))
                        memberHi = simd_max(memberHi, SIMD3(w.x, w.y, w.z))
                    }
                    lo = simd_min(lo, memberLo)
                    hi = simd_max(hi, memberHi)
                }
                var batchModel = model
                batchModel.boundsMargin = 0
                let instances = try MeshInstancesComponent(mesh: model.mesh, modelID: modelID, instances: data,
                                                           bounds: BoundingBox(min: lo, max: hi))
                batch.entity.components.set(batchModel)
                batch.entity.components.set(instances)
                batch.entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                if let light = first.components[ImageBasedLightReceiverComponent.self] {
                    batch.entity.components.set(light)
                }
                stats.batchBuilds += 1
                note("batch build \(members.count) of \(key.modelKey)")
                return
            } catch {
                // Back to an entity per object, everywhere.
                stats.noteFailure("instancing \(key.modelKey)", error)
                instancingFailed = true
                scheduleRebatch()
            }
        }
        #endif
    }
}
#endif
