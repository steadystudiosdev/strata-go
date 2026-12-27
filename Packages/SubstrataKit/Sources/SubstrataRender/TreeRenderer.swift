#if canImport(RealityKit)
import CoreGraphics
import Foundation
import RealityKit
import simd
import SubstrataAssets
import SubstrataProtocol

/// Draws the world's trees (`TreeScatter`): upstream's elm model close to the camera, and
/// beyond that a flat picture of one (an imposter) that turns to face the camera, as desktop
/// does past about 120 m. The elm model and its pictures come with the open-source desktop
/// client (glaretechnologies/substrata `resources/`); `scripts/fetch-assets.sh` downloads them.
///
/// Kept cheap for a phone:
/// - Close trees are the model with its branches simplified, an entity each (a handful in a
///   park), so they can cast shadows; RealityKit's shadow pass ignores instance transforms.
/// - Far trees are one mesh of squares with RealityKit's plain unlit material, rewritten only
///   when the camera has moved a few metres. Each square shows the one of upstream's four
///   pictures (lit from behind, front, left or right) that suits the sun and the view.
/// - While the phone is warm (`hot`), close trees reach less far and cast no shadows, and far
///   trees stop sooner.
@MainActor
public final class TreeRenderer {
    public let root = Entity()

    /// How far trees are drawn, in metres from the camera, along the ground.
    public struct Reach: Equatable, Sendable {
        /// Full models within this.
        public var near: Float
        /// Pictures from `near` out to this.
        public var far: Float
        /// Whether the full models cast shadows.
        public var shadows: Bool

        public init(near: Float, far: Float, shadows: Bool) {
            self.near = near
            self.far = far
            self.shadows = shadows
        }

        /// Upstream draws models to about 136 m and pictures to about 2.2 km (17 by 17 chunks
        /// of 256 m). A model costs about 8,500 triangles here, so the phone keeps them closer. On the phone
        /// (Dec 6, thermal Serious) trees cost nothing measurable with models to 25 m, and
        /// pictures that near looked dark and flat, so models now reach further, with shadows.
        /// Tree pictures cost ~6% of a frame at the world centre on a cool phone (Dec 8, all
        /// on vs none); past 1.5 km the hills' trees are a few pixels each.
        public static let cool = Reach(near: 60, far: 1500, shadows: true)
        public static let warm = Reach(near: 40, far: 1100, shadows: true)
    }

    public struct Stats: Equatable, Sendable {
        public var models = 0
        public var pictures = 0
        public var chunks = 0
        public var parks = 0
        /// The park objects' middles (world x, y), for finding one to look at.
        public var parkCentres: [SIMD2<Float>] = []
        /// Metres from the camera to the nearest tree, along the ground, at the last rebuild.
        public var nearestTree: Float?
        public var rebuilds = 0
        /// Times the park mask changed and the trees were scattered again.
        public var parkChanges = 0
        public var slowestRebuildMs = 0.0
        public var problems: [String] = []
    }

    public private(set) var stats = Stats()
    /// The reach while cool and while warm. Launch arguments `-SubstrataTreeNear` and
    /// `-SubstrataTreeFar` set the cool one, for measuring on the phone.
    public var coolReach = Reach.cool
    public var warmReach = Reach.warm

    private let map: TerrainMap
    private let origin: SIMD3<Double>
    private let imageBasedLight: Entity?
    private let modelSource: ModelSource?

    private let treeMesh: MeshResource
    private let barkMaterials: (lit: any RealityKit.Material, unlit: any RealityKit.Material)
    /// One per colour group (`colourGroups`), lit and unlit.
    private let leafMaterials: [(lit: any RealityKit.Material, unlit: any RealityKit.Material)]
    private let pictureMaterials: [any RealityKit.Material]

    private var chunks: [SIMD2<Int32>: [TreeScatter.Tree]] = [:]
    private var scattering: Task<Void, Never>?
    private var parks = ParkMask()
    /// Every park object seen this session, by uid, with what its footprint was drawn from.
    /// A park stays once seen: objects come and go from the client as the camera moves and
    /// as the world loads, and dropping a park then (and putting it back moments later)
    /// scattered every tree again, so they all vanished and came back.
    private var knownParks: [UID: (key: String, object: WorldObject, mesh: MeshData?)] = [:]
    private var parkTask: Task<Void, Never>?
    private var lastParkCheck = -Double.infinity

