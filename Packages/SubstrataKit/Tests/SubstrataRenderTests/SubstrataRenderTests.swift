import Foundation
import simd
import Testing
import SubstrataTestFixtures
import SubstrataProtocol
import SubstrataAssets
@testable import SubstrataRender

private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 1e-5) -> Bool {
    simd_length(a - b) <= tolerance
}

@Suite("Scene space")
struct SceneSpaceTests {
    @Test func zUpBecomesYUp() {
        #expect(SceneSpace.toScene(SIMD3<Float>(1, 2, 3)) == SIMD3(1, 3, -2))
        #expect(near(SceneSpace.zUpToYUp.act(SIMD3(0, 0, 1)), SIMD3(0, 1, 0)))
        #expect(near(SceneSpace.zUpToYUp.act(SIMD3(0, 1, 0)), SIMD3(0, 0, -1)))
        #expect(near(SceneSpace.zUpToYUp.act(SIMD3(1, 0, 0)), SIMD3(1, 0, 0)))
        #expect(SceneSpace.fromScene(SceneSpace.toScene(SIMD3<Double>(4, 5, 6))) == SIMD3(4, 5, 6))
    }

    @Test func placesAnObjectAsUpstream() {
        var ob = WorldObject(uid: UID(1))
        ob.position = SIMD3(1010, 2000, 3)
        ob.axis = SIMD3(0, 0, 2) // Normalised before use.
        ob.angle = .pi / 2
        ob.scale = SIMD3(2, 1, 0) // A zero scale becomes tiny, not zero.
        let m = SceneSpace.matrix(of: ob, origin: SIMD3(1000, 2000, 0))

        // Local x (scaled by 2) turns to world y, which is scene -z.
        let x = m * SIMD4<Float>(1, 0, 0, 1)
        #expect(near(SIMD3(x.x, x.y, x.z), SceneSpace.toScene(SIMD3<Float>(10, 2, 3))))
        // Local z keeps pointing up, with the tiny scale.
        let z = m * SIMD4<Float>(0, 0, 1, 0)
        #expect(abs(z.y - 1e-6) < 1e-9 && abs(z.x) < 1e-9 && abs(z.z) < 1e-9)
        #expect(SceneSpace.useScale(SIMD3(0, -1e-8, 3)) == SIMD3(1e-6, 1e-6, 3))
    }

    @Test func zeroAxisMeansNoRotation() {
        var ob = WorldObject(uid: UID(1))
        ob.axis = .zero
        ob.angle = 1
        #expect(SceneSpace.rotation(of: ob) == simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
    }
}

@Suite("Mesh data")
struct MeshDataTests {
    @Test func fromABatchedMesh() throws {
        let mesh = try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315"))
        let data = try MeshData(mesh)
        #expect(data.vertexCount == 24)
        #expect(data.triangleCount == 12)
        #expect(data.normals.count == 24 && data.uvs.count == 24)
        #expect(data.parts.reduce(0) { $0 + $1.indexCount } == data.indices.count)
        #expect(data.parts.allSatisfy { $0.indexStart + $0.indexCount <= data.indices.count })
        #expect(data.indices.allSatisfy { Int($0) < data.vertexCount })
        #expect(simd_reduce_min(data.boundsMax - data.boundsMin) > 0)
        #expect(data.normals.allSatisfy { abs(simd_length($0) - 1) < 1e-2 })
    }

    @Test func everyMeshFixtureBuildsOrIsRejected() throws {
        for name in GoldenFixtures.meshNames {
            let bytes = try GoldenFixtures.mesh(name)
            guard let mesh = try? BatchedMesh.decode(bytes) else { continue }
            if let data = try? MeshData(mesh) {
                #expect(data.indices.allSatisfy { Int($0) < data.vertexCount }, "\(name)")
                #expect(data.normals.count == data.vertexCount && data.uvs.count == data.vertexCount, "\(name)")
            }
        }
    }

