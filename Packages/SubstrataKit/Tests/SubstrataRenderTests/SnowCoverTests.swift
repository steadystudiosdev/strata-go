import simd
import SubstrataProtocol
import Testing
@testable import SubstrataRender

@Suite("Snow cover")
struct SnowCoverTests {
    @Test func liesOnWhatFacesUp() {
        #expect(SnowCover.amount(up: 1) == 1)
        #expect(SnowCover.amount(up: 0.6) == 1)
        #expect(abs(SnowCover.amount(up: 0.58) - 0.5) < 0.01)
        #expect(SnowCover.amount(up: 0.56) == 0)
        #expect(SnowCover.amount(up: -1) == 0)
        #expect(SnowCover.amount(up: .nan) == 0)
    }

    @Test func aRoadIsAllSnowAndAWallHasNone() {
        // Material 0 has a triangle facing up and its underside; material 1 is upright.
        let mesh = BakedLightTests.mesh()
        #expect(SnowCover.lie(on: mesh, up: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 1)) == [.all, .none])
        // On its side, the wall is what faces up.
        #expect(SnowCover.lie(on: mesh, up: SIMD3(1, 0, 0), scale: SIMD3(1, 1, 1)) == [.none, .all])
    }

    @Test func aBoxInOneMaterialIsPartlySnow() {
        var mesh = BakedLightTests.mesh()
        mesh.parts = [MeshData.Part(indexStart: 0, indexCount: 9, materialIndex: 0)]
        #expect(SnowCover.lie(on: mesh, up: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 1)) == [.some])
        // Stretched very tall, it is as good as all wall.
        #expect(SnowCover.lie(on: mesh, up: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 100)) == [.none])
    }

    @Test func movingObjectsStayClear() {
        var ob = WorldObject(uid: UID(1))
        #expect(SnowCover.lies(on: ob))
        ob.flags |= 1 << 3
        #expect(!SnowCover.lies(on: ob))
    }

    @Test func whitensTheFarCitysRoofsOnly() {
        var mesh = BakedLightTests.mesh()
        mesh.colours = Array(repeating: SIMD3(0.2, 0.1, 0), count: 9)
        SnowCover.lay(on: &mesh)
        #expect(simd_distance(mesh.colours![0], SIMD3(repeating: SnowCover.albedo)) < 1e-5)
        #expect(mesh.colours![3] == SIMD3(0.2, 0.1, 0))
        #expect(mesh.colours![6] == SIMD3(0.2, 0.1, 0))
    }

    @Test func thePictureIsPaleAndGentlyUneven() {
        let size = 128
        let pixels = SnowCover.picture(size: size, towardsSun: SIMD3(0.5, 0.8, 0.3)).map(Float.init)
        #expect(pixels.count == size * size)
        let mean = pixels.reduce(0, +) / Float(pixels.count)
        // 0.85 linear is 237 in sRGB.
        #expect(abs(mean - 237) < 4, "mean \(mean)")
        let spread = (pixels.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(pixels.count)).squareRoot()
        #expect(spread > 0.5 && spread < 12, "spread \(spread)")
        // It repeats without a seam: the step across the edge is like any other.
        func step(_ a: Int, _ b: Int) -> Float {
            (0..<size).reduce(0) { $0 + abs(pixels[$1 * size + a] - pixels[$1 * size + b]) } / Float(size)
        }
        #expect(step(size - 1, 0) < step(size / 2 - 1, size / 2) * 3 + 1)
    }

    @Test func noSnowOnTheSeaBed() {
        var map = TerrainMap()
        map.hasWater = true
        map.waterZ = -4
        let points: [SIMD3<Float>] = [SIMD3(0, 0, 10), SIMD3(0, 0, -5), SIMD3(0, 0, -7.5)]
        #expect(TerrainMesh.snowAllowed(map: map, positions: points).map(\.x) == [1, 1, 0])
        map.hasWater = false
        #expect(TerrainMesh.snowAllowed(map: map, positions: points).map(\.x) == [1, 1, 1])
    }
}

#if canImport(RealityKit)
import RealityKit

@Suite("Snow material")
@MainActor
struct SnowMaterialTests {
    @Test func loadsAndMakesBothGraphs() async throws {
        let snow = try await SnowMaterial.load(towardsSun: SIMD3(0.5, 0.8, 0.3))
        let picture = try await SnowMaterial.picture(towardsSun: SIMD3(0.5, 0.8, 0.3))
        let plain = try snow.make(style: .missing, colourTexture: nil)
        #expect(plain.parameterNames.contains("SnowTexture"))
        #expect(!plain.parameterNames.contains("OpacityThreshold"))
        var leaf = WorldMaterial()
        leaf.flags = 1
        leaf.colourTextureURL = "leaf.png"
        let cut = try snow.make(style: MaterialStyle(leaf), colourTexture: picture)
        #expect(cut.parameterNames.contains("OpacityThreshold"))
    }

    @Test func theOtherGraphsTakeSnow() async throws {
        #expect(try await LightmapMaterial.loadTemplate().parameterNames.contains("SnowAmount"))
        let vertex = try await VertexColourMaterial.loadTemplate()
        #expect(vertex.parameterNames.contains("SnowAmount"))
        _ = try VertexColourMaterial.make(template: vertex, style: .missing, colourTexture: nil, snow: true)
        var ground = try TerrainMaterial.make(template: try await TerrainMaterial.loadTemplate(), sediment: nil, vegetation: nil, sand: nil)
        try TerrainMaterial.setSnow(try await SnowMaterial.picture(towardsSun: SIMD3(0, 1, 0)), on: &ground)
    }

    @Test func signsThatGlowKeepTheirMaterial() {
        var sign = WorldMaterial()
        sign.emission = SIMD3(1, 1, 1)
        sign.emissionLuminousFluxOrLuminance = 5000
        #expect(SnowMaterial.supports(MaterialStyle(sign)))
        #expect(!SnowMaterial.replacesPlain(MaterialStyle(sign)))
        #expect(SnowMaterial.replacesPlain(.missing))
    }

    @Test func glassHologramsAndDecalsStayClear() {
        func supports(_ change: (inout WorldMaterial) -> Void) -> Bool {
            var m = WorldMaterial()
            change(&m)
            return SnowMaterial.supports(MaterialStyle(m))
        }
        #expect(supports { _ in })
        #expect(!supports { $0.opacity = ScalarValue(0.5) })
        #expect(!supports { $0.flags = 4 })
        #expect(!supports { $0.flags = 32 })
    }
}
#endif