    /// Whether the warm reach is in use. It follows `hot` only once `hot` has held for
    /// `heatHold`, so a phone wavering at the edge of warm doesn't swap trees back and forth.
    private var warmReachInUse = false
    private var heatSince: (hot: Bool, at: ContinuousClock.Instant)?
    public var heatHold: Duration = .seconds(10)

    private var models: [SIMD2<Float>: ModelEntity] = [:]
    private var modelsUnlit = false
    private var modelsCastShadows = true
    private let pictures = Entity()
    private var pictureMesh: LowLevelMesh?
    private var pictureCapacity = 0

    /// What the last rebuild was for.
    private var builtAt: SIMD2<Float>?
    private var builtReach: Reach?
    private var builtSun: SIMD2<Float>?
    private var dirty = true

    /// Leaf colours: each channel of upstream's per-tree factor at two levels.
    nonisolated static let colourGroups = 8
    /// Rebuild once the camera has moved this far along the ground.
    nonisolated static let rebuildDistance: Float = 4

    /// Upstream's leaf (0.35) and bark (0.6) albedo, linear. Desktop's leaves also let light
    /// through (transmission 1.1), which RealityKit's material has no way to do, so these
    /// leaves are lifted a little to make up for it. An estimate until checked on the phone.
    /// On the phone (warm, so drawn with baked unlit light) leaves at 0.5 came out
    /// green 50-65 against lit grass at 92, where desktop's crowns are brighter than the
    /// grass: the material can't let light through the leaves as desktop's does, so they
    /// take the whole picture's brightness.
    nonisolated static let leafAlbedo: Float = 1
    /// Desktop's trunks read dark brown (about 34-54, 26-42, 25-37 in a
    /// screenshot); 0.6 drew them pale.
    nonisolated static let barkAlbedo: Float = 0.35
    /// Desktop's crowns are a saturated yellow green with almost no blue (sunlit about
    /// 58-92, 73-113, 22-36). Its leaves are lit through from behind with a yellow-green
    /// transmission picture; here they take the pale blue sky light instead, which drew
    /// them grey olive (83-91, 80-91, 60-69). This takes most of the blue back out of the
    /// leaves and the far pictures.
    nonisolated static let leafBalance = SIMD3<Float>(1, 1, 0.45)
    /// Where a leaf card is cut out. A fifth of each card is leaf, and the smaller mipmaps
    /// average that away, so at 0.5 crowns a few metres off thinned to bare twigs on the
    /// phone ("early spring"), and at 0.2 still showed many branches. Upstream softens this
    /// with alpha to coverage.
    ///
    /// The cut-out alone was not enough: above the cut RealityKit still blends a leaf by its
    /// opacity, so a crown 20-30 m off, drawn from mipmaps averaging about 0.2, came out a
    /// faint fifth-opaque haze and the branches showed through (p152-park-inside.png). The
    /// opacity is scaled by `leafOpacityScale` so those thinned mipmaps draw solid, and the
    /// cut-out is set against the scaled value (0.4 here is 0.1 in the picture).
    nonisolated static let leafOpacityScale: Float = 4
    nonisolated static let leafCutoff: Float = 0.4
    /// The same for the far pictures, whose cut-out is at a half.
    nonisolated static let pictureOpacityScale: Float = 2
    /// Imposter pictures are drawn unlit: their brightness is the picture's times this
    /// (linear), worked out from upstream's imposter shading (albedo 0.36 x 1.4 x 0.8 under
    /// the sun and sky at the level that makes sunlit marble match desktop), raised from 0.4
    /// after the phone showed close pictures at about half the grass's brightness.
    nonisolated static let pictureGain: Float = 1.4

