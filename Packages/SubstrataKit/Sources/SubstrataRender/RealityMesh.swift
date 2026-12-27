#if canImport(RealityKit)
import Metal
import RealityKit
import simd

#if canImport(UIKit)
import UIKit
typealias PlatformColor = UIColor
#elseif canImport(AppKit)
import AppKit
typealias PlatformColor = NSColor
#endif

/// Turns `MeshData` into a RealityKit mesh with `LowLevelMesh`, and `MaterialStyle` into a
/// RealityKit material.
@MainActor
public enum RealityMesh {
    /// Position (float3), normal (float3), uv0 (float2), packed; then colour (float4) for
    /// meshes with vertex colours; then uv1 (float2) for meshes with lightmap coordinates.
    nonisolated static func vertexStride(coloured: Bool, lightmapped: Bool) -> Int {
        32 + (coloured ? 16 : 0) + (lightmapped ? 8 : 0)
    }

    /// Upstream's `fastApproxNonLinearSRGBToLinearSRGB`, which its shader applies to vertex
    /// colours before multiplying them into the surface colour.
    nonisolated static func linearVertexColour(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let c = simd_clamp(c, .zero, .one)
        let c2 = c * c
        return c * c2 * 0.305306011 + c2 * 0.682171111 + c * 0.012522878
    }

    /// The vertices interleaved as `resource` lays them out. Pure work on arrays, so loaders
    /// run it off the main actor and hand the result to `resource(for:packedVertices:)`.
    public nonisolated static func packVertices(_ mesh: MeshData) -> [Float] {
        let lightmapUVs = mesh.lightmapUVs, colours = mesh.colours
        let floatsPerVertex = vertexStride(coloured: colours != nil, lightmapped: lightmapUVs != nil) / 4
        var floats = [Float](repeating: 0, count: mesh.vertexCount * floatsPerVertex)
        floats.withUnsafeMutableBufferPointer { floats in
            for i in 0..<mesh.vertexCount {
                let p = mesh.positions[i], n = mesh.normals[i], t = mesh.uvs[i]
                var o = i * floatsPerVertex
                floats[o] = p.x; floats[o + 1] = p.y; floats[o + 2] = p.z
                floats[o + 3] = n.x; floats[o + 4] = n.y; floats[o + 5] = n.z
                // As stored: the material's texture transform orients them (see MaterialStyle).
                floats[o + 6] = t.x; floats[o + 7] = t.y
                o += 8
                if let colours {
                    let c = mesh.coloursAreLinear ? colours[i] : linearVertexColour(colours[i])
                    floats[o] = c.x; floats[o + 1] = c.y; floats[o + 2] = c.z; floats[o + 3] = 1
                    o += 4
                }
                if let lightmapUVs {
                    // As stored too: the lightmap shader flips v as upstream's does.
                    floats[o] = lightmapUVs[i].x; floats[o + 1] = lightmapUVs[i].y
                }
            }
        }
        return floats
    }

    public static func resource(for mesh: MeshData) throws -> MeshResource {
        try resource(for: mesh, packedVertices: packVertices(mesh))
    }

    /// `packedVertices` from `packVertices(mesh)`: this only copies buffers, so it is quick on
    /// the main actor.
    public static func resource(for mesh: MeshData, packedVertices: [Float]) throws -> MeshResource {
        try MeshResource(from: lowLevelMesh(for: mesh, packedVertices: packedVertices))
    }

