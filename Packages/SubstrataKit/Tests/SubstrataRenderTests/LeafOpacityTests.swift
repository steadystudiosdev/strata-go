#if os(macOS)
import CoreGraphics
import Foundation
import Metal
import RealityKit
import simd
import Testing
@testable import SubstrataRender

/// How RealityKit draws a cut-out leaf whose opacity is partway, as it is on the small
/// mipmaps of a leaf card (a fifth of each card is leaf, so they average to about 0.2).
/// A white unlit square with an even opacity is drawn over black and its brightness read.
@Suite("Leaf opacity")
@MainActor
struct LeafOpacityTests {
    static func evenOpacity(_ value: Float) throws -> TextureResource {
        let size = 16, v = UInt8((value * 255).rounded())
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for i in 0..<(size * size) { bytes[i * 4] = v; bytes[i * 4 + 1] = v; bytes[i * 4 + 2] = v }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try TextureResource.generate(from: image, options: .init(semantic: .raw, mipmapsMode: .none))
    }

    /// The red of the middle pixel: 255 if the square drew solid white, about 255 x opacity
    /// if it was blended, 0 if it was cut away.
    static func brightness(_ material: any RealityKit.Material, device: MTLDevice) async throws -> Int {
        let renderer = try RealityRenderer()
        let root = Entity()
        let square = try EmissionTextureTests.square()
        root.addChild(ModelEntity(mesh: square, materials: [material]))
        let back = ModelEntity(mesh: square, materials: [UnlitMaterial(color: .black)])
        back.position = SIMD3(0, 0, -0.5)
        back.scale = SIMD3(3, 3, 1)
        root.addChild(back)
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
        var pixel: [UInt8] = [0, 0, 0, 0]
        for _ in 0..<6 {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            texture.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(size / 2, size / 2, 1, 1), mipmapLevel: 0)
            try await Task.sleep(for: .milliseconds(30))
        }
        return Int(pixel[0])
    }

    static func white(opacity: Float, scale: Float, threshold: Float?, transparent: Bool = true) throws -> UnlitMaterial {
        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: .white)
        if transparent {
            m.blending = .transparent(opacity: .init(scale: scale, texture: .init(try evenOpacity(opacity))))
        }
        m.opacityThreshold = threshold
        return m
    }

    /// The fix for see-through crowns: the leaf opacity is scaled up so a leaf's thinned
    /// mipmap draws solid instead of faint, and the cut-out is set against the scaled value.
    @Test func thinLeafMipmapsDrawSolid() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let blended = try await Self.brightness(try Self.white(opacity: 0.3, scale: 1, threshold: 0.1), device: device)
        let scaled = try await Self.brightness(try Self.white(opacity: 0.3, scale: TreeRenderer.leafOpacityScale,
                                                              threshold: TreeRenderer.leafCutoff), device: device)
        let faint = try await Self.brightness(try Self.white(opacity: 0.15, scale: TreeRenderer.leafOpacityScale,
                                                             threshold: TreeRenderer.leafCutoff), device: device)
        let gap = try await Self.brightness(try Self.white(opacity: 0.05, scale: TreeRenderer.leafOpacityScale,
                                                           threshold: TreeRenderer.leafCutoff), device: device)
        let report = "0.3 at scale 1 cut 0.1: \(blended); 0.3 scaled: \(scaled); 0.15 scaled: \(faint); 0.05 scaled: \(gap)"
        print("leaf opacity:", report)
        #expect(scaled >= 220, "\(report)")
        #expect(faint >= 120, "\(report)")
        #expect(gap <= 20, "\(report)")
    }
}
#endif