    public init(map: TerrainMap, origin: SIMD3<Double>, imageBasedLight: Entity?, loader: ResourceLoader?, assets: Assets) {
        self.map = map
        self.origin = origin
        self.imageBasedLight = imageBasedLight
        modelSource = loader.map { ModelSource(loader: $0) }

        treeMesh = assets.treeMesh
        let bark = assets.bark, leaf = assets.leaf, imposter = assets.imposter

        func srgb(_ linear: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(pow(linear.x, 1 / 2.2), pow(linear.y, 1 / 2.2), pow(linear.z, 1 / 2.2))
        }
        // Upstream's elm materials have the identity texture matrix; world objects have v
        // flipped, which RealityKit's (1, 1) matches, so the elm's is (1, -1) here.
        let flipV = SIMD2<Float>(1, -1)
        var barkLit = PhysicallyBasedMaterial()
        barkLit.baseColor = .init(tint: RealityMesh.color(srgb(SIMD3(repeating: Self.barkAlbedo))), texture: MaterialParameters.Texture(bark, sampler: RealityMesh.RenderDebug.sampler))
        barkLit.textureCoordinateTransform = .init(offset: .zero, scale: flipV, rotation: 0)
        barkLit.roughness = 1.0
        var barkUnlit = UnlitMaterial(color: RealityMesh.color(srgb(SIMD3(repeating: Self.barkAlbedo))))
        barkUnlit.color = .init(tint: RealityMesh.color(srgb(SIMD3(repeating: Self.barkAlbedo))), texture: MaterialParameters.Texture(bark, sampler: RealityMesh.RenderDebug.sampler))
        barkUnlit.textureCoordinateTransform = .init(offset: .zero, scale: flipV, rotation: 0)
        barkMaterials = (lit: barkLit as any RealityKit.Material, unlit: barkUnlit as any RealityKit.Material)

        var leaves: [(lit: any RealityKit.Material, unlit: any RealityKit.Material)] = []
        var pictureMaterials: [any RealityKit.Material] = []
        for group in 0..<Self.colourGroups {
            let factor = Self.groupFactor(group)
            let tint = RealityMesh.color(srgb(factor * Self.leafBalance * Self.leafAlbedo))
            var lit = PhysicallyBasedMaterial()
            lit.baseColor = .init(tint: tint, texture: MaterialParameters.Texture(leaf.colour, sampler: RealityMesh.RenderDebug.sampler))
            lit.textureCoordinateTransform = .init(offset: .zero, scale: flipV, rotation: 0)
            // No shine: with roughness 0.5 the leaves mirrored the pale sky and read on the
            // phone as dusty grey olive (83-91, 80-91, 60-69) though the picture is a strong
            // green (108, 134, 23). Upstream's leaves have a weak Fresnel (0.3) and let light
            // through, which this material has no way to do.
            lit.roughness = 1.0
            lit.specular = 0.0
            lit.blending = .transparent(opacity: .init(scale: Self.leafOpacityScale, texture: MaterialParameters.Texture(leaf.opacity, sampler: RealityMesh.RenderDebug.sampler)))
            lit.opacityThreshold = Self.leafCutoff
            lit.faceCulling = .none
            var unlit = UnlitMaterial(color: tint)
            unlit.color = .init(tint: tint, texture: MaterialParameters.Texture(leaf.colour, sampler: RealityMesh.RenderDebug.sampler))
            unlit.textureCoordinateTransform = .init(offset: .zero, scale: flipV, rotation: 0)
            unlit.blending = .transparent(opacity: .init(scale: Self.leafOpacityScale, texture: MaterialParameters.Texture(leaf.opacity, sampler: RealityMesh.RenderDebug.sampler)))
            unlit.opacityThreshold = Self.leafCutoff
            unlit.faceCulling = .none
            leaves.append((lit: lit as any RealityKit.Material, unlit: unlit as any RealityKit.Material))

            var picture = UnlitMaterial(color: RealityMesh.color(srgb(factor * Self.leafBalance * Self.pictureGain)))
            picture.color = .init(tint: RealityMesh.color(srgb(factor * Self.leafBalance * Self.pictureGain)), texture: MaterialParameters.Texture(imposter.colour))
            picture.blending = .transparent(opacity: .init(scale: Self.pictureOpacityScale, texture: MaterialParameters.Texture(imposter.opacity)))
            picture.opacityThreshold = 0.5
            picture.faceCulling = .none
            pictureMaterials.append(picture)
        }
        leafMaterials = leaves
        self.pictureMaterials = pictureMaterials

        root.name = "trees"
        pictures.name = "tree pictures"
        pictures.orientation = SceneSpace.zUpToYUp
        pictures.components.set(DynamicLightShadowComponent(castsShadow: false))
        root.addChild(pictures)
        let d = UserDefaults.standard
        if d.object(forKey: "SubstrataTreeNear") != nil { coolReach.near = min(max(d.float(forKey: "SubstrataTreeNear"), 0), 500) }
        if d.object(forKey: "SubstrataTreeFar") != nil { coolReach.far = min(max(d.float(forKey: "SubstrataTreeFar"), 0), 5000) }
    }

