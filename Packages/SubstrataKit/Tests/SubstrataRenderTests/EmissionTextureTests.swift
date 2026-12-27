#if os(macOS)
import CoreGraphics
import Foundation
import Metal
import RealityKit
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataRender

/// Does a glowing material glow with its picture? A square carries a texture of four
/// coloured quarters. It is drawn once lit, with the texture as its colour, and once unlit
/// and black, with the texture only as its glow. The glow should show the same four quarters
/// in the same places.
@Suite("Emission texture")
@MainActor
struct EmissionTextureTests {
    static let quarters: [(name: String, colour: SIMD3<UInt8>)] = [
        ("red", SIMD3(255, 0, 0)), ("green", SIMD3(0, 255, 0)), ("blue", SIMD3(0, 0, 255)), ("white", SIMD3(255, 255, 255)),
    ]

    /// Rows top first: red and green on the top row, blue and white on the bottom.
    static func quarteredTexture() throws -> TextureResource {
        let size = 64
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let c = quarters[(y < size / 2 ? 0 : 2) + (x < size / 2 ? 0 : 1)].colour
                bytes[(y * size + x) * 4] = c.x
                bytes[(y * size + x) * 4 + 1] = c.y
                bytes[(y * size + x) * 4 + 2] = c.z
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try TextureResource.generate(from: image, options: .init(semantic: .color))
    }

    static func square() throws -> MeshResource {
        var data = MeshData()
        data.positions = [SIMD3(-1, -1, 0), SIMD3(1, -1, 0), SIMD3(1, 1, 0), SIMD3(-1, 1, 0)]
        data.normals = Array(repeating: SIMD3(0, 0, 1), count: 4)
        data.uvs = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)]
        data.indices = [0, 1, 2, 0, 2, 3]
        data.parts = [.init(indexStart: 0, indexCount: 6, materialIndex: 0)]
        data.boundsMin = SIMD3(-1, -1, 0)
        data.boundsMax = SIMD3(1, 1, 0)
        return try RealityMesh.resource(for: data)
    }

    /// The pixels at the middle of each quarter of the picture: top left, top right, bottom
    /// left, bottom right.
    static func quarterPixels(of square: ModelEntity, lit: Bool, device: MTLDevice) async throws -> [[UInt8]] {
        let renderer = try RealityRenderer()
        let root = Entity()
        root.addChild(square)
        if lit {
            let sun = DirectionalLight()
            sun.light.intensity = 2000
            sun.look(at: .zero, from: SIMD3(0, 0, 5), relativeTo: nil)
            root.addChild(sun)
        }
        let camera = PerspectiveCamera()
        camera.look(at: .zero, from: SIMD3(0, 0, 3), relativeTo: nil)
        root.addChild(camera)
        renderer.entities.append(root)
        renderer.activeCamera = camera

        let size = 64
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        var pixels = [[UInt8]](repeating: [0, 0, 0, 0], count: 4)
        for frame in 0..<12 {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            // The square fills the middle of the view; these points are well inside it.
            for (i, at) in [(26, 26), (38, 26), (26, 38), (38, 38)].enumerated() {
                texture.getBytes(&pixels[i], bytesPerRow: 4, from: MTLRegionMake2D(at.0, at.1, 1, 1), mipmapLevel: 0)
            }
            if frame >= 3, pixels[0][3] == 255 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return pixels
    }

    /// Which of red, green, blue or white a pixel is, or "dark" or "grey".
    static func name(_ p: [UInt8]) -> String {
        let r = Int(p[0]), g = Int(p[1]), b = Int(p[2])
        let top = max(r, g, b)
        if top < 25 { return "dark" }
        let strong = [r, g, b].map { $0 * 2 > top }
        switch (strong[0], strong[1], strong[2]) {
        case (true, false, false): return "red"
        case (false, true, false): return "green"
        case (false, false, true): return "blue"
        case (true, true, true): return "white"
        default: return "mixed"
        }
    }

    @Test func aGlowShowsItsPictureWhereTheColourDoes() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let texture = try Self.quarteredTexture()
        let mesh = try Self.square()

        var plain = WorldMaterial()
        plain.colour = SIMD3(1, 1, 1)
        plain.colourTextureURL = "quarters.png"
        let colourMaterial = RealityMesh.material(for: MaterialStyle(plain), colourTexture: texture, textureScale: SIMD2(1, -1))
        let colour = try await Self.quarterPixels(of: ModelEntity(mesh: mesh, materials: [colourMaterial]), lit: true, device: device)

        var glowing = WorldMaterial()
        glowing.colour = SIMD3(0, 0, 0)
        glowing.colourTextureURL = "quarters.png"
        glowing.emission = SIMD3(1, 1, 1)
        glowing.emissionTextureURL = "quarters.png"
        glowing.emissionLuminousFluxOrLuminance = 683.002 * 106.856 / RealityMesh.RenderDebug.emissionGain // Intensity 1.
        let glowMaterial = RealityMesh.material(for: MaterialStyle(glowing), colourTexture: texture, textureScale: SIMD2(1, -1))
        let glow = try await Self.quarterPixels(of: ModelEntity(mesh: mesh, materials: [glowMaterial]), lit: false, device: device)

        let colourNames = colour.map(Self.name), glowNames = glow.map(Self.name)
        #expect(Set(colourNames) == ["red", "green", "blue", "white"], "the colour texture drew as \(colourNames) \(colour)")
        #expect(glowNames == colourNames, "the glow drew as \(glowNames) \(glow), the colour as \(colourNames) \(colour)")
    }

    @Test func aGlowIsAsStrongAsMeasuredAgainstDesktop() throws {
        var glowing = WorldMaterial()
        glowing.emission = SIMD3(1, 1, 1)
        glowing.emissionLuminousFluxOrLuminance = 5000
        let style = MaterialStyle(glowing)
        let material = try #require(RealityMesh.material(for: style) as? PhysicallyBasedMaterial)
        #expect(abs(material.emissiveIntensity - style.emissionStrength * 5) < 1e-4)
    }
}
#endif