    @Test func batchesOfOneMaterialBecomeOnePart() {
        typealias Part = MeshData.Part
        let indices: [UInt32] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
        let parts = [Part(indexStart: 0, indexCount: 3, materialIndex: 1), Part(indexStart: 3, indexCount: 3, materialIndex: 0),
                     Part(indexStart: 6, indexCount: 3, materialIndex: 1), Part(indexStart: 9, indexCount: 3, materialIndex: 0)]
        let (merged, mergedParts) = MeshData.onePartPerMaterial(indices: indices, parts: parts)
        #expect(mergedParts == [Part(indexStart: 0, indexCount: 6, materialIndex: 0), Part(indexStart: 6, indexCount: 6, materialIndex: 1)])
        #expect(merged == [3, 4, 5, 9, 10, 11, 0, 1, 2, 6, 7, 8])
        // Already one part per material: left as it is.
        let single = [Part(indexStart: 0, indexCount: 6, materialIndex: 2), Part(indexStart: 6, indexCount: 6, materialIndex: 0)]
        let (same, sameParts) = MeshData.onePartPerMaterial(indices: indices, parts: single)
        #expect(same == indices && sameParts == single)
    }

    @Test func smoothNormalsWhenMissing() {
        let positions: [SIMD3<Float>] = [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)]
        let normals = MeshData.smoothNormals(positions: positions, indices: [0, 1, 2])
        #expect(normals.allSatisfy { near($0, SIMD3(0, 0, 1)) })
    }

    @Test func voxelFacesGetPlanarTextureCoordinates() throws {
        let mesh = try VoxelMesh.build([Voxel(SIMD3(2, 5, 7), material: 0)])
        let data = MeshData(mesh)
        for i in 0..<data.vertexCount {
            let p = data.positions[i], n = data.normals[i], uv = data.uvs[i]
            // As upstream's GENERATE_PLANAR_UVS.
            if abs(n.x) > 0.5 {
                #expect(uv == SIMD2(n.x < 0 ? -p.y : p.y, p.z))
            } else if abs(n.y) > 0.5 {
                #expect(uv == SIMD2(n.y > 0 ? -p.x : p.x, p.z))
            } else {
                #expect(uv == SIMD2(n.z < 0 ? -p.x : p.x, p.y))
            }
        }
        // Not all the same point, as before.
        #expect(Set(data.uvs.map { [$0.x, $0.y] }).count > 4)
    }

    @Test func fromAVoxel() throws {
        let mesh = try VoxelMesh.build([Voxel(SIMD3(0, 0, 0), material: 0), Voxel(SIMD3(3, 0, 0), material: 1)])
        let data = MeshData(mesh)
        #expect(data.triangleCount == 24)
        #expect(data.vertexCount == 72)
        #expect(data.parts.map(\.materialIndex) == [0, 1])
        #expect(data.parts.map(\.indexCount) == [36, 36])
        #expect(data.materialCount == 2)
        // Flat faces: every normal is a unit axis, pointing out of the cube it belongs to.
        for t in 0..<data.triangleCount {
            let i = Int(data.indices[t * 3])
            let n = data.normals[i]
            #expect(abs(abs(n.x) + abs(n.y) + abs(n.z) - 1) < 1e-5)
            let a = data.positions[i], b = data.positions[Int(data.indices[t * 3 + 1])], c = data.positions[Int(data.indices[t * 3 + 2])]
            let centre = (a + b + c) / 3
            let cube: SIMD3<Float> = centre.x < 2 ? SIMD3(0.5, 0.5, 0.5) : SIMD3(3.5, 0.5, 0.5)
            #expect(simd_dot(n, centre - cube) > 0, "triangle \(t) faces inwards")
        }
    }
}

@Suite("Material style")
struct MaterialStyleTests {
    @Test func aGlowKeepsItsTextureOnlyWhenItGlows() {
        var m = WorldMaterial()
        m.emission = SIMD3(1, 1, 1)
        m.emissionTextureURL = "sign.jpg"
        // No luminance: upstream multiplies by it, so there is no glow and no texture to load.
        #expect(MaterialStyle(m).emissionTextureURL.isEmpty)
        m.emissionLuminousFluxOrLuminance = 5000
        #expect(MaterialStyle(m).emissionTextureURL == "sign.jpg")
    }

    /// `RealityMesh.material` leaves `metallic` unset for a material that isn't metallic,
    /// which is only right while RealityKit's own default is zero.
    @MainActor @Test func aNewMaterialIsNotMetallic() {
        #expect(PhysicallyBasedMaterial().metallic.scale == 0)
        var m = WorldMaterial()
        m.metallicFraction.value = 0.8
        let made = RealityMesh.material(for: MaterialStyle(m)) as? PhysicallyBasedMaterial
        #expect(made?.metallic.scale == 0.8)
    }

