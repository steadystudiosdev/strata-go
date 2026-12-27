import Foundation
import simd
import SubstrataProtocol
import Testing
@testable import SubstrataRender

/// Expected values come from a straight Python port of glare-core's `PCG32` and upstream's
/// `TerrainScattering::buildVegLocationInfo` (its hash table and all), so these check that
/// trees land where desktop puts them.
@Suite("Tree scattering")
struct TreeScatterTests {
    /// Vegetation everywhere over one 8 km section at height 7.
    static func greenMap(treeMask: [UInt8] = []) -> TerrainMap {
        var map = TerrainMap()
        map.sectionWidth = 8192
        map.sections[SIMD2(0, 0)] = .init(width: 1, height: 1, heights: [7], maskWidth: 1, maskHeight: 1, mask: [0, 0, 255, 255],
                                          treeMaskWidth: treeMask.isEmpty ? 0 : 1, treeMaskHeight: treeMask.isEmpty ? 0 : 1,
                                          treeMask: treeMask)
        return map
    }

    @Test func randomNumbersMatchGlareCore() {
        var a = PCG32(state: 0, sequence: 0)
        let first: [Float] = (0..<3).map { _ in a.unitRandom() }
        #expect(first == [0.8935741186141968, 0.21723008155822754, 0.360514760017395])
        var b = PCG32(state: UInt64(bitPattern: -1), sequence: 2)
        let second: [Float] = (0..<3).map { _ in b.unitRandom() }
        #expect(second == [0.7871483564376831, 0.6959896087646484, 0.5365911722183228])
    }

    @Test func placesTreesAsUpstream() throws {
        let map = Self.greenMap()
        let cases: [(SIMD2<Int32>, Int, SIMD2<Float>, Float)] = [
            (SIMD2(0, 0), 336, SIMD2(228.75497436523438, 55.61090087890625), 3.014920263833305),
            (SIMD2(-3, 5), 345, SIMD2(-525.776611328125, 1384.1407470703125), 3.0327236564963354),
            (SIMD2(2, -1), 346, SIMD2(740.7550048828125, -63.574188232421875), 3.0636828639232325),
        ]
        for (chunk, count, first, scale) in cases {
            let trees = TreeScatter.trees(chunkX: chunk.x, chunkY: chunk.y, map: map, parks: nil)
            // The reference compares distances in doubles; allow a tree either way at the edge.
            #expect(abs(trees.count - count) <= 2, "chunk \(chunk): \(trees.count) trees")
            let t = try #require(trees.first)
            #expect(simd_distance(SIMD2(t.position.x, t.position.y), first) < 1e-3)
            #expect(abs(t.scale - scale) < 1e-4)
            #expect(t.position.z == 7)
            // Inside the chunk, and never closer than upstream's minimum spacing.
            let lo = SIMD2<Float>(Float(chunk.x), Float(chunk.y)) * TreeScatter.chunkWidth
            for tree in trees {
                #expect(tree.position.x >= lo.x && tree.position.x < lo.x + TreeScatter.chunkWidth)
                #expect(tree.position.y >= lo.y && tree.position.y < lo.y + TreeScatter.chunkWidth)
            }
            let minDistance = 0.7 * Float(0.6).squareRoot() / TreeScatter.density.squareRoot()
            for i in trees.indices {
                for j in trees.indices where j > i {
                    #expect(simd_distance(trees[i].position, trees[j].position) >= minDistance * 0.999)
                }
            }
            // The same every time.
            #expect(TreeScatter.trees(chunkX: chunk.x, chunkY: chunk.y, map: map, parks: nil) == trees)
        }
    }

    @Test func growsOnlyOnVegetationOrParksWhereTheTreeMaskAllows() {
        // No vegetation: no trees, unless a park covers the ground.
        var bare = TerrainMap()
        bare.sectionWidth = 8192
        #expect(TreeScatter.trees(chunkX: 0, chunkY: 0, map: bare, parks: nil).isEmpty)
        var parks = ParkMask()
        // A park over the west half of chunk (0, 0).
        parks.fill(SIMD2(0, 0), SIMD2(128, 0), SIMD2(128, 256))
        parks.fill(SIMD2(0, 0), SIMD2(128, 256), SIMD2(0, 256))
        let inPark = TreeScatter.trees(chunkX: 0, chunkY: 0, map: bare, parks: parks)
        #expect(inPark.count > 120 && inPark.count < 220)
        #expect(inPark.allSatisfy { $0.position.x < 128 })
        // The tree mask says no.
        #expect(TreeScatter.trees(chunkX: 0, chunkY: 0, map: Self.greenMap(treeMask: [0]), parks: nil).isEmpty)
        #expect(!TreeScatter.trees(chunkX: 0, chunkY: 0, map: Self.greenMap(treeMask: [255]), parks: nil).isEmpty)
    }

