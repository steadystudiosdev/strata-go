import simd
import Testing
@testable import SubstrataRender

@Suite("Terrain")
struct TerrainTests {
    /// One 100 m section of 2 by 2 heights: 0 and 10 along the south edge, 20 and 30 north.
    static func smallMap() -> TerrainMap {
        var map = TerrainMap()
        map.sectionWidth = 100
        map.defaultZ = -80
        map.sections[SIMD2(0, 0)] = .init(width: 2, height: 2, heights: [0, 10, 20, 30])
        return map
    }

    @Test func readsHeightsAsUpstream() {
        let map = Self.smallMap()
        // The section is centred on the origin, and its first row is its south edge.
        #expect(map.height(x: -50, y: -50) == 0)
        #expect(map.height(x: -25, y: -50) == 5)
        #expect(map.height(x: 0, y: -50) == 10)
        #expect(map.height(x: -50, y: -25) == 10)
        #expect(map.height(x: -50, y: 0) == 20)
        #expect(map.height(x: 25, y: 25) == 30)
        // Outside every section.
        #expect(map.height(x: 200, y: 0) == -80)
        #expect(map.height(x: 0, y: -51) == -80)
        var scaled = map
        scaled.heightScale = 2
        #expect(scaled.height(x: 0, y: -50) == 20)
    }

    @Test func saysWhatTheGroundIsMadeOf() {
        var map = TerrainMap()
        map.sectionWidth = 100
        map.hasWater = true
        map.waterZ = -4
        // Blue is vegetation: none on the west half, all on the east.
        map.sections[SIMD2(0, 0)] = .init(width: 1, height: 1, heights: [0], maskWidth: 2, maskHeight: 1,
                                          mask: [255, 0, 0, 255, 0, 0, 255, 255])
        #expect(map.vegetationMask(x: -50, y: 0) == 0)
        #expect(map.vegetationMask(x: 10, y: 0) == 1)
        // High and dry: grass where the mask says, plain sediment elsewhere.
        #expect(map.surface(x: 10, y: 0, z: 20, normalZ: 1) == SIMD3(1, 0, 0))
        #expect(map.surface(x: -50, y: 0, z: 20, normalZ: 1) == SIMD3(0, 0, 0))
        // A metre above the water: beach sand, not yet wet. Not on a steep slope.
        #expect(map.surface(x: -50, y: 0, z: -3, normalZ: 1) == SIMD3(0, 1, 0))
        #expect(map.surface(x: -50, y: 0, z: -3, normalZ: 0.5).y == 0)
        // No grass at the water line even where the mask asks for it.
        #expect(map.surface(x: 10, y: 0, z: -4, normalZ: 1).x == 0)
        // Under water: wet sand, darker with depth.
        let shallow = map.surface(x: -50, y: 0, z: -5, normalZ: 1), deep = map.surface(x: -50, y: 0, z: -40, normalZ: 1)
        #expect(shallow.y == 1 && shallow.z >= 0.5 && shallow.z < deep.z && deep.z <= 0.95)
        // Without water there is no beach.
        map.hasWater = false
        #expect(map.surface(x: -50, y: 0, z: 1, normalZ: 1).y == 0)
    }

