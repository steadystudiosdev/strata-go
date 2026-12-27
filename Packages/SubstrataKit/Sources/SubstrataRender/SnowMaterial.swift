#if canImport(RealityKit)
import CoreGraphics
import Foundation
import RealityKit
import simd

/// The materials for objects that snow lies on (`SnowCover`): two shader graphs
/// (`Materials/Snow.usda`) that draw a part as RealityKit's own lit material would, with snow
/// over whatever faces up. The ground, lightmapped and vertex coloured objects have the snow in
/// their own graphs, switched on with `SnowAmount`.
@MainActor
public struct SnowMaterial {
    public enum LoadError: Error, CustomStringConvertible {
        case missingFile, noPicture

        public var description: String {
            switch self {
            case .missingFile: "snow material: Snow.usda is missing from the bundle"
            case .noPicture: "snow material: the snow picture could not be made"
            }
        }
    }

    public static let file = "Snow.usda"
    static let pictureSize = 512

    private let opaque: ShaderGraphMaterial
    private let cutOut: ShaderGraphMaterial

    /// The materials with the snow lit from `towardsSun` (in the scene, Y up).
    public static func load(towardsSun: SIMD3<Float>) async throws -> SnowMaterial {
        guard Bundle.module.url(forResource: "Snow", withExtension: "usda") != nil else { throw LoadError.missingFile }
        let picture = try await Self.picture(towardsSun: towardsSun)
        var opaque = try await ShaderGraphMaterial(named: "/Root/SnowOpaque", from: file, in: Bundle.module)
        var cutOut = try await ShaderGraphMaterial(named: "/Root/SnowCutOut", from: file, in: Bundle.module)
        try opaque.setParameter(name: "SnowTexture", value: .textureResource(picture))
        try cutOut.setParameter(name: "SnowTexture", value: .textureResource(picture))
        return SnowMaterial(opaque: opaque, cutOut: cutOut)
    }

    /// Whether a part takes snow. As upstream: not glass (its transparent shader has none),
    /// holograms or decals.
    public static func supports(_ style: MaterialStyle) -> Bool {
        !style.hologram && !style.isTransparent && !style.decal
    }

    /// Whether these graphs can stand in for RealityKit's own material. A glowing part keeps
    /// that, without snow: signs are the one thing whose look was tuned to it.
    public static func replacesPlain(_ style: MaterialStyle) -> Bool {
        supports(style) && style.emission == .zero
    }

    /// One part's material, with its colour and picture.
    public func make(style: MaterialStyle, colourTexture: TextureResource?) throws -> ShaderGraphMaterial {
        let cuts = colourTexture != nil && style.colourTextureHasAlpha && RealityMesh.RenderDebug.cutouts
        var m = cuts ? cutOut : opaque
        try m.setParameter(name: "BaseColorTexture", value: .textureResource(colourTexture ?? LightmapMaterial.white()))
        try m.setParameter(name: "Tint", value: .color(RealityMesh.color(style.colour)))
        try m.setParameter(name: "TextureScale", value: .simd2Float(style.textureScale))
        try m.setParameter(name: "Roughness", value: .float(style.roughness))
        try m.setParameter(name: "Metallic", value: .float(style.metallic))
        if cuts { try m.setParameter(name: "OpacityThreshold", value: .float(RealityMesh.cutOutThreshold(style) ?? 0)) }
        if style.doubleSided { m.faceCulling = .none }
        return m
    }

    /// The last snow picture made, which objects and ground share.
    private static var made: (sun: SIMD3<Float>, texture: TextureResource)?

    /// The snow picture (`SnowCover.picture`), worked out off the main actor.
    static func picture(towardsSun: SIMD3<Float>) async throws -> TextureResource {
        if let made, made.sun == towardsSun { return made.texture }
        let size = pictureSize
        let grey = await Task.detached(priority: .userInitiated) { SnowCover.picture(size: size, towardsSun: towardsSun) }.value
        // Someone else may have made it meanwhile.
        if let made, made.sun == towardsSun { return made.texture }
        let texture = try Self.texture(grey: grey, size: size)
        made = (towardsSun, texture)
        return texture
    }

    /// Not async, so that every platform picks the same `generate`.
    private static func texture(grey: [UInt8], size: Int) throws -> TextureResource {
        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        for (i, g) in grey.enumerated() {
            rgba[i * 4] = g
            rgba[i * 4 + 1] = g
            rgba[i * 4 + 2] = g
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw LoadError.noPicture }
        return try TextureResource.generate(from: image, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
    }
}
#endif
