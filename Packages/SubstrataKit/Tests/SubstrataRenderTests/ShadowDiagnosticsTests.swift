#if canImport(RealityKit) && os(macOS)
import AppKit
import Metal
import RealityKit
import Testing
import SubstrataProtocol
import SubstrataAssets
@testable import SubstrataRender

/// Renders a plaza on the big ground plane off screen and checks that a tower's shadow, and
/// the sunlit plaza beside it, look the same from eight sides, with the tower in view or
/// not. On device, shadows changed with the camera's angle; this showed that RealityKit's
/// shadows themselves hold still (whether the ground casts, with either shadow projection,
/// with or without a culling margin), which left our own camera-driven levels of detail.
@Suite("Shadows hold still as the camera turns")
struct ShadowDiagnostics {
    struct Setup {
        var groundCasts: Bool
        var fixedProjection: Bool
        var slabHeight: Float
        var towerMargin: Float = 0
        /// When set, the slab is 1 m thick with its top at this height.
        var slabTop: Float?
        var depthBias: Float = 2
        var pitch: Float = 1.1
        var distance: Float = 40
        var fieldOfView: Float = 20
    }

    /// Orbiting must not change an object's level of detail: a swap changes its shadow.
    @Test func levelOfDetailIgnoresTheCamerasAngle() {
        var ob = WorldObject(uid: UID(1))
        ob.boundsMin = SIMD3(-5, -5, 0)
        ob.boundsMax = SIMD3(5, 5, 10)
        ob.position = SIMD3(30, 0, 0)
        let focus = SIMD3<Double>(0, 0, 0)
        var followingCamera: Set<Int> = [], steady: Set<Int> = []
        for step in 0..<8 {
            let yaw = Double(step) * .pi / 4
            let camera = SIMD3(sin(yaw) * 54, cos(yaw) * 54, 26)
            followingCamera.insert(ObjectDependencies.lodLevel(of: ob, cameraPosition: camera))
            steady.insert(ObjectDependencies.lodLevel(of: ob, distance: WorldRenderer.steadyLODDistance(ob, focus: focus, camera: camera)))
        }
        #expect(followingCamera.count > 1)
        #expect(steady.count == 1)
        // Zooming still changes it.
        let near = WorldRenderer.steadyLODDistance(ob, focus: focus, camera: SIMD3(0, 0, 5))
        let far = WorldRenderer.steadyLODDistance(ob, focus: focus, camera: SIMD3(0, 0, 400))
        #expect(ObjectDependencies.lodLevel(of: ob, distance: near) < ObjectDependencies.lodLevel(of: ob, distance: far))
    }

