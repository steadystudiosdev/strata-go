#if canImport(RealityKit)
import CoreGraphics
import Foundation
import OSLog
import RealityKit
import simd
import SubstrataAssets
import SubstrataProtocol

/// Draws a world's ground and water from its world settings: hills from the height maps,
/// sediment, grass and beach sand from the mask maps and detail textures, and a sheet of
/// water at the water level. After upstream's `TerrainSystem`, with three fixed levels of
/// detail in place of its quad tree.
@MainActor
public final class TerrainRenderer {
    public let root = Entity()
    public let spec: WorldSettings.Terrain
    /// What went wrong, for the stats overlay. Empty when all is well.
    public private(set) var problems: [String] = []
    public private(set) var triangles = 0
    /// True once the ground is drawn, so the view can take its flat stand-in away.
    public private(set) var isShown = false
    /// Called when the ground is first drawn.
    public var onShown: (() -> Void)?
    /// Called once the height maps and textures have loaded, whether or not levels are drawn.
    public var onLoaded: (() -> Void)?
    /// Whether to draw the ground round the focus. Off for a model on a table, which takes a
    /// `patch` instead.
    public var drawsLevels = true

    /// Covers the ground in snow (`SnowCover`), lit from this way to the sun (in the scene, Y
    /// up); nil for none.
    public var snowSun: SIMD3<Float>? {
        didSet { if snowSun != oldValue { updateSnow() } }
    }
    private var snowTask: Task<Void, Never>?

    private let loader: ResourceLoader
    private let origin: SIMD3<Double>
    private let imageBasedLight: Entity?
    private var map: TerrainMap?
    /// The ground's heights, once loaded: what walking stands on.
    public var groundMap: TerrainMap? { map }
    private var material: (any RealityKit.Material)?
    private var levels: [TerrainMesh.Level] = []
    private var levelEntities: [ModelEntity] = []
    private var loading: Task<Void, Never>?
    private var water: ModelEntity?
    /// Lights the water alone, with the sky as it looks, so the water mirrors the clouds.
    private let waterLight = Entity()
    private static let log = Logger(subsystem: "SubstrataKit", category: "terrain")

    /// The longest side, in pixels, the detail textures are kept at. One repeat covers 4 m.
    static let detailTextureSize = 1024

    public init(spec: WorldSettings.Terrain, loader: ResourceLoader, origin: SIMD3<Double>, imageBasedLight: Entity?) {
        self.spec = spec
        self.loader = loader
        self.origin = origin
        self.imageBasedLight = imageBasedLight
        root.addChild(waterLight)
    }

    public var hasWater: Bool { spec.flags & 1 != 0 }

    /// Fetches the height maps, mask maps and textures, then draws the ground around `focus`
    /// (the world's x and y). Safe to call again: it only loads once.
    public func load(focus: SIMD2<Double>) {
        guard loading == nil else { return }
        if hasWater { addWater() }
        loading = Task { [weak self] in
            guard let self else { return }
            let spec = self.spec, loader = self.loader
            var map = TerrainMap()
            map.sectionWidth = spec.sectionWidthMetres
            map.heightScale = spec.heightScale
            map.defaultZ = spec.defaultTerrainZ
            map.waterZ = spec.waterZ
            map.hasWater = self.hasWater
            var problems: [String] = []
            for section in spec.sections where !section.heightmapURL.isEmpty {
                do {
                    let bytes = try await loader.data(for: section.heightmapURL)
                    var decoded = try await Task.detached { try TerrainRenderer.decodeHeights(bytes) }.value
                    if !section.maskMapURL.isEmpty {
                        do {
                            let maskBytes = try await loader.data(for: section.maskMapURL)
                            let mask = try await Task.detached { try ImageTexture.rgba8(maskBytes, maxPixelSize: 2048) }.value
                            decoded.maskWidth = mask.width
                            decoded.maskHeight = mask.height
                            decoded.mask = mask.pixels
                        } catch {
                            problems.append("mask map \(section.x),\(section.y): \(error)")
                        }
                    }
                    if !section.treeMaskMapURL.isEmpty {
                        do {
                            let treeBytes = try await loader.data(for: section.treeMaskMapURL)
                            let trees = try await Task.detached { try ImageTexture.rgba8(treeBytes, maxPixelSize: 2048) }.value
                            decoded.treeMaskWidth = trees.width
                            decoded.treeMaskHeight = trees.height
                            // Upstream reads the first channel.
                            decoded.treeMask = stride(from: 0, to: trees.pixels.count, by: 4).map { trees.pixels[$0] }
                        } catch {
                            problems.append("tree mask map \(section.x),\(section.y): \(error)")
                        }
                    }
                    map.sections[SIMD2(section.x, section.y)] = decoded
                } catch {
                    problems.append("height map \(section.x),\(section.y): \(error)")
                }
            }
            var textures: [TextureResource?] = [nil, nil, nil]
            // Upstream's slots: 1 sediment, 2 vegetation, 3 beach sand. Slot 0, rock, is not drawn.
            for (i, slot) in [1, 2, 3].enumerated() where slot < spec.detailColourMapURLs.count && !spec.detailColourMapURLs[slot].isEmpty {
                do {
                    let bytes = try await loader.data(for: spec.detailColourMapURLs[slot])
                    let size = Self.detailTextureSize
                    let decoded = try await Task.detached { DecodedImage(image: try ImageTexture.image(bytes, maxPixelSize: size)) }.value
                    textures[i] = try Self.texture(decoded.image)
                } catch {
                    problems.append("detail texture \(slot): \(error)")
                }
            }
            do {
                let template = try await TerrainMaterial.loadTemplate()
                self.material = try TerrainMaterial.make(template: template, sediment: textures[0], vegetation: textures[1], sand: textures[2])
            } catch {
                problems.append("\(error)")
                // Plain sand rather than no ground.
                var plain = PhysicallyBasedMaterial()
                plain.baseColor = .init(tint: RealityMesh.color(SIMD3(0.62, 0.56, 0.42)))
                plain.roughness = 1.0
                self.material = plain
            }
            await self.laySnow()
            self.problems = problems + self.problems
            for problem in self.problems { Self.log.error("\(problem, privacy: .public)") }
            self.map = map
            self.onLoaded?()
            self.update(focus: focus)
        }
    }

