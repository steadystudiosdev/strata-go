#if canImport(RealityKit)
import Foundation
import Metal
import RealityKit
import SubstrataAssets

/// Turns a transcoded `GPUTexture` into a RealityKit texture with `LowLevelTexture`, copying
/// each mip level in with a blit. ASTC 4x4 is what Apple GPUs sample directly; RGBA8 is the
/// fallback.
@MainActor
public enum RealityTexture {
    public enum UploadError: Error, CustomStringConvertible {
        case noMetal
        case unsupported(GPUTexture.Format)

        public var description: String {
            switch self {
            case .noMetal: "texture: no Metal device"
            case .unsupported(let f): "texture: unsupported format \(f)"
            }
        }
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()

    /// Whether the GPU reads BC textures, which servers bake KTX lightmaps as (BC6H). Upstream
    /// skips KTX lightmaps on GPUs without it.
    public static var supportsBC: Bool { device?.supportsBCTextureCompression ?? false }

    static func pixelFormat(_ format: GPUTexture.Format, srgb: Bool) -> MTLPixelFormat? {
        switch format {
        case .astc4x4RGBA: srgb ? .astc_4x4_srgb : .astc_4x4_ldr
        case .rgba8: srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        case .etc1RGB: srgb ? .etc2_rgb8_srgb : .etc2_rgb8
        case .etc2RGBA: srgb ? .eac_rgba8_srgb : .eac_rgba8
        case .rgba16Float: .rgba16Float
        case .bc6hRGBUFloat: supportsBC ? .bc6H_rgbuFloat : nil
        default: nil
        }
    }

    /// The texture for the first image of `texture`. `srgb` is true for colour, false for data
    /// (normal, roughness and metallic maps, and lightmaps).
    ///
    /// A colour texture with alpha also gets a twin that reads its alpha in every channel
    /// (`opacity(of:)`), for cut-outs: RealityKit reads an opacity texture's RED channel, so
    /// handing it the colour texture cut away everything whose red was under the threshold
    /// (green leaves, a mint statue, red brick after the sRGB curve). The city north of
    /// parcel 968 lost its buildings, trees, benches and statue that way.
    public static func resource(for texture: GPUTexture, srgb: Bool) throws -> TextureResource {
        let colour = try upload(texture, srgb: srgb, swizzle: nil)
        if srgb, texture.hasAlpha, texture.format != .etc1RGB {
            let alpha = MTLTextureSwizzleChannels(red: .alpha, green: .alpha, blue: .alpha, alpha: .alpha)
            if let opacity = try? upload(texture, srgb: false, swizzle: alpha) {
                opacityTwins.setObject(opacity, forKey: colour)
            }
        }
        return colour
    }

    /// The alpha-in-every-channel twin of a colour texture made by `resource(for:srgb:)`, if
    /// it has alpha. Use it as the opacity texture of a cut-out or see-through material.
    public static func opacity(of colour: TextureResource) -> TextureResource? {
        opacityTwins.object(forKey: colour)
    }

    /// Lets go of a colour texture's opacity twin, when the colour texture is let go.
    public static func forgetOpacity(of colour: TextureResource) {
        opacityTwins.removeObject(forKey: colour)
    }

    /// Bytes an opacity twin of `texture` takes, to count with the texture's own.
    public static func opacityBytes(of texture: GPUTexture, srgb: Bool) -> Int {
        srgb && texture.hasAlpha && texture.format != .etc1RGB ? texture.data.count : 0
    }

    private static let opacityTwins = NSMapTable<TextureResource, TextureResource>.weakToStrongObjects()

    private static func upload(_ texture: GPUTexture, srgb: Bool, swizzle: MTLTextureSwizzleChannels?) throws -> TextureResource {
        guard let device, let queue else { throw UploadError.noMetal }
        guard let pixelFormat = pixelFormat(texture.format, srgb: srgb) else { throw UploadError.unsupported(texture.format) }
        let blockSize = texture.format == .rgba8 || texture.format == .rgba16Float ? 1 : 4

        var descriptor = LowLevelTexture.Descriptor()
        descriptor.textureType = .type2D
        descriptor.pixelFormat = pixelFormat
        descriptor.width = texture.width
        descriptor.height = texture.height
        descriptor.depth = 1
        descriptor.mipmapLevelCount = texture.levels.count
        descriptor.arrayLength = 1
        descriptor.textureUsage = [.shaderRead]
        if let swizzle { descriptor.swizzle = swizzle }
        let low = try LowLevelTexture(descriptor: descriptor)

        let bytes = texture.data
        guard let buffer = bytes.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let commands = queue.makeCommandBuffer() else { throw UploadError.noMetal }
        let target = low.replace(using: commands)
        guard let blit = commands.makeBlitCommandEncoder() else { throw UploadError.noMetal }
        for (i, level) in texture.levels.enumerated() {
            let w = max(1, texture.width >> i), h = max(1, texture.height >> i)
            let blocksWide = (w + blockSize - 1) / blockSize, blocksHigh = (h + blockSize - 1) / blockSize
            let rowBytes = blocksWide * texture.format.bytesPerBlock
            // One image per frame and array slice: take the first.
            blit.copy(from: buffer, sourceOffset: level.offset, sourceBytesPerRow: rowBytes,
                      sourceBytesPerImage: rowBytes * blocksHigh, sourceSize: MTLSize(width: w, height: h, depth: 1),
                      to: target, destinationSlice: 0, destinationLevel: i, destinationOrigin: MTLOrigin())
        }
        blit.endEncoding()
        commands.commit()
        return try TextureResource(from: low)
    }

    /// Repeat in both directions, trilinear, as upstream's textures are.
    static let sampler: MaterialParameters.Texture.Sampler = {
        let d = MTLSamplerDescriptor()
        d.sAddressMode = .repeat
        d.tAddressMode = .repeat
        d.minFilter = .linear
        d.magFilter = .linear
        d.mipFilter = .linear
        d.maxAnisotropy = 4
        return MaterialParameters.Texture.Sampler(d)
    }()
}
#endif
