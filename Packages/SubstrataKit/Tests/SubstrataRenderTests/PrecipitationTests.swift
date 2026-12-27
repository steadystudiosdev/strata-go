import Testing
import Metal
import simd
import SubstrataProtocol
@testable import SubstrataRender

@Suite("Precipitation")
struct PrecipitationTests {
    static let snow = ParticleParams.lightSnow

    @Test func phoneKeepsUpstreamDensityInASmallerCube() {
        // Upstream: 10,000 flakes in a 40 m cube. The phone: a 24 m cube at the same density.
        let plan = PrecipitationBudget.plan(Self.snow)
        #expect(plan.halfWidth == 12)
        #expect(plan.count == 2160)

        var small = Self.snow
        small.emitRadius = 5
        small.particleCount = 300
        let smallPlan = PrecipitationBudget.plan(small)
        #expect(smallPlan.count == 300 && smallPlan.halfWidth == 5)

        var heavy = Self.snow
        heavy.particleCount = 200_000
        #expect(PrecipitationBudget.plan(heavy).count == PrecipitationBudget.maxParticles)

        var none = Self.snow
        none.emitRadius = 0
        #expect(PrecipitationBudget.plan(none).count == 0)
    }

    @Test func motionIsTurnedYUp() {
        let motion = PrecipitationField.Motion(Self.snow)
        // Substrata's (0, 0, -1) m/s is straight down, which is -Y in the scene.
        #expect(motion.velocity == SIMD3(0, -1, 0))
        #expect(abs(motion.acceleration.y - -0.981) < 1e-4)
        #expect(motion.acceleration.x == 0 && motion.acceleration.z == 0)

        var sideways = Self.snow
        sideways.velocity = SIMD3(1, 2, 3)
        #expect(PrecipitationField.Motion(sideways).velocity == SIMD3(1, 3, -2))

        var backwards = Self.snow
        backwards.minLife = 8
        backwards.maxLife = 4
        let sorted = PrecipitationField.Motion(backwards)
        #expect(sorted.minLife == 4 && sorted.maxLife == 8)
    }

    @Test func particlesStayInTheCubeAsTheCameraMoves() {
        var field = PrecipitationField(motion: .init(Self.snow), count: 500, halfWidth: 12, centre: .zero)
        Self.expectInside(field)
        // Flying fast in a straight line, then a jump (a teleport).
        var camera = SIMD3<Float>.zero
        for _ in 0..<120 {
            camera += SIMD3(0.5, 0, -0.25)
            field.step(1 / 60, centre: camera)
            Self.expectInside(field)
        }
        field.step(1 / 60, centre: SIMD3(1000, 50, -3000))
        Self.expectInside(field)
    }

    @Test func flakesSettleAtUpstreamsFallingSpeed() {
        var field = PrecipitationField(motion: .init(Self.snow), count: 400, halfWidth: 12, centre: .zero)
        // Five seconds: drag 1 per second takes the random start speeds away.
        for _ in 0..<300 { field.step(1 / 60, centre: .zero) }
        let settled = field.velocities.indices.filter { field.ages[$0] * 10 > 5 } // at least 5 s old
        #expect(settled.count > 100)
        for i in settled {
            #expect(abs(field.velocities[i].y - -0.981) < 0.05)
            #expect(abs(field.velocities[i].x) < 0.05 && abs(field.velocities[i].z) < 0.05)
        }
    }

    @Test func agesSpreadSoTheFieldStartsFull() {
        let field = PrecipitationField(motion: .init(Self.snow), count: 1000, halfWidth: 12, centre: .zero)
        let young = field.ages.filter { $0 < 0.5 }.count
        #expect(young > 400 && young < 600)
        #expect(field.ages.allSatisfy { $0 >= 0 && $0 < 1 })
    }

    @Test func particlesAreBornAgain() {
        var short = Self.snow
        short.minLife = 0.5
        short.maxLife = 0.5
        var field = PrecipitationField(motion: .init(short), count: 200, halfWidth: 5, centre: .zero)
        for _ in 0..<120 { field.step(1 / 60, centre: .zero) }
        #expect(field.ages.allSatisfy { $0 >= 0 && $0 < 1 })
        Self.expectInside(field)
    }

    @Test func wrapPutsPointsInTheBox() {
        #expect(PrecipitationField.wrap(SIMD3(13, -13, 0), width: 24) == SIMD3(-11, 11, 0))
        #expect(PrecipitationField.wrap(SIMD3(11.5, 0, -12), width: 24) == SIMD3(11.5, 0, -12))
    }

