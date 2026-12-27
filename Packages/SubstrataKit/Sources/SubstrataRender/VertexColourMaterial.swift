#if canImport(RealityKit)
import Foundation
import RealityKit
import simd

/// The material for meshes with vertex colours: a shader graph (`Materials/VertexColour.usda`)
/// that multiplies the surface colour by the vertex colour, as upstream's shader does.
/// RealityKit's own materials ignore vertex colours, so such models came out in their plain
/// material colour, often white.
@MainActor
public enum VertexColourMaterial {
    public enum LoadError: Error, CustomStringConvertible {
        case missingFile

        public var description: String { "vertex colour material: VertexColour.usda is missing from the bundle" }
    }

    public static let file = "VertexColour.usda"
    public static let materialPath = "/Root/VertexColoured"

    /// The material as authored, to copy for each look.
    public static func loadTemplate() async throws -> ShaderGraphMaterial {
        guard Bundle.module.url(forResource: "VertexColour", withExtension: "usda") != nil else { throw LoadError.missingFile }
        return try await ShaderGraphMaterial(named: materialPath, from: file, in: Bundle.module)
    }

    /// Whether a material on a mesh with vertex colours is drawn with them. On trees and the
    /// like the "colours" say how the wind bends the mesh. Transparent and hologram materials
    /// keep RealityKit's own, as for lightmaps.
    public static func supports(_ style: MaterialStyle) -> Bool {
        !style.vertexColoursAreWind && LightmapMaterial.supports(style)
    }

    /// One part's material: `template` from `loadTemplate()`, with the part's colour and texture.
    /// `snow` lays snow on what faces up (`SnowCover`).
    public static func make(template: ShaderGraphMaterial, style: MaterialStyle,
                            colourTexture: TextureResource?, snow: Bool = false) throws -> ShaderGraphMaterial {
        var m = template
        try m.setParameter(name: "BaseColorTexture", value: .textureResource(colourTexture ?? LightmapMaterial.white()))
        try m.setParameter(name: "Tint", value: .color(RealityMesh.color(style.colour)))
        try m.setParameter(name: "TextureScale", value: .simd2Float(style.textureScale))
        try m.setParameter(name: "Emission", value: .color(RealityMesh.color(simd_min(style.emission * style.emissionStrength, SIMD3(repeating: 1)))))
        try m.setParameter(name: "Roughness", value: .float(style.roughness))
        try m.setParameter(name: "Metallic", value: .float(style.metallic))
        try m.setParameter(name: "OpacityScale", value: .float(style.opacity))
        // Solid parts whose picture has alpha are cut out; see-through ones are not (`RealityMesh.cutOutThreshold`).
        let threshold = colourTexture != nil && style.colourTextureHasAlpha ? RealityMesh.cutOutThreshold(style) : nil
        try m.setParameter(name: "OpacityThreshold", value: .float(threshold ?? 0))
        if snow { try m.setParameter(name: "SnowAmount", value: .float(1)) }
        if style.doubleSided { m.faceCulling = .none }
        return m
    }
}
#endif
