#if canImport(RealityKit) && os(macOS) && compiler(>=6.2)
import AppKit
import Metal
import RealityKit
import Testing
@testable import SubstrataRender

/// Renders the same four boxes as separate entities and as one instanced batch, from above.
///
/// RealityKit (macOS and iOS 26) doesn't apply instance transforms in the shadow pass: a batch
/// that casts shadows draws its mesh once at the batch's own origin, so the instances cast
/// nothing and a stray shadow appears there. On the phone that put a large shadow band across
/// the plaza and made shadows flash. So `WorldRenderer` never batches shadow casters, and a
/// batch is marked as not casting, which this checks leaves the ground clean.
@Suite("Instanced batches and shadows")
struct InstancedShadowTests {
    enum Mode: String, CaseIterable {
        case separate, instanced, instancedNoCast
    }

    static let transforms: [Transform] = [
        Transform(translation: SIMD3(-15, 3, -15)),
        Transform(translation: SIMD3(15, 3, -15)),
        Transform(scale: SIMD3(2, 1, 0.5), rotation: simd_quatf(angle: .pi / 4, axis: SIMD3(0, 1, 0)), translation: SIMD3(-15, 3, 15)),
        Transform(scale: SIMD3(1, 1, 3), rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0)), translation: SIMD3(15, 1, 15)),
    ]

    @MainActor
    @Test func batchesThatDontCastLeaveNoStrayShadow() async throws {
        guard #available(macOS 26.0, *) else { return }
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        func dark(_ map: [[Float]], rows: Range<Int>, columns: Range<Int>) -> Int {
            rows.reduce(0) { n, y in n + columns.filter { map[y][$0] < 0.12 }.count }
        }
        let separate = try #require(try await Self.render(device: device, mode: .separate).last)
        let casting = try #require(try await Self.render(device: device, mode: .instanced).last)
        let quiet = try #require(try await Self.render(device: device, mode: .instancedNoCast).last)
        // Separate entities cast real shadows.
        #expect(dark(separate, rows: 0..<48, columns: 0..<48) >= 12)
        // Nothing stands at the middle of the scene, so nothing should be dark there.
        let middle = 20..<28
        #expect(dark(separate, rows: middle, columns: middle) == 0)
        #expect(dark(quiet, rows: middle, columns: middle) == 0)
        // The fault itself. If this starts failing, RealityKit has changed and casters could be
        // batched again.
        #expect(dark(casting, rows: middle, columns: middle) > 0)
    }

    @available(macOS 26.0, *)
    @MainActor
    static func render(device: MTLDevice, mode: Mode) async throws -> [[[Float]]] {
        let renderer = try RealityRenderer()
        let root = Entity()

        let ground = ModelEntity(mesh: .generatePlane(width: 6000, depth: 6000),
                                 materials: [SimpleMaterial(color: .white, roughness: 0.95, isMetallic: false)])
        ground.position.y = -0.01
        root.addChild(ground)

        let mesh = MeshResource.generateBox(width: 2, height: 6, depth: 2)
        let material = SimpleMaterial(color: .gray, roughness: 0.5, isMetallic: false)
        var boxes: [ModelEntity] = []
        for t in transforms {
            let box = ModelEntity(mesh: mesh, materials: [material])
            box.transform = t
            boxes.append(box)
        }
        if mode == .separate {
            for box in boxes {
                box.components.set(DynamicLightShadowComponent(castsShadow: true))
                root.addChild(box)
            }
        } else {
            let casts = mode == .instanced
            let data = try LowLevelInstanceData(instanceCount: boxes.count)
            data.withMutableTransforms { out in
                for (i, e) in boxes.enumerated() { out[i] = e.transform.matrix }
            }
            let lo = SIMD3<Float>(-25, -1, -25), hi = SIMD3<Float>(25, 8, 25)
            let batch = Entity()
            var model = boxes[0].model!
            model.boundsMargin = 0
            batch.components.set(model)
            batch.components.set(try MeshInstancesComponent(mesh: mesh, modelID: nil, instances: data,
                                                            bounds: BoundingBox(min: lo, max: hi)))
            batch.components.set(DynamicLightShadowComponent(castsShadow: casts))
            root.addChild(batch)
        }

        let towardsSun = simd_normalize(SIMD3<Float>(0.5, 0.7, 0.5))
        let sun = DirectionalLight()
        sun.light.intensity = 2000
        var shadow = DirectionalLightComponent.Shadow(maximumDistance: 120, depthBias: 2)
        shadow.shadowProjection = .fixed(zNear: 1, zFar: 600, orthographicScale: 200)
        sun.shadow = shadow
        sun.look(at: .zero, from: towardsSun * 300, relativeTo: nil)
        root.addChild(sun)

        let camera = PerspectiveCamera()
        camera.camera.near = 0.1
        camera.camera.far = 8000
        camera.camera.fieldOfViewInDegrees = 30
        camera.look(at: .zero, from: SIMD3(0, 160, 0.01), relativeTo: nil)
        root.addChild(camera)

        renderer.entities.append(root)
        renderer.activeCamera = camera
        renderer.lighting.intensityExponent = -1

        let size = 192, cells = 48
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw ShadowDiagnostics.Failure.noTexture }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        var frames: [[[Float]]] = []
        for frame in 0..<8 {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
            guard frame >= 3 else { continue }
            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            texture.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
            let step = size / cells
            var map: [[Float]] = []
            for cy in 0..<cells {
                var row: [Float] = []
                for cx in 0..<cells {
                    var sum: Float = 0
                    for y in 0..<step { for x in 0..<step {
                        let i = ((cy * step + y) * size + cx * step + x) * 4
                        sum += (Float(pixels[i]) + Float(pixels[i + 1]) + Float(pixels[i + 2])) / (3 * 255)
                    } }
                    row.append(sum / Float(step * step))
                }
                map.append(row)
            }
            frames.append(map)
        }
        return frames
    }
}
#endif
