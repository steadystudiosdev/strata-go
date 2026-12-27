#if canImport(RealityKit)
import CoreGraphics
import Foundation
import RealityKit
import simd

/// The material for lightmapped objects: a shader graph (`Materials/Lightmap.usda`) on
/// RealityKit's lit PBR surface, so the sun still lights and shadows the object, with the
/// lightmap as the sky's light in place of image-based ambient light.
///
/// A CustomMaterial surface shader did this first, but on device any CustomMaterial, lit or
/// unlit, failed to build its pipeline ("Texture count [34] exceeds limit [31]"). Shader
/// graphs build only what the graph uses, and also work on visionOS.
@MainActor
public enum LightmapMaterial {
    public enum LoadError: Error, CustomStringConvertible {
        case missingFile

        public var description: String { "lightmap material: Lightmap.usda is missing from the bundle" }
    }

    public static let file = "Lightmap.usda"
    public static let materialPath = "/Root/Lightmapped"

    /// The material as authored, to copy for each object.
    public static func loadTemplate() async throws -> ShaderGraphMaterial {
        guard Bundle.module.url(forResource: "Lightmap", withExtension: "usda") != nil else { throw LoadError.missingFile }
        return try await ShaderGraphMaterial(named: materialPath, from: file, in: Bundle.module)
    }

    /// Whether a material can be drawn lightmapped. Transparent ones keep RealityKit's own
    /// material, which blends; hologram ones have no lighting to replace.
    public static func supports(_ style: MaterialStyle) -> Bool {
        !style.hologram && !(style.isTransparent && !style.colourTextureHasAlpha)
    }

    /// One part's material: `template` from `loadTemplate()`, with the part's colour, textures
    /// and the lightmap. `brightness` scales the lightmap (upstream: 1/π). `snow` lays snow on
    /// what faces up (`SnowCover`).
    public static func make(template: ShaderGraphMaterial, style: MaterialStyle, colourTexture: TextureResource?,
                            lightmap: TextureResource, brightness: Float, snow: Bool = false) throws -> ShaderGraphMaterial {
        var m = template
        try m.setParameter(name: "BaseColorTexture", value: .textureResource(colourTexture ?? white()))
        try m.setParameter(name: "Tint", value: .color(RealityMesh.color(style.colour)))
        try m.setParameter(name: "TextureScale", value: .simd2Float(style.textureScale))
        try m.setParameter(name: "LightmapTexture", value: .textureResource(lightmap))
        try m.setParameter(name: "LightmapScale", value: .float(brightness))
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

    private static var whiteTexture: TextureResource?

    /// A 1×1 white texture, for parts without a colour texture.
    static func white() throws -> TextureResource {
        if let whiteTexture { return whiteTexture }
        let pixel: [UInt8] = [255, 255, 255, 255]
        guard let provider = CGDataProvider(data: Data(pixel) as CFData),
              let image = CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                                                           | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw LoadError.missingFile }
        let texture = try TextureResource.generate(from: image, options: .init(semantic: .color))
        whiteTexture = texture
        return texture
    }
}
#endif
