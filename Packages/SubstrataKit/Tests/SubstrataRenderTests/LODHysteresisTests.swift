#if canImport(RealityKit)
import Testing
import SubstrataProtocol
import SubstrataAssets
@testable import SubstrataRender

/// Objects at a level-of-detail boundary keep their level until the camera is clearly past it.
@Suite("Level of detail hysteresis")
struct LODHysteresisTests {
    /// A 10 m cube: level 0 nearer than 62.5 m (10 / 0.16), level 1 beyond.
    static var cube: WorldObject {
        var ob = WorldObject(uid: UID(1))
        ob.boundsMin = .zero
        ob.boundsMax = SIMD3(repeating: 10)
        return ob
    }

    @Test func newObjectsTakeTheLevelForTheirDistance() {
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 60, current: nil) == 0)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 65, current: nil) == 1)
    }

    @Test func shownObjectsKeepTheirLevelNearTheBoundary() {
        // Just past the boundary either way: no change.
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 65, current: 0) == 0)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 60, current: 1) == 1)
        // Well past it: change.
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 80, current: 0) == 1)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 50, current: 1) == 0)
        // Two levels away is never kept.
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 1000, current: 0) == 2)
    }

    /// `-SubstrataMinObjectLOD 0`: close objects stop at level 0, further ones are unchanged.
    @Test func minimumLevelKeepsCloseObjectsAtLevelZero() {
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 10, current: nil, minLevel: -1) == -1)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 10, current: nil, minLevel: 0) == 0)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 10, current: -1, minLevel: 0) == 0)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 80, current: nil, minLevel: 0) == 1)
        #expect(WorldRenderer.lodLevel(of: Self.cube, distance: 65, current: 0, minLevel: 0) == 0)
    }

    /// A chunk drawn past 150 m stays drawn until 130 m, so the square doesn't flip between
    /// its chunk and its objects as the camera moves about near the boundary.
    @Test func drawnChunksStayUntilClearlyNear() {
        let coords = SIMD3<Int32>(3, 1, 0)
        let centre = LODChunk(coords: coords).centre
        func camera(_ d: Double) -> SIMD3<Double> { SIMD3(centre.x - d, centre.y, 0) }
        #expect(ChunkLayer.isFar(coords, from: camera(160)))
        #expect(!ChunkLayer.isFar(coords, from: camera(140)))
        #expect(ChunkLayer.isFar(coords, from: camera(140), drawn: true))
        #expect(!ChunkLayer.isFar(coords, from: camera(120), drawn: true))
    }

    /// A square changes to its coarse triangles past the distance plus the margin, and back
    /// only once it is nearer than the distance less the margin.
    @Test func chunksKeepTheirDetailNearTheCoarseLine() {
        let coords = SIMD3<Int32>(3, 1, 0)
        let centre = LODChunk(coords: coords).centre
        func camera(_ d: Double) -> SIMD3<Double> { SIMD3(centre.x - d, centre.y, 0) }
        let margin = ChunkLayer.Coarse.hysteresis
        #expect(!ChunkLayer.isCoarse(coords, from: camera(300 + margin - 5), distance: 300, shown: false))
        #expect(ChunkLayer.isCoarse(coords, from: camera(300 + margin + 5), distance: 300, shown: false))
        #expect(ChunkLayer.isCoarse(coords, from: camera(300 - margin + 5), distance: 300, shown: true))
        #expect(!ChunkLayer.isCoarse(coords, from: camera(300 - margin - 5), distance: 300, shown: true))
    }

    @Test func aChunkStaysWhileItsSquaresObjectsLoad() {
        let clock = ContinuousClock(), now = clock.now, limit = Duration.seconds(5)
        // Covering its square until now: it begins to linger.
        #expect(ChunkLayer.lingers(wasDrawn: true, since: nil, now: now, limit: limit) == now)
        // Never drawn: nothing to keep.
        #expect(ChunkLayer.lingers(wasDrawn: false, since: nil, now: now, limit: limit) == nil)
        // Lingering keeps its start, and ends when the time is up.
        let began = now - .seconds(2)
        #expect(ChunkLayer.lingers(wasDrawn: false, since: began, now: now, limit: limit) == began)
        #expect(ChunkLayer.lingers(wasDrawn: false, since: now - .seconds(6), now: now, limit: limit) == nil)
        // Turned off.
        #expect(ChunkLayer.lingers(wasDrawn: true, since: nil, now: now, limit: .zero) == nil)
    }

    @Test func squaresFallIntoThreeByThreeGroups() {
        #expect(ChunkLayer.group(of: SIMD3(0, 2, 0)) == SIMD3(0, 0, 0))
        #expect(ChunkLayer.group(of: SIMD3(3, 5, 0)) == SIMD3(1, 1, 0))
        #expect(ChunkLayer.group(of: SIMD3(-1, -3, 0)) == SIMD3(-1, -1, 0))
        #expect(ChunkLayer.group(of: SIMD3(-4, 0, 0)) == SIMD3(-2, 0, 0))
    }
}
#endif