    @MainActor
    @Test func shadowIsTheSameFromEverySide() async {
        guard let device = MTLCreateSystemDefaultDevice() else {
            print("SHADOWDIAG no Metal device")
            return
        }
        var report = ["device \(device.name)"]
        let setups: [(String, Setup)] = [
            ("auto ground-casts", Setup(groundCasts: true, fixedProjection: false, slabHeight: 0.3)),
            ("auto ground-off", Setup(groundCasts: false, fixedProjection: false, slabHeight: 0.3)),
            ("fixed ground-casts", Setup(groundCasts: true, fixedProjection: true, slabHeight: 0.3)),
            ("fixed ground-off", Setup(groundCasts: false, fixedProjection: true, slabHeight: 0.3)),
            ("auto ground-casts margin", Setup(groundCasts: true, fixedProjection: false, slabHeight: 0.3, towerMargin: 30)),
            ("auto ground-off margin", Setup(groundCasts: false, fixedProjection: false, slabHeight: 0.3, towerMargin: 30)),
        ]
        // A point in the tower's shadow and one in the sun, each looked at from eight sides
        // through a narrow lens, so the tower is often outside the view.
        let points: [(String, SIMD3<Float>)] = [("shadow", SIMD3(20, 0.3, 20)), ("sun", SIMD3(-20, 0.3, -20))]
        for (name, setup) in setups {
            for (pointName, point) in points {
                var row: [String] = []
                for step in 0..<8 {
                    do {
                        let l = try await Self.render(device: device, yaw: Float(step) * .pi / 4, lookAt: point, setup: setup)
                        row.append(String(format: "%.2f", l.centre))
                        // Step 1 looks through the tower at the shadowed point.
                        if pointName == "sun" { #expect(l.centre > 0.3, "\(name): sunlit point dark from side \(step)") }
                        if pointName == "shadow", step != 1 { #expect(l.centre < 0.2, "\(name): shadow missing from side \(step)") }
                    } catch {
                        row.append("error \(error)")
                    }
                }
                report.append("\(name), \(pointName) point by yaw: \(row.joined(separator: " "))")
            }
        }
        print("SHADOWDIAG\n" + report.joined(separator: "\n"))
    }

    @MainActor
    static func render(device: MTLDevice, yaw: Float, lookAt: SIMD3<Float>, setup: Setup) async throws -> (centre: Float, mean: Float, uneven: Float) {
        let renderer = try RealityRenderer()
        let root = Entity()

        let ground = ModelEntity(mesh: .generatePlane(width: 6000, depth: 6000),
                                 materials: [SimpleMaterial(color: NSColor(red: 0.36, green: 0.45, blue: 0.3, alpha: 1),
                                                            roughness: 0.95, isMetallic: false)])
        ground.position.y = -0.01
        ground.components.set(DynamicLightShadowComponent(castsShadow: setup.groundCasts))
        root.addChild(ground)

        let slab = ModelEntity(mesh: .generateBox(width: 80, height: setup.slabHeight, depth: 80),
                               materials: [SimpleMaterial(color: .white, roughness: 0.5, isMetallic: false)])
        slab.position.y = setup.slabHeight / 2
        if let top = setup.slabTop {
            slab.model?.mesh = .generateBox(width: 80, height: 1, depth: 80)
            slab.position.y = top - 0.5
        }
        root.addChild(slab)

        let tower = ModelEntity(mesh: .generateBox(width: 10, height: 20, depth: 10),
                                materials: [SimpleMaterial(color: .gray, roughness: 0.5, isMetallic: false)])
        tower.position = SIMD3(30, 10, 30)
        tower.model?.boundsMargin = setup.towerMargin
        root.addChild(tower)

        let towardsSun = simd_normalize(SIMD3<Float>(0.5, 0.7, 0.5))
        let sun = DirectionalLight()
        sun.light.intensity = 2000
        var shadow = DirectionalLightComponent.Shadow(maximumDistance: 120, depthBias: setup.depthBias)
        if setup.fixedProjection {
            shadow.shadowProjection = .fixed(zNear: 1, zFar: 600, orthographicScale: 200)
        }
        sun.shadow = shadow
        sun.look(at: .zero, from: towardsSun * 300, relativeTo: nil)
        root.addChild(sun)

        let camera = PerspectiveCamera()
        camera.camera.near = 0.1
        camera.camera.far = 8000
        camera.camera.fieldOfViewInDegrees = setup.fieldOfView
        let pitch = setup.pitch
        let offset = SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)) * setup.distance
        camera.look(at: lookAt, from: lookAt + offset, relativeTo: nil)
        root.addChild(camera)

        renderer.entities.append(root)
        renderer.activeCamera = camera
        renderer.lighting.intensityExponent = -1

        let size = 128
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.noTexture }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        for _ in 0..<4 {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                do {
                    try renderer.updateAndRender(deltaTime: 1.0 / 60, cameraOutput: output, onComplete: { _ in done.resume() })
                } catch {
                    done.resume(throwing: error)
                }
            }
        }

        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        texture.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        func brightness(_ x: Int, _ y: Int) -> Float {
            let i = (y * size + x) * 4
            return (Float(pixels[i]) + Float(pixels[i + 1]) + Float(pixels[i + 2])) / (3 * 255)
        }
        var centre: Float = 0
        for y in (size / 2 - 2)..<(size / 2 + 2) { for x in (size / 2 - 2)..<(size / 2 + 2) { centre += brightness(x, y) } }
        var mean: Float = 0
        for y in 0..<size { for x in 0..<size { mean += brightness(x, y) } }
        // How much of the middle of the picture differs from its usual brightness: speckles,
        // stripes and patches all count.
        var middle: [Float] = []
        for y in (size * 3 / 8)..<(size * 5 / 8) { for x in (size * 3 / 8)..<(size * 5 / 8) { middle.append(brightness(x, y)) } }
        let median = middle.sorted()[middle.count / 2]
        let uneven = Float(middle.filter { abs($0 - median) > 0.06 }.count) / Float(middle.count)
        return (centre / 16, mean / Float(size * size), uneven)
    }

    enum Failure: Error { case noTexture }
}
#endif