    @Test func buildsAGridWithAHoleAndASkirt() {
        var map = TerrainMap()
        map.defaultZ = 3
        let plain = TerrainMesh.grid(map: map, minCorner: SIMD2(64, 64), quadSize: 8, quadsX: 4, quadsY: 4, base: SIMD2(64, 64))
        #expect(plain.vertexCount == 25 && plain.triangleCount == 32)
        #expect(plain.positions[0] == SIMD3(0, 0, 3) && plain.positions[24] == SIMD3(32, 32, 3))
        #expect(plain.normals.allSatisfy { $0 == SIMD3(0, 0, 1) })
        #expect(plain.coloursAreLinear && plain.colours?.count == 25)
        // One texture repeat every 4 m, counted from a whole number of repeats.
        #expect(plain.uvs[0] == SIMD2(0, 0) && plain.uvs[1] == SIMD2(2, 0))
        // Anticlockwise from above, so it faces up.
        let a = plain.positions[Int(plain.indices[0])], b = plain.positions[Int(plain.indices[1])], c = plain.positions[Int(plain.indices[2])]
        #expect(simd_cross(b - a, c - a).z > 0)

        let holed = TerrainMesh.grid(map: map, minCorner: SIMD2(64, 64), quadSize: 8, quadsX: 4, quadsY: 4,
                                     hole: (min: SIMD2(72, 72), max: SIMD2(88, 88)), base: SIMD2(64, 64))
        #expect(holed.triangleCount == 24)

        let skirted = TerrainMesh.grid(map: map, minCorner: SIMD2(64, 64), quadSize: 8, quadsX: 4, quadsY: 4, skirt: 10, base: SIMD2(64, 64))
        #expect(skirted.vertexCount == 25 + 16 && skirted.triangleCount == 32 + 16 * 4)
        #expect(skirted.boundsMin.z == -7 && skirted.positions[25] == SIMD3(0, 0, -7))
        #expect(skirted.indices.allSatisfy { Int($0) < skirted.vertexCount })
    }

    @Test func levelsOfDetailMeetOnEachOthersLines() {
        var map = TerrainMap()
        map.sections[SIMD2(0, 0)] = .init(width: 1, height: 1, heights: [0])
        map.sections[SIMD2(0, 1)] = .init(width: 1, height: 1, heights: [0])
        for focus in [SIMD2<Float>(0, 0), SIMD2(37, 4000), SIMD2(-1900.5, 77), SIMD2(321, -655)] {
            let levels = TerrainMesh.levels(map: map, focus: focus)
            #expect(levels.count == 3)
            #expect(levels.map(\.quadSize) == [8, 32, 128])
            // The two sections, 8192 m wide and 16384 m north to south.
            #expect(levels[2].minCorner == SIMD2(-4096, -4096) && levels[2].quadsX == 64 && levels[2].quadsY == 128)
            for i in 0..<2 {
                let fine = levels[i], coarse = levels[i + 1]
                for corner in [fine.minCorner, fine.maxCorner] {
                    let steps = (corner - coarse.minCorner) / coarse.quadSize
                    #expect(steps == steps.rounded(.toNearestOrEven), "level \(i) at \(focus)")
                }
            }
            // The focus is well inside the finest level.
            #expect(simd_reduce_min(focus - levels[0].minCorner) >= 400 && simd_reduce_min(levels[0].maxCorner - focus) >= 400)
        }
        // Without sections there are still the two levels round the focus, at the default height.
        #expect(TerrainMesh.levels(map: TerrainMap(), focus: .zero).count == 2)
    }
}

#if canImport(RealityKit)
import CoreGraphics
import Foundation
import Metal
import RealityKit

@Suite("Terrain material")
@MainActor
struct TerrainMaterialTests {
    @Test func loadsTheShaderGraph() async throws {
        let template = try await TerrainMaterial.loadTemplate()
        for name in ["SedimentTexture", "VegetationTexture", "SandTexture", "SandScale"] {
            #expect(template.parameterNames.contains(name), "\(name)")
        }
    }

