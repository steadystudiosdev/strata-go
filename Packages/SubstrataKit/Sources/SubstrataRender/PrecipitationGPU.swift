import Metal
import RealityKit
import simd

/// Moves the rain or snow on and writes its flakes straight into the mesh, on the GPU.
///
/// The first version did both on the main thread each frame: about 2,200 particles stepped in
/// Swift, then 8,700 vertices written through `LowLevelMesh.withUnsafeMutableBytes`, which
/// hands the CPU the buffer and so has to wait for the GPU to be done with it. Standing still
/// the main thread has time to spare and it cost nothing measurable; flying, the main thread is
/// what limits the frame rate (objects and far squares coming and going), and the snow cost
/// 2 to 4 fps. Here the main thread only fills in a few numbers and commits a compute pass,
/// which writes into the mesh's buffer through `LowLevelMesh.replace(bufferIndex:using:)`.
///
/// The kernel is `PrecipitationField.step` and the CPU vertex writing, line for line, so the
/// field's tests describe both (and `PrecipitationTests` compares the two).
@MainActor
final class PrecipitationGPU {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let positionsAges: MTLBuffer
    private let velocitiesLives: MTLBuffer
    private let rng: MTLBuffer
    let count: Int
    private var lastCommands: MTLCommandBuffer?

    /// Matches `Uniforms` in the kernel: float4s first, so both sides lay it out the same.
    struct Uniforms {
        var centreDelta: SIMD4<Float>     // xyz camera, w seconds
        var velocitySpread: SIMD4<Float>  // xyz initial velocity, w spread
        var acceleration: SIMD4<Float>    // xyz, w unused
        var lives: SIMD4<Float>           // x min life, y max life, z half-width, w damping this step
        var rightStart: SIMD4<Float>      // xyz camera right, w start radius
        var upEnd: SIMD4<Float>           // xyz camera up, w end radius
        var fade: SIMD4<Float>            // x start alpha, y end alpha, z fade levels
        var count: UInt32
        var pad0: UInt32 = 0, pad1: UInt32 = 0, pad2: UInt32 = 0
    }

