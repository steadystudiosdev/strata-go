import Testing
import simd
@testable import SubstrataRender

@Suite("Baked light")
struct BakedLightTests {
    /// Two triangles of material 0, one facing up (+Z) and one down, and one of material 1 facing +X.
    static func mesh() -> MeshData {
        var m = MeshData()
        m.positions = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0),
                       SIMD3(0, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 0, 0),
                       SIMD3(0, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        m.normals = [SIMD3(0, 0, 1), SIMD3(0, 0, 1), SIMD3(0, 0, 1),
                     SIMD3(0, 0, -1), SIMD3(0, 0, -1), SIMD3(0, 0, -1),
                     SIMD3(1, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 0, 0)]
        m.uvs = [SIMD2<Float>](repeating: .zero, count: 9)
        m.indices = [0, 1, 2, 3, 4, 5, 6, 7, 8]
        m.parts = [MeshData.Part(indexStart: 0, indexCount: 6, materialIndex: 0),
                   MeshData.Part(indexStart: 6, indexCount: 3, materialIndex: 1)]
        return m
    }

    @Test func stepsRunFromTurnedAwayToSquareOn() {
        #expect(BakedLight.level(facing: -1, levels: 5) == 0)
        #expect(BakedLight.level(facing: 0, levels: 5) == 0)
        #expect(BakedLight.level(facing: 0.1, levels: 5) == 1)
        #expect(BakedLight.level(facing: 1, levels: 5) == 4)
        #expect(BakedLight.facing(level: 0, levels: 5) == 0)
        #expect(BakedLight.facing(level: 4, levels: 5) == 0.875)
        let dark = BakedLight.light(level: 0, levels: 5, sky: 0.45, sun: 0.75, gain: 2)
        #expect(dark == 0.9)
    }

    @Test func aPartLeftWholeGetsOneShadeForHowItFacesTheSunOnAverage() {
        // Material 0 is half facing the sun and half turned away; material 1 is side on.
        let layout = BakedLight.shade(Self.mesh(), towardsSun: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 1), shades: 9)
        #expect(layout.levels == 9)
        #expect(layout.partsBefore == 2)
        #expect(layout.parts == [BakedLight.Part(material: 0, level: 4), BakedLight.Part(material: 1, level: 0)])
        let side = BakedLight.shade(Self.mesh(), towardsSun: SIMD3(1, 0, 0), scale: SIMD3(1, 1, 1), shades: 9)
        #expect(side.parts == [BakedLight.Part(material: 0, level: 0), BakedLight.Part(material: 1, level: 8)])
    }

    @Test func aStretchedObjectTiltsItsNormals() {
        // A slope at 45 degrees, squashed flat along Z, faces nearly straight up.
        var m = MeshData()
        m.positions = [SIMD3(0, 0, 0), SIMD3(1, 0, 1), SIMD3(0, 1, 0)]
        m.normals = [SIMD3<Float>](repeating: simd_normalize(SIMD3(-1, 0, 1)), count: 3)
        m.uvs = [SIMD2<Float>](repeating: .zero, count: 3)
        m.indices = [0, 1, 2]
        m.parts = [MeshData.Part(indexStart: 0, indexCount: 3, materialIndex: 0)]
        let plain = BakedLight.shade(m, towardsSun: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 1), shades: 9)
        let squashed = BakedLight.shade(m, towardsSun: SIMD3(0, 0, 1), scale: SIMD3(1, 1, 0.01), shades: 9)
        #expect(plain.parts == [BakedLight.Part(material: 0, level: 6)])
        #expect(squashed.parts == [BakedLight.Part(material: 0, level: 8)])
    }
}