    @Test func fadePictureRunsFromSolidToClear() {
        let pixels = PrecipitationRenderer.fadePixels()
        let cell = PrecipitationRenderer.cellSize, levels = PrecipitationRenderer.fadeLevels
        let width = cell * levels
        func centre(_ level: Int) -> UInt8 { pixels[((cell / 2) * width + level * cell + cell / 2) * 4 + 3] }
        #expect(centre(0) > 245)
        #expect(centre(levels - 1) == 0)
        for level in 1..<levels { #expect(centre(level) <= centre(level - 1)) }
        // Corners of a cell are empty, so neighbouring blobs don't run together.
        #expect(pixels[3] == 0)
    }

    @Test func opacitiesAreSharesOfTheMaterials() {
        let (start, end) = PrecipitationRenderer.relativeAlphas(Self.snow)
        #expect(start == 1 && end == 0)
        var sparks = Self.snow
        sparks.startAlpha = 0
        sparks.endAlpha = 0
        let glow = PrecipitationRenderer.relativeAlphas(sparks)
        #expect(glow.0 == 1 && glow.1 == 1)
    }

    /// What RealityKit holds for the fade picture: the opacity must still fall off towards a
    /// blob's edge in the red channel, which is the one an opacity picture is read from. With
    /// premultiplied pixels it came back 255 right to the edge (solid discs on the phone).
    @MainActor @Test func fadePictureKeepsSoftEdgesInRealityKit() throws {
        let texture = try PrecipitationRenderer.fadeTexture()
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let width = PrecipitationRenderer.cellSize * PrecipitationRenderer.fadeLevels
        let height = PrecipitationRenderer.cellSize
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let copy = try #require(device.makeTexture(descriptor: descriptor))
        try texture.copy(to: copy)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        copy.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let cell = PrecipitationRenderer.cellSize
        let y = cell / 2
        func red(_ x: Int) -> Int { Int(pixels[(y * width + x) * 4]) }
        // Cell 0 (full opacity): solid in the middle, fading towards its edge.
        #expect(red(cell / 2) > 240)
        let nearEdge = red(2) // 2.5 pixels in from the edge: (1 - r²)² is about 0.08 there.
        #expect(nearEdge < 60, "red near the blob's edge is \(nearEdge)")
        #expect(red(cell / 4) < red(cell / 2))
        // The faded cells are fainter in the middle too.
        #expect(red(8 * cell + cell / 2) < 160)
    }

    @MainActor @Test func rendererBuildsAndThinsWhenWarm() throws {
        let renderer = try PrecipitationRenderer(params: Self.snow, centre: .zero)
        #expect(renderer.field.count == 2160)
        renderer.update(1 / 60, camera: SIMD3(1, 2, 3), orientation: simd_quatf(angle: 0.3, axis: SIMD3(0, 1, 0)))
        #expect(renderer.drawn == 2160)
        #expect(renderer.entity.position == SIMD3(1, 2, 3))
        renderer.update(1 / 60, camera: SIMD3(1, 2, 3), orientation: simd_quatf(angle: 0.3, axis: SIMD3(0, 1, 0)),
                        share: PrecipitationBudget.warmShare)
        #expect(renderer.drawn == 1080)
    }

    /// Flakes are drawn bigger than the world asks, so they show on a phone: an octagon whose
    /// corners are the radius times the scale times `octagon`'s length from its centre.
    @MainActor @Test func flakesAreDrawnAtTheChosenSize() throws {
        var one = Self.snow
        one.particleCount = 1
        one.emitRadius = 1
        let renderer = try PrecipitationRenderer(params: one, centre: .zero, sizeScale: 2, useGPU: false)
        #expect(PrecipitationBudget.sizeScale > 1)
        #expect(renderer.sizeScale == 2)
        renderer.update(1 / 60, camera: .zero, orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
        let mesh = try #require(renderer.lowLevelMeshForTesting)
        var corners: [SIMD3<Float>] = []
        mesh.withUnsafeBytes(bufferIndex: 0) { raw in
            let f = raw.bindMemory(to: Float.self)
            for c in 0..<8 { corners.append(SIMD3(f[c * 5], f[c * 5 + 1], f[c * 5 + 2])) }
        }
        // Corners 0 and 4 are opposite.
        let across = simd_length(corners[4] - corners[0])
        let expected = 2 * 0.02 * 2 * simd_length(PrecipitationRenderer.octagon[0])
        #expect(abs(across - expected) < 1e-5)
        #expect(abs(corners[0].z - corners[4].z) < 1e-6) // facing the camera, which looks along -Z
    }

    /// The octagon covers the blob as far as it shows, with 60% of a square's pixels.
    @Test func octagonCoversTheBlobWithFewerPixels() {
        let o = PrecipitationRenderer.octagon
        #expect(o.count == 8)
        var area: Float = 0
        for j in 0..<8 {
            let a = o[j], b = o[(j + 1) % 8]
            area += (a.x * b.y - b.x * a.y) / 2
        }
        #expect(area > 0) // anticlockwise
        #expect(abs(area / 4 - 0.599) < 0.005)
        // Its sides touch the circle where the blob reaches nothing, and it stays in the cell.
        for v in o { #expect(simd_length(v) <= 1 && simd_length(v) > PrecipitationRenderer.edge) }
        let pixels = PrecipitationRenderer.fadePixels()
        let cell = PrecipitationRenderer.cellSize
        let width = cell * PrecipitationRenderer.fadeLevels
        // Just outside the edge along the middle row: nothing.
        let x = Int((1 + PrecipitationRenderer.edge) / 2 * Float(cell)) + 1
        #expect(pixels[((cell / 2) * width + x) * 4 + 3] == 0)
    }

    /// The GPU kernel moves the particles on as `PrecipitationField.step` does.
    @MainActor @Test func gpuStepsTheParticlesAsTheCPUDoes() throws {
        var short = Self.snow
        short.minLife = 0.3 // so some are born again within the test
        short.maxLife = 2
        let renderer = try PrecipitationRenderer(params: short, centre: .zero)
        try #require(renderer.onGPU)
        var cpu = renderer.field
        let turn = simd_quatf(angle: 0.4, axis: SIMD3(0, 1, 0))
        var camera = SIMD3<Float>.zero
        for frame in 0..<90 {
            camera += SIMD3(0.4, 0.02, -0.3) // flying
            let delta: Float = frame == 45 ? 0.05 : 1 / 60
            renderer.update(delta, camera: camera, orientation: turn)
            cpu.step(delta, centre: camera)
        }
        let gpu = try #require(renderer.gpu).readBack()
        #expect(gpu.positions.count == cpu.count)
        // GPU maths (exp, division) can differ in the last bits, which can tip a particle over a
        // wrap or a rebirth; allow a few of those, and nothing else.
        var differ = 0
        for i in 0..<cpu.count {
            let far = simd_length(gpu.positions[i] - cpu.positions[i]) > 1e-3
                || abs(gpu.ages[i] - cpu.ages[i]) > 1e-4
                || simd_length(gpu.velocities[i] - cpu.velocities[i]) > 1e-3
            if far { differ += 1 }
        }
        #expect(differ <= cpu.count / 100, "\(differ) of \(cpu.count) particles differ")
    }

    /// The GPU writes the same flakes the CPU does.
    @MainActor @Test func gpuWritesTheSameSquares() throws {
        let gpuRenderer = try PrecipitationRenderer(params: Self.snow, centre: .zero)
        let cpuRenderer = try PrecipitationRenderer(params: Self.snow, centre: .zero, useGPU: false)
        try #require(gpuRenderer.onGPU)
        let turn = simd_quatf(angle: 1.1, axis: simd_normalize(SIMD3(0.2, 1, 0.1)))
        // No time passes, so both draw the starting particles exactly.
        gpuRenderer.update(0, camera: .zero, orientation: turn)
        cpuRenderer.update(0, camera: .zero, orientation: turn)
        try #require(gpuRenderer.gpu).waitForLastStep()
        func floats(_ r: PrecipitationRenderer) throws -> [Float] {
            let mesh = try #require(r.lowLevelMeshForTesting)
            var out: [Float] = []
            mesh.withUnsafeBytes(bufferIndex: 0) { raw in out = Array(raw.bindMemory(to: Float.self).prefix(200 * 40)) }
            return out
        }
        let a = try floats(gpuRenderer), b = try floats(cpuRenderer)
        #expect(a.count == b.count)
        let worst = zip(a, b).map { abs($0 - $1) }.max() ?? 0
        #expect(worst < 1e-4, "largest difference \(worst)")
    }

    static func expectInside(_ field: PrecipitationField, sourceLocation: SourceLocation = #_sourceLocation) {
        let limit = field.halfWidth + 1e-3
        let outside = field.positions.filter { p in
            let d = abs(p - field.centre)
            return d.x > limit || d.y > limit || d.z > limit
        }.count
        #expect(outside == 0, sourceLocation: sourceLocation)
    }
}