    /// `RealityMesh.material` starts from a copy of a material that already has its roughness
    /// and metal, which is only right if a copy is its own material: colouring one must not
    /// colour the one it was copied from, or the next copy.
    @MainActor @Test func materialsCopiedFromOneStartStayApart() {
        var red = WorldMaterial(), blue = WorldMaterial()
        red.colour = SIMD3(1, 0, 0)
        blue.colour = SIMD3(0, 0, 1)
        red.roughness.value = 0.3
        blue.roughness.value = 0.3
        red.metallicFraction.value = 0.6
        blue.metallicFraction.value = 0.6
        let a = RealityMesh.material(for: MaterialStyle(red)) as? PhysicallyBasedMaterial
        let b = RealityMesh.material(for: MaterialStyle(blue)) as? PhysicallyBasedMaterial
        let start = RealityMesh.start(roughness: 0.3, metallic: 0.6)
        #expect(a?.roughness.scale == 0.3)
        #expect(b?.roughness.scale == 0.3)
        #expect(a?.metallic.scale == 0.6)
        #expect(a?.baseColor.tint != b?.baseColor.tint)
        #expect(start.baseColor.tint == PhysicallyBasedMaterial().baseColor.tint)
        #expect(start.roughness.scale == 0.3)
    }

    @Test func partsWaitingForDifferentPicturesShareALook() {
        var a = WorldMaterial(), b = WorldMaterial()
        a.colourTextureURL = "bricks.jpg"
        b.colourTextureURL = "leaves.png"
        b.flags = 1
        b.textureMatrix = SIMD4(4, 0, 0, -4)
        #expect(MaterialStyle(a) != MaterialStyle(b))
        #expect(MaterialStyle(a).withoutPictures == MaterialStyle(b).withoutPictures)
        // What is drawn without a picture still tells them apart.
        b.roughness.value = 0.1
        #expect(MaterialStyle(a).withoutPictures != MaterialStyle(b).withoutPictures)
        // A glow that follows a picture isn't drawn until the picture is there; a plain one is.
        var sign = WorldMaterial(), lamp = WorldMaterial()
        sign.emission = SIMD3(1, 1, 1)
        sign.emissionLuminousFluxOrLuminance = 5000
        lamp = sign
        sign.emissionTextureURL = "sign.jpg"
        #expect(MaterialStyle(sign).withoutPictures == MaterialStyle(WorldMaterial()).withoutPictures)
        #expect(MaterialStyle(lamp).withoutPictures.emissionStrength > 0)
    }

    @Test func leftoversAreNotTextureNames() {
        var m = WorldMaterial()
        for junk in ["<![CDATA[]]>", " 0", "0"] {
            m.colourTextureURL = junk
            #expect(MaterialStyle(m).colourTextureURL.isEmpty)
        }
        m.colourTextureURL = "bricks_1234.jpg"
        #expect(MaterialStyle(m).colourTextureURL == "bricks_1234.jpg")
    }

    @Test func sanitisesAsUpstream() {
        var m = WorldMaterial()
        m.colour = SIMD3(2, -1, 0.5)
        m.roughness = ScalarValue(.nan)
        m.metallicFraction = ScalarValue(3)
        m.opacity = ScalarValue(0.25)
        m.flags = 16
        let style = MaterialStyle(m)
        #expect(style.colour == SIMD3(1, 0, 0.5))
        #expect(style.roughness == 0.5)
        #expect(style.metallic == 1)
        #expect(style.isTransparent && style.doubleSided && !style.hologram)

        m.colour = SIMD3(.infinity, 0, 0)
        #expect(MaterialStyle(m).colour == SIMD3(repeating: 0.2))
    }

    /// A new material's emission colour is light grey with no luminance (upstream's default).
    /// Drawn as a glow, it washed every object out to near white.
    @Test func emissionNeedsLuminance() {
        var m = WorldMaterial()
        m.emission = SIMD3(repeating: 0.85)
        #expect(MaterialStyle(m).emission == .zero && MaterialStyle(m).emissionStrength == 0)

        m.emissionLuminousFluxOrLuminance = 683.002 * 106.856
        #expect(MaterialStyle(m).emission == SIMD3(repeating: 0.85))
        #expect(abs(MaterialStyle(m).emissionStrength - 1) < 1e-5)

        m.emissionLuminousFluxOrLuminance = .nan
        #expect(MaterialStyle(m).emission == .zero)
    }