    /// Puts snow on the ground's material, or takes it off, as `snowSun` says.
    private func laySnow() async {
        guard var material = material as? ShaderGraphMaterial else { return }
        do {
            // Asked again after the wait, in case it changed meanwhile.
            var picture: TextureResource?
            var sun: SIMD3<Float>?
            repeat {
                sun = snowSun
                picture = nil
                if let sun { picture = try await SnowMaterial.picture(towardsSun: sun) }
            } while sun != snowSun
            try TerrainMaterial.setSnow(picture, on: &material)
            self.material = material
        } catch {
            problems.append("snow: \(error)")
        }
    }

    private func updateSnow() {
        // Before the ground has loaded, `load` lays it.
        guard map != nil else { return }
        snowTask?.cancel()
        snowTask = Task { [weak self] in
            await self?.laySnow()
            guard let self, !Task.isCancelled, let material = self.material else { return }
            for entity in self.levelEntities { entity.model?.materials = [material] }
        }
    }

    /// A round slab of ground `radius` metres from `centre`, standing on `floor` (a height in
    /// the world), with the water inside it: for a model of the world on a table. Placed
    /// relative to the renderer's origin, as the levels are. Nil until the ground has loaded.
    public func patch(centre: SIMD2<Double>, radius: Double, floor: Double, origin: SIMD3<Double>? = nil) -> Entity? {
        guard let map, let material else { return nil }
        let origin = origin ?? self.origin
        let mesh = TerrainMesh.disc(map: map, centre: SIMD2(Float(centre.x), Float(centre.y)), radius: Float(radius),
                                    floor: Float(floor))
        guard !mesh.indices.isEmpty, let resource = try? RealityMesh.resource(for: mesh) else { return nil }
        let slab = Entity()
        let ground = ModelEntity(mesh: resource, materials: [material])
        ground.orientation = SceneSpace.zUpToYUp
        ground.position = SIMD3<Float>(SceneSpace.toScene(SIMD3(centre.x, centre.y, 0) - origin))
        if let imageBasedLight { ground.components.set(ImageBasedLightReceiverComponent(imageBasedLight: imageBasedLight)) }
        slab.addChild(ground)
        // Water over the parts of the slab below the water level, as a shallow drum.
        if hasWater, Double(mesh.boundsMin.z) < Double(spec.waterZ) {
            var water = PhysicallyBasedMaterial()
            water.baseColor = .init(tint: RealityMesh.color(Self.waterColour))
            water.roughness = 0.06
            water.blending = .transparent(opacity: .init(floatLiteral: Self.waterOpacity))
            let depth = Float(Double(spec.waterZ) - max(floor, Double(mesh.boundsMin.z)))
            let drum = ModelEntity(mesh: .generateCylinder(height: depth, radius: Float(radius) * 0.999), materials: [water])
            let middle = SIMD3(centre.x, centre.y, Double(spec.waterZ) - Double(depth) / 2)
            drum.position = SIMD3<Float>(SceneSpace.toScene(middle - origin))
            slab.addChild(drum)
        }
        return slab
    }

