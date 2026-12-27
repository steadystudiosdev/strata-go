import simd
import Testing
@testable import SubstrataRender

@Suite("Cloud sky")
struct CloudSkyTests {
    static let noise = CloudSky.Noise(size: 256, octaves: 6)
    static let towardsSun = SkyLighting.sunDirection(theta: 0.649, phi: 11.184)

    static func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float = 1e-4) -> Bool {
        simd_reduce_max(simd_abs(a - b)) <= tolerance
    }

    @Test func thePictureGoesFromStraightUpToTheHorizon() {
        #expect(Self.close(CloudSky.direction(u: 0.3, v: 0), SIMD3(0, 0, 1)))
        #expect(Self.close(CloudSky.direction(u: 0, v: 1), SIMD3(1, 0, 0)))
        #expect(Self.close(CloudSky.direction(u: 0.25, v: 1), SIMD3(0, 1, 0)))
        #expect(Self.close(CloudSky.direction(u: 0.5, v: 1), SIMD3(-1, 0, 0)))
    }

    @Test func theClearSkyFollowsDesktops() {
        func levels(_ degrees: Float) -> SIMD3<Float> { CloudSky.clearSkyColour(up: sin(degrees * .pi / 180)) * 255 }
        #expect(Self.close(levels(0), SIMD3(186, 190, 195), 0.5))
        #expect(Self.close(levels(13), SIMD3(140, 172, 195), 0.5))
        #expect(Self.close(levels(35), SIMD3(89, 129, 170), 0.5))
        // Between two readings it is between them.
        #expect(Self.close(levels(16.25), SIMD3(124.5, 163, 191.5), 0.5))
        #expect(Self.close(levels(90), CloudSky.zenith * 255, 0.5))
        // Red falls all the way up.
        var last: Float = 256
        for degrees in stride(from: Float(0), through: 90, by: 2.5) {
            #expect(levels(degrees).x <= last + 0.01, "\(degrees)°")
            last = levels(degrees).x
        }
    }

    @Test func theNoiseIsEvenAndRepeats() {
        let noise = Self.noise
        var sum: Float = 0, low: Float = 1, high: Float = 0
        for y in 0..<64 {
            for x in 0..<64 {
                let v = noise.sample(Float(x) / 64, Float(y) / 64)
                sum += v
                low = min(low, v)
                high = max(high, v)
            }
        }
        #expect(low >= 0 && high <= 1)
        #expect(abs(sum / 4096 - 0.5) < 0.05)
        // Upstream's coverage needs the noise to range widely, or there are no clouds at all.
        #expect(high - low > 0.6)
        #expect(abs(noise.sample(0.37, 0.81) - noise.sample(1.37, -0.19)) < 1e-3)
        // The same every time.
        #expect(CloudSky.Noise(size: 32, octaves: 3).sample(0.2, 0.7) == CloudSky.Noise(size: 32, octaves: 3).sample(0.2, 0.7))
    }

    @Test func theSkyIsMostlyClearWithSomeCloud() {
        let width = 256, height = 64
        var cloudy = 0
        for y in 0..<height {
            for x in 0..<width {
                let d = CloudSky.direction(u: (Float(x) + 0.5) / Float(width), v: (Float(y) + 0.5) / Float(height))
                let sky = CloudSky.colour(direction: d, towardsSun: Self.towardsSun, noise: Self.noise)
                if sky.cloud > 0.1 { cloudy += 1 }
                #expect(simd_reduce_min(sky.colour) >= 0 && simd_reduce_max(sky.colour) <= 1)
            }
        }
        let share = Float(cloudy) / Float(width * height)
        #expect(share > 0.05 && share < 0.4, "cloud over \(share) of the sky")
    }

    @Test func theHorizonIsClearAllTheWayRound() {
        let width = 128, height = 64
        let pixels = CloudSky.image(width: width, height: height, towardsSun: Self.towardsSun, noise: Self.noise)
        #expect(pixels.count == width * height * 4)
        let first = Array(pixels[(height - 1) * width * 4..<(height - 1) * width * 4 + 3])
        for x in 0..<width {
            let i = ((height - 1) * width + x) * 4
            for c in 0..<3 {
                #expect(abs(Int(pixels[i + c]) - Int(first[c])) <= 1, "column \(x)")
            }
        }
        // Pale at the horizon, bluer above.
        let top = Array(pixels[0..<3])
        #expect(Int(first[0]) > Int(top[0]) + 40)
    }

    @Test func theDomeCarriesThePicture() {
        let segments = 16, rings = 6
        let dome = CloudSky.dome(radius: 100, segments: segments, rings: rings)
        #expect(dome.vertexCount == (rings + 2) * (segments + 1))
        #expect(dome.triangleCount == segments * (2 * rings))
        #expect(dome.indices.allSatisfy { Int($0) < dome.vertexCount })
        #expect(dome.normals.count == dome.vertexCount && dome.uvs.count == dome.vertexCount)
        // Each point of the half sphere is where its texture coordinates say it is.
        for j in 1...rings {
            for i in 0...segments {
                let k = j * (segments + 1) + i
                let expected = CloudSky.direction(u: dome.uvs[k].x, v: 1 - dome.uvs[k].y) * 100
                #expect(Self.close(dome.positions[k], expected, 1e-2), "ring \(j) point \(i)")
            }
        }
        #expect(Self.close(dome.positions[0], SIMD3(0, 0, 100), 1e-2))
        #expect(Self.close(dome.positions[dome.vertexCount - 1], SIMD3(0, 0, -100), 1e-2))
        // No triangle is a sliver with no area.
        for t in 0..<dome.triangleCount {
            let a = dome.positions[Int(dome.indices[t * 3])], b = dome.positions[Int(dome.indices[t * 3 + 1])]
            let c = dome.positions[Int(dome.indices[t * 3 + 2])]
            #expect(simd_length(simd_cross(b - a, c - a)) > 1, "triangle \(t)")
        }
    }
}