    @Test func glassHologramsAndDecalsCastNoShadow() {
        var solid = WorldMaterial()
        solid.opacity = ScalarValue(1)
        var glass = solid
        glass.opacity = ScalarValue(0.3)
        var hologram = solid
        hologram.flags = 4
        var decal = solid
        decal.flags = 32
        #expect(MaterialStyle.castsShadow(solid))
        #expect(!MaterialStyle.castsShadow(glass) && !MaterialStyle.castsShadow(hologram) && !MaterialStyle.castsShadow(decal))
        #expect(MaterialStyle.castsShadow([]) && MaterialStyle.castsShadow([glass, solid]))
        #expect(!MaterialStyle.castsShadow([glass, hologram]))
    }

    @Test func textureSettings() {
        var m = WorldMaterial()
        #expect(MaterialStyle(m).textureScale == SIMD2(1, -1))
        m.textureMatrix = SIMD4(4, 0, 0, -2)
        m.colourTextureURL = "brick_1.jpg"
        m.flags = 1
        let style = MaterialStyle(m)
        #expect(style.textureScale == SIMD2(4, -2))
        #expect(style.colourTextureURL == "brick_1.jpg" && style.colourTextureHasAlpha)
    }
}

#if canImport(RealityKit)
import Metal
import RealityKit

