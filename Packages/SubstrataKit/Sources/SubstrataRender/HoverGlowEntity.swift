import CoreGraphics
import Foundation
import RealityKit
import simd

/// The soft cyan glow a hoverboard casts on the ground under it: a flat oval, brightest in
/// the middle, lying on whatever is below the board and fading as the board rises off it.
/// Only drawn here, for the board we ride; others see the board's own glowing pods.
@MainActor
public final class HoverGlowEntity {
    public let entity: ModelEntity
    private var shownOpacity: Float = -1
    private let opacityTexture: TextureResource

    /// The glow's size on the ground, metres (along the board, across it).
    public static let size = SIMD2<Float>(1.5, 0.75)
    /// How high above the ground the board may rise before the glow is gone.
    public static let fadeHeight = 1.2

    public init() throws {
        opacityTexture = try Self.makeOpacityTexture()
        entity = ModelEntity(mesh: .generatePlane(width: Self.size.x, depth: Self.size.y), materials: [])
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        entity.isEnabled = false
        setOpacity(1)
    }

    /// Lays the glow under a board at `board` (world space) whose nose points along `along`
    /// (flat), on ground at `floor`, with the scene's origin at `origin`. `pulse` (0...1)
    /// breathes it with the bob.
    public func place(board: SIMD3<Double>, along: SIMD2<Double>, floor: Double?, origin: SIMD3<Double>, pulse: Double) {
        guard let floor, board.z - floor < Self.fadeHeight + 0.5 else {
            entity.isEnabled = false
            return
        }
        let height = max(board.z - floor, 0)
        let fade = max(0, 1 - height / Self.fadeHeight)
        entity.isEnabled = fade > 0.01
        guard entity.isEnabled else { return }
        // Just above the ground, so it doesn't flicker into it.
        let at = SIMD3(board.x, board.y, floor + 0.015)
        entity.position = SIMD3<Float>(SceneSpace.toScene(at - origin))
        // The plane is long along its x: turn x to the board's nose, about the scene's up.
        let yaw = Float(atan2(along.y, along.x))
        entity.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        // Spread a little wider and fainter the higher the board.
        let spread = 1 + Float(height) * 0.5
        entity.scale = SIMD3(spread, 1, spread)
        setOpacity(Float(fade) * (0.75 + 0.25 * Float(pulse)) / (spread * spread).squareRoot())
    }

    public func hide() { entity.isEnabled = false }

    /// Changing the material costs a little, so only for a visible change.
    private func setOpacity(_ opacity: Float) {
        guard abs(opacity - shownOpacity) > 0.03 else { return }
        shownOpacity = opacity
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: .init(red: 0.35, green: 0.92, blue: 1, alpha: 1))
        m.blending = .transparent(opacity: .init(scale: opacity, texture: .init(opacityTexture)))
        entity.model?.materials = [m]
    }

    /// An oval blob, `(1 - r²)²`, with the opacity in every channel (RealityKit reads red).
    nonisolated static func opacityPixels(side: Int = 64) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let u = (Float(x) + 0.5) / Float(side) * 2 - 1
                let v = (Float(y) + 0.5) / Float(side) * 2 - 1
                let r2 = min(u * u + v * v, 1)
                let a = UInt8(((1 - r2) * (1 - r2) * 255).rounded())
                let i = (y * side + x) * 4
                pixels[i] = a
                pixels[i + 1] = a
                pixels[i + 2] = a
            }
        }
        return pixels
    }

    enum GlowError: Error { case notAnImage }

    private static func makeOpacityTexture() throws -> TextureResource {
        let side = 64
        let pixels = opacityPixels(side: side)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw GlowError.notAnImage }
        return try TextureResource.generate(from: image, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll))
    }
}