    static func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8) throws -> TextureResource {
        var bytes: [UInt8] = []
        for _ in 0..<16 { bytes += [r, g, b, 255] }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try TextureResource.generate(from: image, options: .init(semantic: .color))
    }

    #if os(macOS)
    /// Draws a square in red sediment, green vegetation and blue sand, with the vertex weights
    /// for each in turn, and reads the middle pixel back.
    @Test func mixesTheGroundByItsVertexWeights() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let template = try await TerrainMaterial.loadTemplate()
        let material = try TerrainMaterial.make(template: template, sediment: try Self.solid(255, 0, 0),
                                                vegetation: try Self.solid(0, 255, 0), sand: try Self.solid(0, 0, 255))
        func draw(_ weights: SIMD3<Float>) async throws -> [UInt8] {
            var data = MeshData()
            data.positions = [SIMD3(-1, -1, 0), SIMD3(1, -1, 0), SIMD3(1, 1, 0), SIMD3(-1, 1, 0)]
            data.normals = Array(repeating: SIMD3(0, 0, 1), count: 4)
            data.uvs = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
            data.colours = Array(repeating: weights, count: 4)
            data.coloursAreLinear = true
            data.indices = [0, 1, 2, 0, 2, 3]
            data.parts = [.init(indexStart: 0, indexCount: 6, materialIndex: 0)]
            data.boundsMin = SIMD3(-1, -1, 0)
            data.boundsMax = SIMD3(1, 1, 0)
            let mesh = try RealityMesh.resource(for: data)
            return try await VertexColourMaterialTests.middlePixel(of: ModelEntity(mesh: mesh, materials: [material]), device: device)
        }
        /// Which of red, green and blue is clearly the strongest.
        func strongest(_ p: [UInt8]) -> Int? {
            let v = p.prefix(3).map(Int.init)
            guard let top = v.max(), top > 60, let i = v.firstIndex(of: top) else { return nil }
            return v.enumerated().allSatisfy { $0.offset == i || $0.element * 3 < top } ? i : nil
        }
        let sediment = try await draw(SIMD3(0, 0, 0)), vegetation = try await draw(SIMD3(1, 0, 0))
        let sand = try await draw(SIMD3(0, 1, 0)), dark = try await draw(SIMD3(0, 0, 0.9))
        let drawn = strongest(sediment) == 0 && strongest(vegetation) == 1 && strongest(sand) == 2
            && Int(dark[0]) * 2 < Int(sediment[0])
        let what = "sediment \(sediment), vegetation \(vegetation), sand \(sand), dark \(dark)"
        if #available(macOS 26.0, *) {
            withKnownIssue("shader graphs draw nothing in RealityRenderer on the macOS 26 runner") {
                #expect(drawn, "\(what)")
            }
        } else {
            #expect(drawn, "\(what)")
        }
    }
    #endif
}
#endif

@Suite("Terrain disc")
struct TerrainDiscTests {
    @Test func makesARoundSlabOfGround() {
        var map = TerrainMap()
        map.sectionWidth = 1000
        // Flat at 2 m.
        map.sections[SIMD2(0, 0)] = .init(width: 2, height: 2, heights: [2, 2, 2, 2])
        let rings = 4, segments = 8
        let mesh = TerrainMesh.disc(map: map, centre: SIMD2(10, 20), radius: 30, rings: rings, segments: segments, floor: -5)
        // The middle, the rings, and the rim twice for the wall.
        #expect(mesh.vertexCount == 1 + rings * segments + 2 * segments)
        #expect(mesh.triangleCount == segments + (rings - 1) * segments * 2 + segments * 2)
        #expect(mesh.indices.allSatisfy { Int($0) < mesh.vertexCount })
        #expect(mesh.positions[0] == SIMD3(0, 0, 2))
        // The top is round, relative to the centre, and level.
        for p in mesh.positions[1...(rings * segments)] {
            #expect(simd_length(SIMD2(p.x, p.y)) <= 30.001)
            #expect(abs(p.z - 2) < 1e-5)
        }
        // The wall goes down to the floor.
        #expect(mesh.boundsMin.z == -5)
        #expect(mesh.boundsMax.z == 2)
        #expect(mesh.positions.last!.z == -5)
        // Every top triangle faces up.
        for t in 0..<(segments + (rings - 1) * segments * 2) {
            let a = mesh.positions[Int(mesh.indices[t * 3])], b = mesh.positions[Int(mesh.indices[t * 3 + 1])]
            let c = mesh.positions[Int(mesh.indices[t * 3 + 2])]
            #expect(simd_cross(b - a, c - a).z > 0)
        }
        // And every wall triangle faces out.
        let wallStart = segments + (rings - 1) * segments * 2
        for t in wallStart..<mesh.triangleCount {
            let a = mesh.positions[Int(mesh.indices[t * 3])], b = mesh.positions[Int(mesh.indices[t * 3 + 1])]
            let c = mesh.positions[Int(mesh.indices[t * 3 + 2])]
            let n = simd_cross(b - a, c - a)
            let middle = (a + b + c) / 3
            #expect(simd_dot(SIMD2(n.x, n.y), SIMD2(middle.x, middle.y)) > 0)
        }
    }
}