@Suite("RealityKit meshes", .enabled(if: MTLCreateSystemDefaultDevice() != nil))
@MainActor
struct RealityMeshTests {
    @Test func buildsAMeshResource() throws {
        let data = try MeshData(try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315")))
        let resource = try RealityMesh.resource(for: data)
        let bounds = resource.bounds
        #expect(near(bounds.min, data.boundsMin, 1e-3) && near(bounds.max, data.boundsMax, 1e-3))
    }

    @Test func uploadsATexture() throws {
        let astc = try BasisTexture.decode(try GoldenFixtures.texture("Fencing_Iron"), target: .astc)
        let resource = try RealityTexture.resource(for: astc, srgb: true)
        #expect(resource.width == astc.width && resource.height == astc.height)
        let rgba = try BasisTexture.decode(try GoldenFixtures.texture("Fencing_Iron"), target: .rgba8)
        let fallback = try RealityTexture.resource(for: rgba, srgb: true)
        #expect(fallback.width == rgba.width)
        // A textured material builds.
        _ = RealityMesh.material(for: MaterialStyle(WorldMaterial()), colourTexture: resource)
    }

    /// Glass whose picture has alpha blends; only solid parts are cut out. The city north of
    /// parcel 968 has glass at opacity 0.52 with such a picture, and a cut at a half on
    /// alpha times opacity took its buildings' skins away.
    @Test func seeThroughPartsWithAlphaPicturesBlendNotCut() throws {
        var leaf = WorldMaterial()
        leaf.colourTextureURL = "leaf.png"
        leaf.flags = 1
        var glass = leaf
        glass.opacity = ScalarValue(0.52)
        #expect(RealityMesh.cutOutThreshold(MaterialStyle(leaf)) == 0.5)
        #expect(RealityMesh.cutOutThreshold(MaterialStyle(glass)) == nil)

        let rgba = try BasisTexture.decode(try GoldenFixtures.texture("Fencing_Iron"), target: .rgba8)
        let texture = try RealityTexture.resource(for: rgba, srgb: true)
        let lit = RealityMesh.material(for: MaterialStyle(glass), colourTexture: texture) as? PhysicallyBasedMaterial
        #expect(lit?.opacityThreshold == nil)
        let unlit = RealityMesh.unlitMaterial(for: MaterialStyle(glass), colourTexture: texture, cutOuts: true) as? UnlitMaterial
        #expect(unlit?.opacityThreshold == nil)
        let solid = RealityMesh.material(for: MaterialStyle(leaf), colourTexture: texture) as? PhysicallyBasedMaterial
        #expect(solid?.opacityThreshold == 0.5)
    }

    @Test func buildsALightmappedMesh() throws {
        var data = try MeshData(try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315")))
        data.lightmapUVs = data.uvs
        let resource = try RealityMesh.resource(for: data)
        #expect(near(resource.bounds.min, data.boundsMin, 1e-3))
    }

    @Test func packsVerticesInterleavedOffTheMainActor() async throws {
        var data = try MeshData(try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315")))
        data.lightmapUVs = data.uvs.map { $0 * 0.5 }
        let input = data
        let packed = await Task.detached { RealityMesh.packVertices(input) }.value
        #expect(packed.count == data.vertexCount * 10)
        let last = data.vertexCount - 1, o = last * 10
        #expect(packed[o] == data.positions[last].x && packed[o + 5] == data.normals[last].z)
        #expect(packed[o + 6] == data.uvs[last].x && packed[o + 9] == data.lightmapUVs![last].y)
        let resource = try RealityMesh.resource(for: data, packedVertices: packed)
        #expect(near(resource.bounds.max, data.boundsMax, 1e-3))
    }

    @Test func packsVertexColoursAsLinear() throws {
        var data = try MeshData(try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315")))
        data.colours = Array(repeating: SIMD3(1, 0.5, 0), count: data.vertexCount)
        data.lightmapUVs = data.uvs
        let packed = RealityMesh.packVertices(data)
        #expect(packed.count == data.vertexCount * 14)
        // Upstream's approximation: 1 stays 1, a half is about 0.214, 0 stays 0.
        #expect(abs(packed[8] - 1) < 1e-3 && abs(packed[9] - 0.215) < 2e-3 && packed[10] == 0 && packed[11] == 1)
        #expect(packed[12] == data.uvs[0].x && packed[13] == data.uvs[0].y)
        _ = try RealityMesh.resource(for: data, packedVertices: packed)
    }

    @Test func uploadsALightmap() throws {
        let exr = try EXRImage.decode(try GoldenFixtures.exr("ob_163088_lightmap"))
        let resource = try RealityTexture.resource(for: exr.gpuTexture(), srgb: false)
        #expect(resource.width == exr.width && resource.height == exr.height)
    }
}
#endif

@Suite("Lightmaps")
struct LightmapTests {
    @Test func exrBecomesHalfFloat() throws {
        let exr = try EXRImage.decode(try GoldenFixtures.exr("ob_163088_lightmap"))
        let texture = exr.gpuTexture()
        #expect(texture.format == .rgba16Float)
        #expect(texture.data.count == exr.width * exr.height * 8)
        #expect(texture.levels.count == 1)
        // The first pixel's red, as a little-endian half, is within half precision of the float.
        let bits = UInt16(texture.data[0]) | UInt16(texture.data[1]) << 8
        let exponent = Int(bits >> 10 & 0x1F), mantissa = Float(bits & 0x3FF)
        let back = exponent == 0 ? mantissa * 0x1p-24 : (1 + mantissa / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
        let want = max(exr.rgba[0], 0)
        #expect(abs(back - want) <= max(want, 1e-4) * 1e-3)
    }

    @Test func meshesWithoutLightmapCoordinatesHaveNone() throws {
        let data = try MeshData(try BatchedMesh.decode(try GoldenFixtures.mesh("Cube_obj_11907297875084081315")))
        #expect(data.lightmapUVs == nil || data.lightmapUVs?.count == data.vertexCount)
    }

    @Test func voxelLightmapCoordinatesFollowTheirTriangles() throws {
        let mesh = try VoxelMesh.build([Voxel(SIMD3(0, 0, 0), material: 1), Voxel(SIMD3(3, 0, 0), material: 0)])
        let uvs = LightmapUnwrap.voxelLightmapUVs(mesh, position: SIMD3(10, 20, 0), axis: SIMD3(0, 0, 1), angle: 0,
                                                  scale: SIMD3(repeating: 1))
        #expect(uvs.count == mesh.triangles.count * 3)
        #expect(uvs.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
        let data = MeshData(mesh, lightmapUVs: uvs)
        let lightmap = try #require(data.lightmapUVs)
        #expect(lightmap.count == data.vertexCount)
        // Triangles are regrouped by material, so match each vertex back to its corner by position.
        for (t, tri) in mesh.triangles.enumerated() {
            let corners = [tri.indices.0, tri.indices.1, tri.indices.2]
            for (i, c) in corners.enumerated() {
                let p = mesh.positions[Int(c)]
                #expect(data.positions.indices.contains { data.positions[$0] == p && lightmap[$0] == uvs[t * 3 + i] })
            }
        }
        #expect(MeshData(mesh, lightmapUVs: Array(uvs.dropLast())).lightmapUVs == nil)
    }

    @Test func sunDirectionFollowsTheWorldSettings() {
        let d = SkyLighting.sunDirection(theta: .pi / 4, phi: 1)
        #expect(abs(simd_length(d) - 1) < 1e-6)
        #expect(abs(d.z - cos(Float.pi / 4)) < 1e-6)
        #expect(abs(atan2(d.y, d.x) - 1) < 1e-5)
        #expect(SkyLighting.sunDirection(theta: 0, phi: 2.5) == SIMD3(0, 0, 1))
    }

    @Test func skyImageFadesFromZenithToGround() {
        let height = 32
        let pixels = SkyLighting.skyImage(height: height)
        #expect(pixels.count == height * 2 * height * 4)
        func pixel(_ x: Int, _ y: Int) -> SIMD3<UInt8> {
            let i = (y * height * 2 + x) * 4
            return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
        }
        let top = pixel(0, 0), bottom = pixel(5, height - 1)
        let day = SkyLighting.Palette.day
        #expect(abs(Int(top.z) - Int(day.zenith.z * 255)) <= 8)
        #expect(abs(Int(bottom.y) - Int(day.ground.y * 255)) <= 2)
        // The same all the way round.
        #expect(pixel(0, 10) == pixel(height + 3, 10))
        #expect(pixels[3] == 255)
    }

    @Test func sunlitGroundLightsWallsFromBelow() {
        let light = SkyLighting.Palette.light(sunLux: 4000, sunUp: 0.8)
        // Brighter than the grass of the sky that is looked at, and warm, not blue.
        #expect(light.ground.x > 0.6 && light.ground.x > light.ground.z)
        #expect(light.ground.x > SkyLighting.Palette.day.ground.x * 2)
        // It follows the sun's strength and height, and the bounce setting.
        #expect(SkyLighting.Palette.light(sunLux: 2000, sunUp: 0.8).ground.x < light.ground.x)
        #expect(SkyLighting.Palette.light(sunLux: 4000, sunUp: 0.3).ground.x < light.ground.x)
        #expect(SkyLighting.Palette.light(sunLux: 4000, sunUp: 0.8, bounce: 0).ground == .zero)
        #expect(SkyLighting.Palette.light(sunLux: 4000, sunUp: -0.2).ground == .zero)
        // An 8-bit image holds no more than 1.
        #expect(abs(SkyLighting.Palette.light(sunLux: 100_000, sunUp: 1).ground.x - 1) < 1e-4)
        // The sky half does not depend on the sun here, and is less blue than the sky looks.
        #expect(light.zenith == SkyLighting.Palette.light(sunLux: 0, sunUp: 1).zenith)
        #expect(light.zenith.z / light.zenith.x < SkyLighting.Palette.day.zenith.z / SkyLighting.Palette.day.zenith.x)
    }
}

#if canImport(RealityKit)
import RealityKit
#if os(macOS)
import AppKit
#endif

@Suite("Lightmap material")
@MainActor
struct LightmapMaterialTests {
    @Test func loadsTheShaderGraph() async throws {
        let template = try await LightmapMaterial.loadTemplate()
        for name in ["BaseColorTexture", "Tint", "TextureScale", "LightmapTexture", "LightmapScale", "Emission",
                     "Roughness", "Metallic", "OpacityScale", "OpacityThreshold"] {
            #expect(template.parameterNames.contains(name), "\(name)")
        }
    }

    @Test func makesAMaterialForAPart() async throws {
        let template = try await LightmapMaterial.loadTemplate()
        let exr = try EXRImage.decode(try GoldenFixtures.exr("ob_163088_lightmap"))
        let lightmap = try RealityTexture.resource(for: exr.gpuTexture(), srgb: false)
        var style = MaterialStyle.missing
        style.doubleSided = true
        let m = try LightmapMaterial.make(template: template, style: style, colourTexture: nil, lightmap: lightmap,
                                          brightness: 1 / .pi)
        #expect(m.faceCulling == .none)
    }

    @Test func transparentMaterialsKeepTheirOwn() {
        var style = MaterialStyle.missing
        style.opacity = 0.5
        #expect(LightmapMaterial.supports(.missing))
        #expect(!LightmapMaterial.supports(style))
    }
}

@Suite("Vertex colour material")
@MainActor
struct VertexColourMaterialTests {
    @Test func loadsTheShaderGraph() async throws {
        let template = try await VertexColourMaterial.loadTemplate()
        for name in ["BaseColorTexture", "Tint", "TextureScale", "Emission", "Roughness", "Metallic",
                     "OpacityScale", "OpacityThreshold"] {
            #expect(template.parameterNames.contains(name), "\(name)")
        }
    }

    @Test func loadsTheUnlitChunkGraph() async throws {
        _ = try await ChunkUnlitMaterial.load()
    }

    @Test func windMaterialsKeepTheirOwn() {
        var wind = WorldMaterial()
        wind.flags = 8
        #expect(!VertexColourMaterial.supports(MaterialStyle(wind)))
        #expect(VertexColourMaterial.supports(.missing))
    }

    #if os(macOS)
    /// Draws a white square whose vertices are red, then one whose vertices are green, and
    /// reads the middle pixel back.
    @Test func drawsTheVertexColour() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let template = try await VertexColourMaterial.loadTemplate()
        var white = WorldMaterial()
        white.colour = SIMD3(1, 1, 1)
        let material = try VertexColourMaterial.make(template: template, style: MaterialStyle(white), colourTexture: nil)
        for colour in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0)] {
            var data = MeshData()
            data.positions = [SIMD3(-1, -1, 0), SIMD3(1, -1, 0), SIMD3(1, 1, 0), SIMD3(-1, 1, 0)]
            data.normals = Array(repeating: SIMD3(0, 0, 1), count: 4)
            data.uvs = Array(repeating: .zero, count: 4)
            data.colours = Array(repeating: colour, count: 4)
            data.indices = [0, 1, 2, 0, 2, 3]
            data.parts = [.init(indexStart: 0, indexCount: 6, materialIndex: 0)]
            data.boundsMin = SIMD3(-1, -1, 0)
            data.boundsMax = SIMD3(1, 1, 0)
            let mesh = try RealityMesh.resource(for: data)
            // The same square with a stock material, to show the scene itself draws.
            let control = try await Self.middlePixel(of: ModelEntity(mesh: mesh, materials: [SimpleMaterial(color: .white, isMetallic: false)]), device: device)
            #expect(control[3] == 255 && control[0] > 60, "stock material drew as \(control)")
            let pixel = try await Self.middlePixel(of: ModelEntity(mesh: mesh, materials: [material]), device: device)
            let lit = colour.x > 0 ? Int(pixel[0]) : Int(pixel[1])
            let other = colour.x > 0 ? Int(pixel[1]) : Int(pixel[0])
            let drawn = lit > 60 && lit > other * 3 && lit > Int(pixel[2]) * 3
            if #available(macOS 26.0, *) {
                // On the macOS 26 CI runner (a virtual GPU) no shader graph material draws
                // anything off screen, the lightmap graph included, however long it is given;
                // macOS 15 draws them and so does the phone. This fails once that changes.
                withKnownIssue("shader graphs draw nothing in RealityRenderer on the macOS 26 runner") {
                    #expect(drawn, "vertex colour \(colour) drew as \(pixel)")
                }
            } else {
                #expect(drawn, "vertex colour \(colour) drew as \(pixel)")
            }
        }
    }

    static func middlePixel(of square: ModelEntity, device: MTLDevice) async throws -> [UInt8] {
        do {

            let renderer = try RealityRenderer()
            let root = Entity()
            root.addChild(square)
            let sun = DirectionalLight()
            sun.light.intensity = 2000
            sun.look(at: .zero, from: SIMD3(0, 0, 5), relativeTo: nil)
            root.addChild(sun)
            let camera = PerspectiveCamera()
            camera.look(at: .zero, from: SIMD3(0, 0, 3), relativeTo: nil)
            root.addChild(camera)
            renderer.entities.append(root)
            renderer.activeCamera = camera

            let size = 32
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            // A few frames, in case the material isn't ready for the first.
            var pixel = [UInt8](repeating: 0, count: 4)
            for frame in 0..<12 {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                    do {
                        try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                    } catch {
                        done.resume(throwing: error)
                    }
                }
                texture.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(size / 2, size / 2, 1, 1), mipmapLevel: 0)
                if frame >= 3, pixel[3] == 255 { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            return pixel
        }
    }
    #endif
}
#endif