    init(field: PrecipitationField) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw GPUError.noDevice }
        self.device = device
        let shared = try Self.shared(device)
        queue = shared.queue
        pipeline = shared.pipeline
        count = field.count
        let n = max(field.count, 1)
        var posAge = [SIMD4<Float>](repeating: .zero, count: n)
        var velInv = [SIMD4<Float>](repeating: .zero, count: n)
        var states = [UInt32](repeating: 0, count: n)
        for i in 0..<field.count {
            posAge[i] = SIMD4(field.positions[i], field.ages[i])
            velInv[i] = SIMD4(field.velocities[i], field.inverseLifeForGPU(i))
            states[i] = field.rngStateForGPU(i)
        }
        guard let a = device.makeBuffer(bytes: posAge, length: n * 16, options: .storageModeShared),
              let b = device.makeBuffer(bytes: velInv, length: n * 16, options: .storageModeShared),
              let c = device.makeBuffer(bytes: states, length: n * 4, options: .storageModeShared)
        else { throw GPUError.noBuffer }
        positionsAges = a
        velocitiesLives = b
        rng = c
    }

    /// One frame: moves every particle on and writes the squares of all of them into `mesh`.
    func step(mesh: LowLevelMesh, uniforms: Uniforms) {
        guard count > 0, let commands = queue.makeCommandBuffer() else { return }
        let vertices = mesh.replace(bufferIndex: 0, using: commands)
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        var u = uniforms
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(positionsAges, offset: 0, index: 0)
        encoder.setBuffer(velocitiesLives, offset: 0, index: 1)
        encoder.setBuffer(rng, offset: 0, index: 2)
        encoder.setBuffer(vertices, offset: 0, index: 3)
        encoder.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 4)
        var octagon = PrecipitationRenderer.octagon
        encoder.setBytes(&octagon, length: MemoryLayout<SIMD2<Float>>.stride * octagon.count, index: 5)
        let width = min(pipeline.maxTotalThreadsPerThreadgroup, 64)
        encoder.dispatchThreadgroups(MTLSize(width: (count + width - 1) / width, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        lastCommands = commands
    }

    /// For tests: waits for the last step, then reads the particles back.
    func readBack() -> (positions: [SIMD3<Float>], ages: [Float], velocities: [SIMD3<Float>]) {
        lastCommands?.waitUntilCompleted()
        let pa = positionsAges.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        let vi = velocitiesLives.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        var positions: [SIMD3<Float>] = [], ages: [Float] = [], velocities: [SIMD3<Float>] = []
        for i in 0..<count {
            positions.append(SIMD3(pa[i].x, pa[i].y, pa[i].z))
            ages.append(pa[i].w)
            velocities.append(SIMD3(vi[i].x, vi[i].y, vi[i].z))
        }
        return (positions, ages, velocities)
    }

    func waitForLastStep() { lastCommands?.waitUntilCompleted() }

    enum GPUError: Error { case noDevice, noBuffer, noQueue, noFunction }

    // MARK: - Shared per device

    private struct Shared { let queue: MTLCommandQueue; let pipeline: MTLComputePipelineState }
    private static var sharedByDevice: [ObjectIdentifier: Shared] = [:]

    /// The kernel is compiled from source once, the first time a world has precipitation: the
    /// package's tests run with `swift test`, which builds no Metal files.
    private static func shared(_ device: MTLDevice) throws -> Shared {
        if let s = sharedByDevice[ObjectIdentifier(device)] { return s }
        let library = try device.makeLibrary(source: kernelSource, options: nil)
        guard let function = library.makeFunction(name: "stepPrecipitation") else { throw GPUError.noFunction }
        let pipeline = try device.makeComputePipelineState(function: function)
        guard let queue = device.makeCommandQueue() else { throw GPUError.noQueue }
        queue.label = "Precipitation"
        let s = Shared(queue: queue, pipeline: pipeline)
        sharedByDevice[ObjectIdentifier(device)] = s
        return s
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 centreDelta;
        float4 velocitySpread;
        float4 acceleration;
        float4 lives;
        float4 rightStart;
        float4 upEnd;
        float4 fade;
        uint count;
        uint pad0, pad1, pad2;
    };

    // PrecipitationField's random numbers (upstream's shader versions).
    static uint nextUInt(thread uint &state) {
        state = state * 747796405u + 2891336453u;
        uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
        return (word >> 22u) ^ word;
    }
    static float unitRandom(thread uint &state) { return float(nextUInt(state) >> 8) * (1.0f / 16777216.0f); }
    static float3 pointInUnitCube(thread uint &state) {
        float x = unitRandom(state) * 2.0f - 1.0f;
        float y = unitRandom(state) * 2.0f - 1.0f;
        float z = unitRandom(state) * 2.0f - 1.0f;
        return float3(x, y, z);
    }
    static float gaussian(thread uint &state) {
        float a = unitRandom(state);
        float b = unitRandom(state);
        float c = unitRandom(state);
        float d = unitRandom(state);
        return (a + b + c + d - 2.0f) * 1.7320508f;
    }
    static float3 gaussian3(thread uint &state) {
        float x = gaussian(state);
        float y = gaussian(state);
        float z = gaussian(state);
        return float3(x, y, z);
    }
    static float3 wrapBox(float3 v, float width) { return v - floor(v / width + 0.5f) * width; }

    kernel void stepPrecipitation(device float4 *posAge [[buffer(0)]],
                                  device float4 *velInv [[buffer(1)]],
                                  device uint *rng [[buffer(2)]],
                                  device float *out [[buffer(3)]],
                                  constant Uniforms &u [[buffer(4)]],
                                  constant float2 *octagon [[buffer(5)]],
                                  uint i [[thread_position_in_grid]]) {
        if (i >= u.count) return;
        float3 centre = u.centreDelta.xyz;
        float dt = u.centreDelta.w;
        float halfWidth = u.lives.z;
        float4 pa = posAge[i];
        float4 vi = velInv[i];
        float3 pos = pa.xyz;
        float3 vel = vi.xyz;
        float inv = vi.w;
        float age = pa.w;
        if (dt > 0.0f) {
            float a = age + dt * inv;
            if (a >= 1.0f) {
                uint s = rng[i];
                pos = centre + pointInUnitCube(s) * halfWidth;
                vel = u.velocitySpread.xyz + gaussian3(s) * u.velocitySpread.w;
                float newInv = 1.0f / (u.lives.x + unitRandom(s) * (u.lives.y - u.lives.x));
                a = min((a - 1.0f) * (newInv / inv), 0.999f);
                inv = newInv;
                rng[i] = s;
            } else {
                vel = (vel + u.acceleration.xyz * dt) * u.lives.w;
                pos = centre + wrapBox(pos + vel * dt - centre, 2.0f * halfWidth);
            }
            age = a;
            posAge[i] = float4(pos, age);
            velInv[i] = float4(vel, inv);
        }

        // The octagon, facing the camera, relative to the entity at the camera.
        float r = u.rightStart.w + (u.upEnd.w - u.rightStart.w) * age;
        float alpha = u.fade.x + (u.fade.y - u.fade.x) * age;
        float levels = u.fade.z;
        int last = int(levels) - 1;
        int level = clamp(int(round((1.0f - alpha) * float(last))), 0, last);
        float3 p = pos - centre;
        float3 ra = u.rightStart.xyz * r;
        float3 ub = u.upEnd.xyz * r;
        device float *o = out + i * 40;
        for (int j = 0; j < 8; j++) {
            float2 k = octagon[j];
            float3 c = p + ra * k.x + ub * k.y;
            o[j * 5] = c.x; o[j * 5 + 1] = c.y; o[j * 5 + 2] = c.z;
            o[j * 5 + 3] = (float(level) + 0.5f + 0.5f * k.x) / levels;
            o[j * 5 + 4] = 0.5f - 0.5f * k.y;
        }
    }
    """
}
