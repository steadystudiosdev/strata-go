#if canImport(RealityKit)
import CoreGraphics
import Foundation
import OSLog
import RealityKit
import simd

/// The sky you see: a dome around the world with `CloudSky`'s picture on its inside. Until
/// the picture is painted it shows a plain sky colour.
@MainActor
public final class SkyDome {
    public let entity: ModelEntity
    /// True once the clouds are on the dome.
    public private(set) var hasClouds = false
    /// Called with the sky as an environment, for water to mirror, once it is painted.
    public var onPainted: ((EnvironmentResource) -> Void)?
    private var painting: Task<Void, Never>?
    private static let log = Logger(subsystem: "SubstrataKit", category: "sky")

    /// The picture's size. Half a megapixel covers the sky at about six pixels a degree.
    public nonisolated static let imageWidth = 2048
    public nonisolated static let imageHeight = 512

    public init(radius: Float) throws {
        var plain = UnlitMaterial(color: RealityMesh.color(CloudSky.zenith * 0.4 + CloudSky.horizon * 0.6))
        plain.faceCulling = .none
        entity = ModelEntity(mesh: try RealityMesh.resource(for: CloudSky.dome(radius: radius)), materials: [plain])
        entity.orientation = SceneSpace.zUpToYUp
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    /// Paints the clouds for a sun in the direction `towardsSun` (Substrata, Z up), off the
    /// main thread, then shows them.
    public func paint(towardsSun: SIMD3<Float>, width: Int = SkyDome.imageWidth, height: Int = SkyDome.imageHeight) {
        painting?.cancel()
        painting = Task { [weak self] in
            let painted = await Task.detached(priority: .utility) {
                let noise = CloudSky.Noise()
                return Painted(dome: CloudSky.image(width: width, height: height, towardsSun: towardsSun, noise: noise),
                               environment: CloudSky.environmentImage(height: height, towardsSun: towardsSun, noise: noise))
            }.value
            guard !Task.isCancelled, let self else { return }
            do {
                try self.show(pixels: painted.dome, width: width, height: height)
                let environment = try Self.environment(pixels: painted.environment, width: height * 2, height: height)
                self.onPainted?(environment)
            } catch {
                Self.log.error("sky picture: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Puts a picture laid out as `CloudSky.image` on the dome.
    public func show(pixels: [UInt8], width: Int, height: Int) throws {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw PictureError.notAnImage }
        let texture = try TextureResource.generate(from: image, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
        // Without tone mapping, so the sky shows in the picture's own colours. With it, white
        // drew as 170 on CI and the phone's sky came out about a tenth darker and greyer.
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(texture))
        material.faceCulling = .none
        entity.model?.materials = [material]
        hasClouds = true
    }

    private struct Painted: Sendable {
        let dome: [UInt8]
        let environment: [UInt8]
    }

    /// An environment from RGBA pixels laid out as `CloudSky.environmentImage`.
    public static func environment(pixels: [UInt8], width: Int, height: Int) throws -> EnvironmentResource {
        // BGRX: RealityKit converts the image through a pixel buffer, which rejects RGBA.
        var pixels = pixels
        for i in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(i, i + 2) }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw PictureError.notAnImage }
        return try EnvironmentResource(equirectangular: image)
    }

    public enum PictureError: Error { case notAnImage }
}
#endif