    /// The mesh as a `LowLevelMesh`, whose parts can be changed afterwards (as the chunk
    /// groups do to leave out near squares).
    public static func lowLevelMesh(for mesh: MeshData, packedVertices: [Float]) throws -> LowLevelMesh {
        let lightmapUVs = mesh.lightmapUVs
        let coloured = mesh.colours != nil
        let stride = vertexStride(coloured: coloured, lightmapped: lightmapUVs != nil)
        precondition(packedVertices.count == mesh.vertexCount * stride / 4, "vertices not packed for this mesh")
        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexAttributes = [
            LowLevelMesh.Attribute(semantic: .position, format: .float3, offset: 0),
            LowLevelMesh.Attribute(semantic: .normal, format: .float3, offset: 12),
            LowLevelMesh.Attribute(semantic: .uv0, format: .float2, offset: 24),
        ]
        if coloured {
            descriptor.vertexAttributes.append(LowLevelMesh.Attribute(semantic: .color, format: .float4, offset: 32))
        }
        if lightmapUVs != nil {
            descriptor.vertexAttributes.append(LowLevelMesh.Attribute(semantic: .uv1, format: .float2, offset: coloured ? 48 : 32))
        }
        descriptor.vertexLayouts = [LowLevelMesh.Layout(bufferIndex: 0, bufferStride: stride)]
        descriptor.vertexCapacity = mesh.vertexCount
        descriptor.indexCapacity = mesh.indices.count
        descriptor.indexType = .uint32
        let low = try LowLevelMesh(descriptor: descriptor)

        low.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            packedVertices.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        low.withUnsafeMutableIndices { raw in
            mesh.indices.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let bounds = BoundingBox(min: mesh.boundsMin, max: mesh.boundsMax)
        low.parts.replaceAll(mesh.parts.map { part in
            LowLevelMesh.Part(indexOffset: part.indexStart * 4, indexCount: part.indexCount,
                              topology: .triangle, materialIndex: part.materialIndex, bounds: bounds)
        })
        return low
    }

    /// No lighting at all: the surface's colour and picture as they are (`-SubstrataFlat YES`).
    /// `light` makes the colour that many times brighter (`BakedLight`), and `cutOuts` cuts a
    /// picture with alpha out below a half.
    public static func unlitMaterial(for style: MaterialStyle, colourTexture: TextureResource? = nil,
                                     textureScale: SIMD2<Float> = SIMD2(1, -1), light: Float = 1,
                                     cutOuts: Bool? = nil) -> any RealityKit.Material {
        let cutOuts = cutOuts ?? RenderDebug.flatCutouts
        // The colour is given as sRGB and the light is a linear amount, so the light goes in
        // through the sRGB curve. Above 1 it is an extended range colour.
        let tint = color(style.colour * (light == 1 ? 1 : pow(max(light, 0), 1 / 2.2)))
        var m = UnlitMaterial(color: tint)
        if let colourTexture {
            m.color = .init(tint: tint, texture: .init(colourTexture, sampler: RenderDebug.sampler))
            m.textureCoordinateTransform = .init(offset: .zero, scale: textureScale, rotation: 0)
        }
        if let colourTexture, style.colourTextureHasAlpha, cutOuts {
            m.blending = .transparent(opacity: .init(scale: style.opacity, texture: .init(opacityTexture(colourTexture), sampler: RenderDebug.sampler)))
            // See-through surfaces blend; only solid ones are cut out (`cutOutThreshold`).
            if let threshold = cutOutThreshold(style) { m.opacityThreshold = threshold }
        }
        if style.doubleSided { m.faceCulling = .none }
        return m
    }

    /// The material for `style`, with its colour texture if it has one. `textureScale` is the
    /// diagonal of the material's texture matrix.
    public static func material(for style: MaterialStyle, colourTexture: TextureResource? = nil,
                                textureScale: SIMD2<Float> = SIMD2(1, -1)) -> any RealityKit.Material {
        if style.hologram {
            var m = UnlitMaterial(color: color(style.emission == .zero ? style.colour : style.emission))
            m.blending = .transparent(opacity: .init(floatLiteral: style.opacity))
            return m
        }
        if RenderDebug.flat {
            return unlitMaterial(for: style, colourTexture: colourTexture, textureScale: textureScale)
        }
        // Each property set makes RealityKit work the shader out again, about a third of a
        // millisecond on a phone: setting the colour and the roughness of each new material
        // was a fifth of the main thread while flying, the roughness half of that. The
        // world uses few roughness and metal values, so a material starts as a copy of one
        // that has them already, and only its colour is set.
        let roughness = RenderDebug.gloss ? style.roughness : 1
        var m = RenderDebug.materialStarts ? start(roughness: roughness, metallic: style.metallic) : PhysicallyBasedMaterial()
        if let colourTexture {
            let texture = MaterialParameters.Texture(colourTexture, sampler: RenderDebug.sampler)
            m.baseColor = .init(tint: color(style.colour), texture: texture)
            m.textureCoordinateTransform = .init(offset: .zero, scale: textureScale, rotation: 0)
            if style.colourTextureHasAlpha, RenderDebug.cutouts {
                // Cut-outs such as leaves and fences: alpha-tested, as upstream does. A
                // see-through surface whose picture has alpha (glass) blends instead.
                m.blending = .transparent(opacity: .init(scale: style.opacity,
                                                         texture: .init(opacityTexture(colourTexture), sampler: RenderDebug.sampler)))
                if let threshold = cutOutThreshold(style) { m.opacityThreshold = threshold }
            }
        } else {
            m.baseColor = .init(tint: color(style.colour))
        }
        if !RenderDebug.materialStarts {
            m.roughness = .init(floatLiteral: roughness)
            // One that would only repeat the default is left alone: a new material is not metallic.
            if style.metallic != 0 { m.metallic = .init(floatLiteral: style.metallic) }
        }
        if style.emission != .zero, RenderDebug.emission {
            if style.emissionTextureURL.isEmpty {
                m.emissiveColor = .init(color: color(style.emission))
                m.emissiveIntensity = style.emissionStrength * RenderDebug.emissionGain
            } else if let colourTexture, style.emissionTextureURL == style.colourTextureURL {
                // Upstream multiplies the emission colour by the emission texture, so a sign
                // glows with its picture. Usually that is the colour texture again.
                // RealityKit does not multiply the two: given a white colour and a texture
                // it glows flat white, and the picture only shows when the texture is given
                // alone (EmissionTextureTests). So the texture goes in alone. That is exact
                // for a white emission colour, the usual case; a tinted one loses its tint.
                m.emissiveColor = .init(texture: .init(colourTexture, sampler: RenderDebug.sampler))
                m.emissiveIntensity = style.emissionStrength * RenderDebug.emissionGain
            }
            // Otherwise the emission texture is not here (still loading, or a separate
            // image, which is not loaded yet): no glow is closer to upstream than a flat
            // one, which washes the surface out.
        }
        if style.isTransparent && !(colourTexture != nil && style.colourTextureHasAlpha) && RenderDebug.blend {
            m.blending = .transparent(opacity: .init(floatLiteral: style.opacity))
        }
        if style.doubleSided {
            m.faceCulling = .none
        }
        return m
    }

    /// What a material with `colour` as its picture reads its opacity from: the picture's
    /// alpha twin (`RealityTexture.opacity(of:)`), since RealityKit takes opacity from the red
    /// channel. The picture itself when it has no twin, as before.
    static func opacityTexture(_ colour: TextureResource) -> TextureResource {
        RealityTexture.opacity(of: colour) ?? colour
    }

    /// The alpha below which a part whose picture has alpha is cut away: a half for solid
    /// surfaces (leaves, fences), and none for see-through ones. RealityKit compares the
    /// threshold with the picture's alpha times the opacity, and draws what passes solid, so a
    /// glass skin with opacity 0.52 was drawn solid where its compressed alpha stayed above
    /// 0.96 and vanished elsewhere, and any below a half vanished whole: the city north of
    /// parcel 968 lost its buildings' glass and showed their dark insides. Upstream blends
    /// transparent materials and alpha-tests only opaque ones.
    public static func cutOutThreshold(_ style: MaterialStyle) -> Float? {
        style.isTransparent ? nil : 0.5
    }

    /// Materials with only their roughness and metal set, to copy (`material`).
    private static var starts: [SIMD2<Float>: PhysicallyBasedMaterial] = [:]

    static func start(roughness: Float, metallic: Float) -> PhysicallyBasedMaterial {
        let key = SIMD2(roughness, metallic)
        if let made = starts[key] { return made }
        var m = PhysicallyBasedMaterial()
        m.roughness = .init(floatLiteral: roughness)
        if metallic != 0 { m.metallic = .init(floatLiteral: metallic) }
        // Odd values (every object its own) must not pile up for good.
        if starts.count >= 512 { starts.removeAll(keepingCapacity: true) }
        starts[key] = m
        return m
    }

    /// Launch arguments that take one part of a material's look away, to find on a device
    /// which part is responsible for something: `-SubstrataEmission NO` (no glow),
    /// `-SubstrataGloss NO` (every surface fully rough, so nothing mirrors the sky) and
    /// `-SubstrataMips NO` (textures are always read at full size). `-SubstrataEmissionGain`
    /// sets how strong a glow is.
    ///
    /// For finding what a hot phone spends on each pixel of the objects: `-SubstrataCutouts NO`
    /// (leaves, fences and grass are drawn solid, not cut out by their picture's alpha),
    /// `-SubstrataBlend NO` (see-through surfaces are drawn solid) and `-SubstrataFlat YES`
    /// (every object unlit, in its plain colour and picture: no lighting, shadows received,
    /// reflections, lightmaps or vertex colours).
    @MainActor enum RenderDebug {
        static let emission = flag("SubstrataEmission")
        static let gloss = flag("SubstrataGloss")
        static let mips = flag("SubstrataMips")
        static let cutouts = flag("SubstrataCutouts")
        static let blend = flag("SubstrataBlend")
        static let flat = UserDefaults.standard.bool(forKey: "SubstrataFlat")
        /// With `-SubstrataFlat YES`: `-SubstrataFlatCutouts YES` keeps the cut-outs.
        static let flatCutouts = UserDefaults.standard.bool(forKey: "SubstrataFlatCutouts")
        /// `-SubstrataGraphs NO`: no shader graph materials on objects (`WorldRenderer.makeMaterial`).
        static let graphs = flag("SubstrataGraphs")
        /// `-SubstrataMaterialSpread NO`: an arriving object gets all its parts' materials at
        /// once, as before big models were filled in over frames. `-SubstrataSelectLive NO`: the
        /// choice of objects is applied from the copy taken when it began, not the objects as
        /// they are when it is applied. Both to check on a device that those two changes
        /// alter nothing but timing.
        static let materialSpread = flag("SubstrataMaterialSpread")
        /// `-SubstrataKeepPictures NO`: a new level of detail lets the old one's pictures go
        /// before asking for its own, as it did before, to compare.
        static let keepPictures = flag("SubstrataKeepPictures")
        /// `-SubstrataMaterialStarts NO`: every new material has its roughness and metal set
        /// on it, as before, instead of starting as a copy of one that has them.
        static let materialStarts = flag("SubstrataMaterialStarts")
        static let selectLive = flag("SubstrataSelectLive")
        /// What upstream's emission strength is multiplied by to give RealityKit's emissive
        /// intensity, `-SubstrataEmissionGain` to try others. Measured on the McDonald's sign
        /// (5000 nits, strength 0.0685) with the sun at 4000 lux and ground bounce 2: desktop
        /// draws its arches sRGB 178, 159, 8 and its red 133, 19, 28; the phone at 5 drew
        /// 180, 156, 38 and 136, 36, 42. At 3.3 with bounce 1 it drew 148, 128, 28 and
        /// 109, 27, 33.
        static let emissionGain: Float = {
            let d = UserDefaults.standard
            return d.object(forKey: "SubstrataEmissionGain") == nil ? 5 : min(max(d.float(forKey: "SubstrataEmissionGain"), 0), 100)
        }()

        static let sampler: MaterialParameters.Texture.Sampler = {
            if mips { return RealityTexture.sampler }
            let d = MTLSamplerDescriptor()
            d.sAddressMode = .repeat
            d.tAddressMode = .repeat
            d.minFilter = .linear
            d.magFilter = .linear
            d.mipFilter = .notMipmapped
            return MaterialParameters.Texture.Sampler(d)
        }()

        private static func flag(_ key: String) -> Bool {
            UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
        }
    }

    static func color(_ c: SIMD3<Float>) -> PlatformColor {
        PlatformColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }
}
#endif