    @Test func parkMaskCoversTheMiddleTwoKilometres() {
        #expect(ParkMask.isPark(content: "biome: park"))
        #expect(ParkMask.isPark(content: "biome: park, with grass"))
        #expect(!ParkMask.isPark(content: "a park"))
        var mask = ParkMask()
        #expect(mask.isEmpty)
        // A 10 m square turned 45 degrees about its middle at (-500, 300).
        let square: [SIMD3<Float>] = [SIMD3(-5, -5, 0), SIMD3(5, -5, 0), SIMD3(5, 5, 0), SIMD3(-5, 5, 0)]
        var m = simd_float4x4(simd_quatf(angle: .pi / 4, axis: SIMD3(0, 0, 1)))
        m.columns.3 = SIMD4(-500, 300, 0, 1)
        mask.fill(positions: square, indices: [0, 1, 2, 0, 2, 3], transform: m)
        #expect(!mask.isEmpty)
        #expect(mask.contains(SIMD2(-500, 300)))
        #expect(mask.contains(SIMD2(-500, 306.5)))
        #expect(!mask.contains(SIMD2(-505, 305)))
        #expect(!mask.contains(SIMD2(-500, 308)))
        // Outside the middle 2 km nothing is drawn, as upstream.
        var far = ParkMask()
        far.fill(SIMD2(1100, 0), SIMD2(1200, 0), SIMD2(1100, 100))
        #expect(far.isEmpty)
    }

    @Test func choosesTheImposterPictureForTheSun() {
        let tree = SIMD2<Float>(0, 100), camera = SIMD2<Float>(0, 0)
        // Looking north with the sun behind us: lit from the front.
        #expect(TreeScatter.sprite(tree: tree, camera: camera, towardsSun: SIMD2(0, -1)) == 1)
        // Into the sun: lit from behind.
        #expect(TreeScatter.sprite(tree: tree, camera: camera, towardsSun: SIMD2(0, 1)) == 0)
        // Sun in the east, to our right: lit from the right.
        #expect(TreeScatter.sprite(tree: tree, camera: camera, towardsSun: SIMD2(1, 0)) == 3)
        #expect(TreeScatter.sprite(tree: tree, camera: camera, towardsSun: SIMD2(-1, 0)) == 2)
    }

    @Test func colourFactorIsUpstreams() {
        let f = TreeScatter.colourFactor(SIMD3(123.5, -45.25, 0))
        #expect(f.min() >= 0.7 && f.max() <= 1)
        #expect(TreeScatter.colourFactor(SIMD3(123.5, -45.25, 9)) == f)
    }
}

#if canImport(RealityKit)
@Suite("Tree renderer")
struct TreeRendererTests {
    @Test func bundledElmIsSimplified() throws {
        let mesh = try TreeRenderer.treeMeshData()
        #expect(mesh.parts.count == 2)
        // Upstream's model has 17,645 triangles; the bark is cut to about a fifth.
        #expect(mesh.triangleCount < 9000)
        #expect(mesh.triangleCount > 5000)
        #expect(mesh.boundsMax.z > 3.5)
    }

    @Test func imposterPictureHasFourViewsWithAlpha() throws {
        let url = try TreeRenderer.url("elm_imposters", "png")
        let picture = try TreeRenderer.alphaPixels([UInt8](try Data(contentsOf: url)))
        #expect(picture.width == 1300 && picture.height == 417)
        // Clear in the top corner, solid in the middle of the first tree's crown.
        #expect(picture.alpha[0] < 10)
        #expect(picture.alpha[150 * picture.width + 160] > 200)
    }