#if canImport(RealityKit) && os(macOS)
import Metal
import RealityKit

@Suite("Sky dome")
@MainActor
struct SkyDomeTests {
    /// A picture in eight plain blocks: four quarters round the vertical, each with one
    /// colour for its upper half and another for its lower.
    static let lower: [SIMD3<UInt8>] = [SIMD3(255, 0, 0), SIMD3(0, 255, 0), SIMD3(0, 0, 255), SIMD3(255, 255, 255)]
    static let upper: [SIMD3<UInt8>] = [SIMD3(255, 255, 0), SIMD3(0, 255, 255), SIMD3(255, 0, 255), SIMD3(255, 0, 0)]

    static func blocks(width: Int, height: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let quarter = x * 4 / width
                let c = y < height / 2 ? upper[quarter] : lower[quarter]
                pixels[(y * width + x) * 4] = c.x
                pixels[(y * width + x) * 4 + 1] = c.y
                pixels[(y * width + x) * 4 + 2] = c.z
            }
        }
        return pixels
    }

    /// Which channels of a pixel are strong.
    static func strong(_ p: [UInt8]) -> [Bool] {
        let top = max(Int(p[0]), Int(p[1]), Int(p[2]))
        return p[0..<3].map { top >= 25 && Int($0) * 2 > top }
    }

    /// Looking from inside the dome in a compass direction shows that direction's block.
    @Test func showsEachPartOfThePictureInItsDirection() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let dome = try SkyDome(radius: 10)
        try dome.show(pixels: Self.blocks(width: 64, height: 16), width: 64, height: 16)
        #expect(dome.hasClouds)
        // `middlePixel` looks along the scene's -Z, so the dome is turned to bring each
        // direction there.
        let holder = ModelEntity()
        holder.addChild(dome.entity)
        for quarter in 0..<4 {
            for (elevation, colours) in [(Float(20), Self.lower), (Float(65), Self.upper)] {
                let azimuth = (Float(quarter) * 90 + 45) * .pi / 180, e = elevation * .pi / 180
                let direction = SIMD3(cos(azimuth) * cos(e), sin(azimuth) * cos(e), sin(e))
                holder.orientation = simd_quatf(from: SceneSpace.toScene(direction), to: SIMD3(0, 0, -1))
                let pixel = try await VertexColourMaterialTests.middlePixel(of: holder, device: device)
                let expected = [colours[quarter].x, colours[quarter].y, colours[quarter].z].map { $0 > 0 }
                #expect(Self.strong(pixel) == expected, "quarter \(quarter) at \(elevation)° drew as \(pixel)")
                // As bright as the picture, not darkened by tone mapping, which drew full
                // channels as 146 to 170. (Pure red, green and blue still shift a little, to
                // 210, 246 and 233: the colour space of the off-screen target. White is exact.)
                #expect(pixel[0..<3].max()! >= 200, "quarter \(quarter) at \(elevation)° drew as \(pixel)")
                if expected == [true, true, true] {
                    #expect(pixel[0..<3].min()! >= 243, "white drew as \(pixel)")
                }
            }
        }
    }

    /// A mirror ball lit only by an environment of the same eight blocks, which hold more red
    /// than green or blue. The ball should take the environment's colours, red strongest.
    ///
    /// This was meant to check which way round RealityKit reads an environment
    /// (`CloudSky.environmentDirection`), by looking for each block in its own direction. But
    /// on both CI runners RealityRenderer shows a mirror one blurred average of the whole
    /// environment, (164, 136, 129) give or take 3, whichever way it faces. So this checks
    /// only what can be seen there: that the picture arrives, with red and blue the right way
    /// round. Which way round the sky is mirrored has to be judged on a phone.
    @Test func anEnvironmentKeepsItsColours() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let environment = try SkyDome.environment(pixels: Self.blocks(width: 1024, height: 512), width: 1024, height: 512)
        let light = Entity()
        light.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: 0))
        var mirror = PhysicallyBasedMaterial()
        mirror.baseColor = .init(tint: .white)
        mirror.metallic = 1.0
        mirror.roughness = 0.0
        let ball = ModelEntity(mesh: .generateSphere(radius: 1), materials: [mirror])
        ball.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light))
        let holder = ModelEntity()
        holder.addChild(light)
        holder.addChild(ball)
        let pixel = try await Self.middlePixel(of: holder, device: device)
        #expect(pixel[0] > 100, "drew as \(pixel)")
        #expect(Int(pixel[0]) > Int(pixel[1]) + 10 && Int(pixel[0]) > Int(pixel[2]) + 10, "drew as \(pixel)")
        #expect(abs(Int(pixel[1]) - Int(pixel[2])) < 30, "drew as \(pixel)")
    }

    /// The middle pixel of a view from (0, 0, 3) towards the origin, with no light of its own.
    static func middlePixel(of entity: Entity, device: MTLDevice) async throws -> [UInt8] {
        let renderer = try RealityRenderer()
        let root = Entity()
        root.addChild(entity)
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
        var pixel = [UInt8](repeating: 0, count: 4)
        for frame in 0..<12 {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            texture.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(size / 2, size / 2, 1, 1), mipmapLevel: 0)
            if frame >= 3, pixel[3] == 255 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return pixel
    }
}
#endif