    /// A decoded image on its way from the task that decoded it. It is not changed after.
    private struct DecodedImage: @unchecked Sendable {
        let image: CGImage
    }

    /// Not async, so that every platform picks the same `generate`.
    private static func texture(_ image: CGImage) throws -> TextureResource {
        try TextureResource.generate(from: image, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }

    nonisolated static func decodeHeights(_ bytes: [UInt8]) throws -> TerrainMap.Section {
        let image = try EXRImage.decode(bytes)
        var heights = [Float](repeating: 0, count: image.width * image.height)
        for i in 0..<heights.count { heights[i] = image.rgba[i * 4] }
        return TerrainMap.Section(width: image.width, height: image.height, heights: heights)
    }

    /// Redraws the levels of detail that have moved since the last call, as the focus moves.
    public func update(focus: SIMD2<Double>) {
        guard drawsLevels, let map, let material else { return }
        let wanted = TerrainMesh.levels(map: map, focus: SIMD2(Float(focus.x), Float(focus.y)))
        guard wanted != levels else { return }
        for entity in levelEntities { entity.removeFromParent() }
        levelEntities = []
        triangles = 0
        for (i, level) in wanted.enumerated() {
            // The next finer level fills the middle of this one.
            let hole = i > 0 ? (min: wanted[i - 1].minCorner, max: wanted[i - 1].maxCorner) : nil
            let mesh = TerrainMesh.grid(map: map, minCorner: level.minCorner, quadSize: level.quadSize,
                                        quadsX: level.quadsX, quadsY: level.quadsY, hole: hole,
                                        skirt: i + 1 < wanted.count ? level.quadSize * 2 : 0, base: level.minCorner)
            guard !mesh.indices.isEmpty, let resource = try? RealityMesh.resource(for: mesh) else { continue }
            let entity = ModelEntity(mesh: resource, materials: [material])
            entity.orientation = SceneSpace.zUpToYUp
            let base = SIMD3<Double>(Double(level.minCorner.x), Double(level.minCorner.y), 0)
            entity.position = SIMD3<Float>(SceneSpace.toScene(base - origin))
            // The ground takes shadows but casting them would redraw it into the shadow map.
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            if let imageBasedLight { entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: imageBasedLight)) }
            root.addChild(entity)
            levelEntities.append(entity)
            triangles += mesh.triangleCount
        }
        levels = wanted
        let shown = !levelEntities.isEmpty
        if shown, !isShown { onShown?() }
        isShown = shown
    }

    /// The colour and opacity of the water. Upstream shades water with reflection, refraction
    /// and absorption; this is a smooth, partly clear sheet that mirrors the sky, over ground
    /// that `TerrainMap.surface` darkens with depth.
    /// The colour is set against desktop's sea seen from the beach, which is about
    /// (68, 126, 160) close by and (167, 186, 198) at the horizon.
    ///
    /// On the phone at (0.22, 0.55, 0.75) and opacity 0.8 the water close by was
    /// (115, 152, 183), too light and too red, and the sea bed showed through as pale shapes
    /// far out, which desktop's does not. Hence a darker blue that hides more.
    public static let waterColour = SIMD3<Float>(0.14, 0.44, 0.64)
    public static let waterOpacity: Float = 0.92

    private func addWater() {
        var water = PhysicallyBasedMaterial()
        water.baseColor = .init(tint: RealityMesh.color(Self.waterColour))
        water.roughness = 0.06
        water.metallic = 0.0
        water.blending = .transparent(opacity: .init(floatLiteral: Self.waterOpacity))
        // Upstream's water is 16 by 16 quads of 20 km.
        let sheet = ModelEntity(mesh: .generatePlane(width: 60_000, depth: 60_000), materials: [water])
        sheet.position = SIMD3(0, Float(Double(spec.waterZ) - origin.z), 0)
        sheet.components.set(DynamicLightShadowComponent(castsShadow: false))
        let light = waterLight.components.has(ImageBasedLightComponent.self) ? waterLight : imageBasedLight
        if let light { sheet.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light)) }
        root.addChild(sheet)
        self.water = sheet
    }

    /// Has the water mirror `sky` (the sky as it looks, clouds and all) in place of the light
    /// the rest of the world is lit by, which is paler. Desktop's water is mostly a mirror of
    /// its sky: pale at the horizon, bluer and clearer close by.
    public func reflect(sky: EnvironmentResource) {
        waterLight.components.set(ImageBasedLightComponent(source: .single(sky), intensityExponent: 0))
        water?.components.set(ImageBasedLightReceiverComponent(imageBasedLight: waterLight))
    }

    public func removeAll() {
        loading?.cancel()
        snowTask?.cancel()
        root.removeFromParent()
    }
}
#endif