    /// A camera standing at a known tree gets models for the trees round it, pictures for the
    /// rest, and fewer models while warm.
    @MainActor
    @Test func drawsModelsCloseAndPicturesFar() async throws {
        let map = TreeScatterTests.greenMap()
        let assets = try await TreeRenderer.Assets.load()
        let trees = TreeRenderer(map: map, origin: .zero, imageBasedLight: nil, loader: nil, assets: assets)
        trees.coolReach = .init(near: 60, far: 600, shadows: true)
        trees.warmReach = .init(near: 20, far: 300, shadows: false)
        trees.heatHold = .zero
        // Chunk (0, 0)'s first tree, from the reference.
        let camera = SIMD3<Double>(228.75, 55.61, 7)
        let sun = SIMD3<Float>(0.3, 0.2, 0.9)
        for _ in 0..<200 {
            trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
            if trees.stats.models > 0 && trees.stats.chunks >= 9 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
        let cool = trees.stats
        #expect(cool.nearestTree.map { $0 < 0.1 } == true)
        // About 0.005 trees a square metre within 60 m, less the spacing.
        #expect(cool.models > 20 && cool.models < 80, "\(cool.models) models")
        #expect(cool.pictures > 1000)
        #expect(trees.root.children.count == cool.models + 1)
        trees.update(camera: camera, towardsSun: sun, hot: true, unlit: true)
        #expect(trees.stats.models < cool.models)
        #expect(trees.stats.models > 0)
        #expect(trees.root.children.count == trees.stats.models + 1)
    }

    /// Trees stay drawn while a park appears (they are scattered again behind the scenes and
    /// swapped in), a park that drops out of the client's objects is kept, and a brief warm
    /// spell doesn't change the reach. Each of these used to empty or swap the trees on the
    /// phone ("random blinking").
    @MainActor
    @Test func treesStayUpWhileParksAndHeatChange() async throws {
        let map = TreeScatterTests.greenMap()
        let assets = try await TreeRenderer.Assets.load()
        let trees = TreeRenderer(map: map, origin: .zero, imageBasedLight: nil, loader: nil, assets: assets)
        trees.coolReach = .init(near: 60, far: 600, shadows: true)
        trees.warmReach = .init(near: 20, far: 300, shadows: false)
        let camera = SIMD3<Double>(228.75, 55.61, 7)
        let sun = SIMD3<Float>(0.3, 0.2, 0.9)
        for _ in 0..<200 {
            trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
            if trees.stats.models > 0 && trees.stats.chunks >= 9 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let before = trees.stats
        #expect(before.models > 0)

        var park = WorldObject(uid: UID(77))
        park.content = "biome: park"
        park.position = SIMD3(-400, -400, 0)
        park.boundsMin = SIMD3(-60, -60, 0)
        park.boundsMax = SIMD3(60, 60, 1)
        trees.updateParks([park.uid: park], now: 100)
        var fewest = Int.max
        for _ in 0..<200 {
            trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
            fewest = min(fewest, trees.stats.models)
            if trees.stats.parkChanges == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
        #expect(trees.stats.parkChanges == 1)
        #expect(fewest == before.models, "models dropped to \(fewest) of \(before.models) while the park came in")
        #expect(trees.stats.parks == 1)

        // The park leaves the client's objects: nothing changes.
        trees.updateParks([:], now: 200)
        try await Task.sleep(for: .milliseconds(100))
        trees.update(camera: camera, towardsSun: sun, hot: false, unlit: false)
        #expect(trees.stats.parks == 1)
        #expect(trees.stats.parkChanges == 1)
        #expect(trees.stats.models == before.models)

        // A moment warm keeps the cool reach.
        trees.update(camera: camera, towardsSun: sun, hot: true, unlit: false)
        trees.update(camera: camera, towardsSun: sun, hot: true, unlit: false)
        #expect(trees.stats.models == before.models)
    }

    @Test func chunksRoundTheCamera() {
        let chunks = TreeRenderer.wantedChunks(around: SIMD2(10, 10), far: 300)
        #expect(chunks.first == SIMD2(0, 0))
        #expect(chunks.contains(SIMD2(-2, 0)))
        #expect(!chunks.contains(SIMD2(-2, -2)))
        #expect(TreeRenderer.wantedChunks(around: .zero, far: 2200).count < 17 * 17 + 4 * 17)
    }
}
#endif