    // MARK: - Assets

    /// The elm model with its bark simplified: upstream's has 12,500 bark triangles under
    /// 5,100 of leaf cards, and the bark mostly hides behind the leaves.
    nonisolated static func treeMeshData() throws -> MeshData {
        guard let url = Bundle.module.url(forResource: "elm", withExtension: "bmesh", subdirectory: "Trees") else {
            throw CocoaError(.fileNoSuchFile)
        }
        var mesh = try MeshData(try BatchedMesh.decode([UInt8](try Data(contentsOf: url))))
        var indices: [UInt32] = []
        var parts: [MeshData.Part] = []
        for part in mesh.parts.sorted(by: { $0.materialIndex < $1.materialIndex }) {
            var own = Array(mesh.indices[part.indexStart..<(part.indexStart + part.indexCount)])
            if part.materialIndex == 0 {
                own = MeshSimplify.sloppy(positions: mesh.positions, indices: own, targetIndexCount: own.count / 5, maxError: 0.1)
            }
            parts.append(.init(indexStart: indices.count, indexCount: own.count, materialIndex: part.materialIndex))
            indices += own
        }
        mesh.indices = indices
        mesh.parts = parts
        return mesh
    }

    /// A file bundled in `Trees`.
    nonisolated static func url(_ name: String, _ ext: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Trees") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }

    /// Decoded pictures on their way from the task that decoded them. Not changed after.
    struct DecodedImages: @unchecked Sendable {
        var bark: CGImage
        var leaf: CGImage
        var leafOpacity: CGImage
        var imposter: CGImage
        var imposterOpacity: CGImage
    }

    /// The model and pictures, ready to draw. Made once per run of the app: the slow parts
    /// (decoding, simplifying the bark) off the main thread, so a reconnect that makes the
    /// trees again doesn't stall a frame.
    @MainActor
    public final class Assets {
        let treeMesh: MeshResource
        let bark: TextureResource
        let leaf: (colour: TextureResource, opacity: TextureResource)
        let imposter: (colour: TextureResource, opacity: TextureResource)

        private static var cached: Assets?
        private static var loading: Task<Assets, Error>?

        public static func load() async throws -> Assets {
            if let cached { return cached }
            if let loading { return try await loading.value }
            let task = Task<Assets, Error> {
                let (mesh, images) = try await Task.detached(priority: .utility) {
                    (try TreeRenderer.treeMeshData(), try TreeRenderer.decodeImages())
                }.value
                func texture(_ image: CGImage, _ semantic: TextureResource.Semantic) throws -> TextureResource {
                    try TextureResource.generate(from: image, options: .init(semantic: semantic, mipmapsMode: .allocateAndGenerateAll))
                }
                return Assets(treeMesh: try RealityMesh.resource(for: mesh),
                              bark: try texture(images.bark, .color),
                              leaf: (try texture(images.leaf, .color), try texture(images.leafOpacity, .raw)),
                              imposter: (try texture(images.imposter, .color), try texture(images.imposterOpacity, .raw)))
            }
            loading = task
            do {
                let made = try await task.value
                cached = made
                loading = nil
                return made
            } catch {
                loading = nil
                throw error
            }
        }

        private init(treeMesh: MeshResource, bark: TextureResource, leaf: (TextureResource, TextureResource),
                     imposter: (TextureResource, TextureResource)) {
            self.treeMesh = treeMesh
            self.bark = bark
            self.leaf = (colour: leaf.0, opacity: leaf.1)
            self.imposter = (colour: imposter.0, opacity: imposter.1)
        }
    }

    nonisolated static func decodeImages() throws -> DecodedImages {
        func bytes(_ name: String, _ ext: String) throws -> [UInt8] { [UInt8](try Data(contentsOf: url(name, ext))) }
        let leaf = try bytes("elm_leaf", "png"), imposter = try bytes("elm_imposters", "png")
        return DecodedImages(bark: try ImageTexture.image(try bytes("elm_bark", "jpg"), maxPixelSize: 2048),
                             leaf: try ImageTexture.image(leaf, maxPixelSize: 2048),
                             leafOpacity: try opacityImage(leaf),
                             imposter: try ImageTexture.image(imposter, maxPixelSize: 2048),
                             imposterOpacity: try opacityImage(imposter))
    }

    /// A picture's alpha in every channel: RealityKit reads an opacity texture's red channel
    /// (`PrecipitationRenderer.fadeTexture`).
    nonisolated static func opacityImage(_ bytes: [UInt8]) throws -> CGImage {
        let rgba = try alphaPixels(bytes)
        var pixels = [UInt8](repeating: 255, count: rgba.width * rgba.height * 4)
        for i in 0..<(rgba.width * rgba.height) {
            let a = rgba.alpha[i]
            pixels[i * 4] = a; pixels[i * 4 + 1] = a; pixels[i * 4 + 2] = a
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: rgba.width, height: rgba.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rgba.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    /// Each pixel's alpha, top row first.
    nonisolated static func alphaPixels(_ bytes: [UInt8]) throws -> (width: Int, height: Int, alpha: [UInt8]) {
        let image = try ImageTexture.image(bytes, maxPixelSize: 4096)
        let width = image.width, height = image.height
        // RGBA with alpha kept as it is (premultiplying leaves the alpha channel alone).
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        let alpha = stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }
        guard drawn else { throw CocoaError(.fileReadCorruptFile) }
        return (width, height, alpha)
    }

    /// The colour group a tree's leaves are drawn with: its colour factor, each channel
    /// rounded to the lower or upper half of upstream's 0.7 to 1.
    nonisolated static func colourGroup(_ position: SIMD3<Float>) -> Int {
        let f = TreeScatter.colourFactor(position)
        return (f.x >= 0.85 ? 1 : 0) | (f.y >= 0.85 ? 2 : 0) | (f.z >= 0.85 ? 4 : 0)
    }

    /// The middle of a colour group's range in each channel.
    nonisolated static func groupFactor(_ group: Int) -> SIMD3<Float> {
        SIMD3(group & 1 != 0 ? 0.925 : 0.775, group & 2 != 0 ? 0.925 : 0.775, group & 4 != 0 ? 0.925 : 0.775)
    }

    // MARK: - Parks

    /// Looks for park objects among `objects` (at most every two seconds), and when they have
    /// changed, draws the ground under them into the park mask from their meshes.
    public func updateParks(_ objects: @autoclosure () -> [UID: WorldObject], now: Double) {
        guard now - lastParkCheck >= 2, parkTask == nil else { return }
        lastParkCheck = now
        var changed: [UID: (key: String, object: WorldObject)] = [:]
        for (uid, ob) in objects() where ParkMask.isPark(content: ob.content) {
            let key = "\(ob.modelURL) \(ob.position) \(ob.axis) \(ob.angle) \(ob.scale)"
            if knownParks[uid]?.key != key { changed[uid] = (key, ob) }
        }
        guard !changed.isEmpty else { return }
        let source = modelSource
        parkTask = Task { [weak self] in
            var loaded: [UID: (key: String, object: WorldObject, mesh: MeshData?)] = [:]
            for (uid, entry) in changed {
                let ob = entry.object
                var mesh: MeshData?
                if let source, !ob.modelURL.isEmpty, case .mesh(let m)? = try? await source.mesh(url: ob.modelURL) { mesh = m }
                loaded[uid] = (entry.key, ob, mesh)
            }
            guard let self else { return }
            for (uid, entry) in loaded {
                // A model that failed to load this time keeps the footprint it had.
                if entry.mesh == nil, let had = self.knownParks[uid], had.object.modelURL == entry.object.modelURL, had.mesh != nil {
                    self.knownParks[uid] = (entry.key, entry.object, had.mesh)
                } else {
                    self.knownParks[uid] = entry
                }
            }
            let meshes = self.knownParks.values.map { ($0.mesh, $0.object) }
            let mask = await Task.detached(priority: .utility) { Self.parkMask(meshes) }.value
            self.stats.parks = self.knownParks.count
            self.stats.parkCentres = self.knownParks.values.map { SIMD2(Float($0.object.position.x), Float($0.object.position.y)) }
                .sorted { simd_length_squared($0) < simd_length_squared($1) }
            if mask != self.parks {
                await self.rescatter(with: mask)
            }
            self.parkTask = nil
        }
    }

    /// Scatters the chunks held again under a new park mask, off the main thread, and only
    /// then swaps them in, so the trees drawn stay up until the new ones are ready.
    private func rescatter(with mask: ParkMask) async {
        scattering?.cancel()
        scattering = nil
        parks = mask
        let held = Array(chunks.keys), map = self.map
        let made = await Task.detached(priority: .utility) { () -> [(SIMD2<Int32>, [TreeScatter.Tree])] in
            held.map { c in (c, TreeScatter.trees(chunkX: c.x, chunkY: c.y, map: map, parks: mask.isEmpty ? nil : mask)) }
        }.value
        guard parks == mask else { return }
        for (c, trees) in made where chunks[c] != nil { chunks[c] = trees }
        stats.parkChanges += 1
        dirty = true
    }

    nonisolated static func parkMask(_ meshes: [(MeshData?, WorldObject)]) -> ParkMask {
        var mask = ParkMask()
        for (mesh, ob) in meshes {
            let r = SceneSpace.rotation(of: ob)
            var m = simd_float4x4(r)
            let s = SceneSpace.useScale(ob.scale)
            m.columns.0 *= s.x
            m.columns.1 *= s.y
            m.columns.2 *= s.z
            m.columns.3 = SIMD4(Float(ob.position.x), Float(ob.position.y), Float(ob.position.z), 1)
            if let mesh, !mesh.indices.isEmpty {
                mask.fill(positions: mesh.positions, indices: mesh.indices, transform: m)
            } else {
                // No mesh to hand (a voxel park, say): its bounding box from above.
                let lo = ob.boundsMin, hi = ob.boundsMax
                let corners = (0..<8).map { i in
                    SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)
                }
                let box: [UInt32] = [0, 1, 3, 0, 3, 2, 4, 5, 7, 4, 7, 6, 0, 1, 5, 0, 5, 4, 2, 3, 7, 2, 7, 6, 0, 2, 6, 0, 6, 4, 1, 3, 7, 1, 7, 5]
                mask.fill(positions: corners, indices: box, transform: m)
            }
        }
        return mask
    }

    // MARK: - Drawing

    /// Brings the trees up to date for a camera at `camera` (world position) with the sun
    /// towards `towardsSun` (Substrata, Z up). Cheap when nothing has changed: call it every frame.
    public func update(camera: SIMD3<Double>, towardsSun: SIMD3<Float>, hot: Bool, unlit: Bool) {
        let clock = ContinuousClock()
        if heatSince?.hot != hot { heatSince = (hot, clock.now) }
        if let since = heatSince, since.hot != warmReachInUse, clock.now - since.at >= heatHold {
            warmReachInUse = since.hot
        }
        let reach = warmReachInUse ? warmReach : coolReach
        let here = SIMD2(Float(camera.x), Float(camera.y))
        requestChunks(around: here, reach: reach.far)
        if unlit != modelsUnlit {
            modelsUnlit = unlit
            for (p, e) in models { e.model?.materials = materials(for: p) }
        }
        let sun = SIMD2(towardsSun.x, towardsSun.y)
        if !dirty, let at = builtAt, simd_distance(at, here) < Self.rebuildDistance, builtReach == reach, builtSun == sun { return }
        rebuild(at: here, reach: reach, sun: sun)
    }

    private func materials(for p: SIMD2<Float>) -> [any RealityKit.Material] {
        let group = Self.colourGroup(SIMD3(p, 0))
        return modelsUnlit ? [barkMaterials.unlit, leafMaterials[group].unlit] : [barkMaterials.lit, leafMaterials[group].lit]
    }

    /// The chunks within `far` of `here`, as upstream's grid round the camera.
    nonisolated static func wantedChunks(around here: SIMD2<Float>, far: Float) -> [SIMD2<Int32>] {
        let w = TreeScatter.chunkWidth
        let lo = SIMD2<Int32>(Int32(((here.x - far) / w).rounded(.down)), Int32(((here.y - far) / w).rounded(.down)))
        let hi = SIMD2<Int32>(Int32(((here.x + far) / w).rounded(.down)), Int32(((here.y + far) / w).rounded(.down)))
        var out: [SIMD2<Int32>] = []
        guard lo.x <= hi.x, lo.y <= hi.y else { return out }
        for y in lo.y...hi.y {
            for x in lo.x...hi.x {
                // The nearest point of the chunk to `here`.
                let minC = SIMD2(Float(x), Float(y)) * w
                let nearest = simd_clamp(here, minC, minC + w)
                if simd_distance(nearest, here) <= far { out.append(SIMD2(x, y)) }
            }
        }
        return out.sorted { simd_distance_squared(SIMD2<Float>($0) * w, here) < simd_distance_squared(SIMD2<Float>($1) * w, here) }
    }

    private func requestChunks(around here: SIMD2<Float>, reach far: Float) {
        guard scattering == nil, far > 0 else { return }
        let wanted = Self.wantedChunks(around: here, far: far)
        // Forget chunks well out of reach.
        let keep = Set(Self.wantedChunks(around: here, far: far + TreeScatter.chunkWidth * 2))
        let before = chunks.count
        chunks = chunks.filter { keep.contains($0.key) }
        if chunks.count != before { stats.chunks = chunks.count }
        let missing = wanted.filter { chunks[$0] == nil }
        guard !missing.isEmpty else { return }
        let map = self.map, parks = self.parks
        scattering = Task { [weak self] in
            let made = await Task.detached(priority: .utility) { () -> [(SIMD2<Int32>, [TreeScatter.Tree])] in
                var out: [(SIMD2<Int32>, [TreeScatter.Tree])] = []
                for c in missing {
                    if Task.isCancelled { break }
                    out.append((c, TreeScatter.trees(chunkX: c.x, chunkY: c.y, map: map, parks: parks.isEmpty ? nil : parks)))
                }
                return out
            }.value
            guard let self, !Task.isCancelled else { return }
            for (c, trees) in made { self.chunks[c] = trees }
            self.stats.chunks = self.chunks.count
            self.scattering = nil
            self.dirty = true
        }
    }

    private func rebuild(at here: SIMD2<Float>, reach: Reach, sun: SIMD2<Float>) {
        let clock = ContinuousClock(), began = clock.now
        dirty = false
        builtAt = here
        builtReach = reach
        builtSun = sun
        let near2 = reach.near * reach.near, far2 = reach.far * reach.far

        // Close trees: the model.
        var close: [SIMD2<Float>: TreeScatter.Tree] = [:]
        var far: [[TreeScatter.Tree]] = Array(repeating: [], count: Self.colourGroups)
        var farCount = 0
        var nearest2 = Float.infinity
        for (c, trees) in chunks {
            let minC = SIMD2(Float(c.x), Float(c.y)) * TreeScatter.chunkWidth
            let nearest = simd_clamp(here, minC, minC + TreeScatter.chunkWidth)
            if simd_distance_squared(nearest, here) > far2 { continue }
            for t in trees {
                let p = SIMD2(t.position.x, t.position.y)
                let d2 = simd_distance_squared(p, here)
                nearest2 = min(nearest2, d2)
                if d2 < near2 {
                    close[p] = t
                } else if d2 < far2 {
                    far[Self.colourGroup(t.position)].append(t)
                    farCount += 1
                }
            }
        }
        for (p, e) in models where close[p] == nil {
            e.removeFromParent()
            models[p] = nil
        }
        for (p, t) in close where models[p] == nil {
            let e = ModelEntity(mesh: treeMesh, materials: materials(for: p))
            let turn = simd_quatf(angle: TreeScatter.unitHash(t.position, salt: 1) * 2 * .pi, axis: SIMD3(0, 0, 1))
            e.orientation = SceneSpace.zUpToYUp * turn
            e.scale = SIMD3(repeating: t.scale)
            e.position = SIMD3<Float>(SceneSpace.toScene(SIMD3<Double>(Double(t.position.x), Double(t.position.y), Double(t.position.z)) - origin))
            if let imageBasedLight { e.components.set(ImageBasedLightReceiverComponent(imageBasedLight: imageBasedLight)) }
            e.components.set(DynamicLightShadowComponent(castsShadow: reach.shadows))
            root.addChild(e)
            models[p] = e
        }
        if modelsCastShadows != reach.shadows {
            modelsCastShadows = reach.shadows
            for e in models.values { e.components.set(DynamicLightShadowComponent(castsShadow: reach.shadows)) }
        }

        // Far trees: one square each, facing the camera.
        do {
            try writePictures(far, count: farCount, here: here, sun: sun)
        } catch {
            if stats.problems.count < 4 { stats.problems.append("tree pictures: \(error)") }
        }

        stats.models = models.count
        stats.nearestTree = nearest2.isFinite ? nearest2.squareRoot() : nil
        stats.pictures = farCount
        stats.rebuilds += 1
        stats.slowestRebuildMs = max(stats.slowestRebuildMs, (clock.now - began) / .milliseconds(1))
    }

    nonisolated static let pictureStride = 20 // float3 position, float2 uv

    private func writePictures(_ groups: [[TreeScatter.Tree]], count: Int, here: SIMD2<Float>, sun: SIMD2<Float>) throws {
        if count > pictureCapacity || pictureMesh == nil {
            let capacity = max(1024, Int(Double(count) * 1.5))
            var descriptor = LowLevelMesh.Descriptor()
            descriptor.vertexAttributes = [
                LowLevelMesh.Attribute(semantic: .position, format: .float3, offset: 0),
                LowLevelMesh.Attribute(semantic: .uv0, format: .float2, offset: 12),
            ]
            descriptor.vertexLayouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: Self.pictureStride)]
            descriptor.vertexCapacity = capacity * 4
            descriptor.indexCapacity = capacity * 6
            descriptor.indexType = .uint32
            let mesh = try LowLevelMesh(descriptor: descriptor)
            mesh.withUnsafeMutableIndices { raw in
                let indices = raw.bindMemory(to: UInt32.self)
                for i in 0..<capacity {
                    let v = UInt32(i * 4), k = i * 6
                    indices[k] = v; indices[k + 1] = v + 1; indices[k + 2] = v + 3
                    indices[k + 3] = v; indices[k + 4] = v + 3; indices[k + 5] = v + 2
                }
            }
            pictureMesh = mesh
            pictureCapacity = capacity
            pictures.components.set(ModelComponent(mesh: try MeshResource(from: mesh), materials: pictureMaterials))
        }
        guard let mesh = pictureMesh else { return }
        // Positions relative to the camera's spot on the ground, to keep the floats small.
        let base = SIMD3<Double>(Double(here.x), Double(here.y), 0)
        pictures.position = SIMD3<Float>(SceneSpace.toScene(base - origin))
        var parts: [LowLevelMesh.Part] = []
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let out = raw.bindMemory(to: Float.self)
            var quad = 0
            for (group, trees) in groups.enumerated() where !trees.isEmpty {
                let first = quad
                var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
                for t in trees {
                    let p = SIMD2(t.position.x, t.position.y)
                    let toTree = p - here
                    let length = simd_length(toTree)
                    let forward = length > 1e-3 ? toTree / length : SIMD2<Float>(0, 1)
                    let right = SIMD2(forward.y, -forward.x)
                    let height = t.scale * TreeScatter.imposterHeightPerScale
                    let half = right * (height * TreeScatter.imposterWidthOverHeight / 2)
                    let foot = SIMD3(toTree.x, toTree.y, t.position.z)
                    let sprite = Float(TreeScatter.sprite(tree: p, camera: here, towardsSun: sun))
                    let u0 = sprite * 0.25, u1 = u0 + 0.25
                    let corners = (foot - SIMD3(half, 0), foot + SIMD3(half, 0),
                                   foot - SIMD3(half, 0) + SIMD3(0, 0, height), foot + SIMD3(half, 0) + SIMD3(0, 0, height))
                    var k = quad * 20
                    func put(_ c: SIMD3<Float>, _ u: Float, _ v: Float) {
                        out[k] = c.x; out[k + 1] = c.y; out[k + 2] = c.z; out[k + 3] = u; out[k + 4] = v
                        k += 5
                    }
                    // RealityKit counts texture rows from the bottom of the picture (CloudSky).
                    put(corners.0, u0, 0)
                    put(corners.1, u1, 0)
                    put(corners.2, u0, 1)
                    put(corners.3, u1, 1)
                    lo = simd_min(lo, simd_min(corners.0, corners.1))
                    hi = simd_max(hi, simd_max(corners.2, corners.3))
                    quad += 1
                }
                parts.append(LowLevelMesh.Part(indexOffset: first * 6 * 4, indexCount: (quad - first) * 6, topology: .triangle,
                                               materialIndex: group, bounds: BoundingBox(min: lo, max: hi)))
            }
        }
        mesh.parts.replaceAll(parts)
    }

    public func removeAll() {
        scattering?.cancel()
        parkTask?.cancel()
        root.removeFromParent()
    }
}
#endif
