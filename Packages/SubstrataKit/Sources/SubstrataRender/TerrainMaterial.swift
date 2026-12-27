#if canImport(RealityKit)
import Foundation
import RealityKit
import simd

/// The material for the ground: a shader graph (`Materials/Terrain.usda`) that mixes the
/// world's sediment, vegetation and beach sand textures by the weights `TerrainMesh` puts in
/// the vertex colours.
@MainActor
public enum TerrainMaterial {
    public enum LoadError: Error, CustomStringConvertible {
        case missingFile

        public var description: String { "terrain material: Terrain.usda is missing from the bundle" }
    }

    public static let file = "Terrain.usda"
    public static let materialPath = "/Root/Terrain"

    /// Upstream's `SAND_TEX_MULTIPLIER`: it brightens the sand texture "to look like white sand".
    public static let sandScale: Float = 2.3

    public static func loadTemplate() async throws -> ShaderGraphMaterial {
        guard Bundle.module.url(forResource: "Terrain", withExtension: "usda") != nil else { throw LoadError.missingFile }
        return try await ShaderGraphMaterial(named: materialPath, from: file, in: Bundle.module)
    }

    /// `template` from `loadTemplate()`, with the world's textures. A missing texture is white.
    /// No snow lies on it until `setSnow`.
    public static func make(template: ShaderGraphMaterial, sediment: TextureResource?, vegetation: TextureResource?,
                            sand: TextureResource?) throws -> ShaderGraphMaterial {
        var m = template
        try m.setParameter(name: "SedimentTexture", value: .textureResource(sediment ?? LightmapMaterial.white()))
        try m.setParameter(name: "VegetationTexture", value: .textureResource(vegetation ?? LightmapMaterial.white()))
        try m.setParameter(name: "SandTexture", value: .textureResource(sand ?? LightmapMaterial.white()))
        // White sand stays white: the multiplier is for the texture.
        try m.setParameter(name: "SandScale", value: .float(sand == nil ? 1 : sandScale))
        try setSnow(nil, on: &m)
        return m
    }

    /// Covers the ground in snow, given the snow picture (`SnowMaterial.picture`); nil clears it.
    static func setSnow(_ picture: TextureResource?, on m: inout ShaderGraphMaterial) throws {
        try m.setParameter(name: "SnowTexture", value: .textureResource(picture ?? LightmapMaterial.white()))
        try m.setParameter(name: "SnowAmount", value: .float(picture == nil ? 0 : 1))
    }
}
#endif
