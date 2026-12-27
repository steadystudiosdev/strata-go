import simd
import SubstrataProtocol

/// Rain and snow round the camera, simulated as upstream does it (glare-core
/// `ParticleRenderer` with `wrap` set, which Substrata's `GUIClient::updatePrecipitationEmitter`
/// uses for the world's precipitation):
///
/// - The particles fill a cube of half-width `halfWidth` centred on the camera.
/// - Each falls under gravity, buoyancy and drag. A particle that leaves the cube, or that
///   the cube moves away from, comes back in on the opposite side, so the camera is always
///   surrounded, however fast it moves.
/// - When its life is over it is born again at a random point in the cube, with a fresh
///   random velocity and life.
/// - Its size and opacity go from their start to their end values over its life.
///
/// Everything here is in the scene's Y-up space (`SceneSpace`). No RealityKit, so it can be
/// tested anywhere; `PrecipitationRenderer` draws it.
public struct PrecipitationField: Sendable {
    /// What the field needs from upstream's `ParticleParams`, turned Y up.
    public struct Motion: Sendable, Equatable {
        public var velocity: SIMD3<Float>
        public var velocitySpread: Float
        public var acceleration: SIMD3<Float>
        public var drag: Float
        public var minLife: Float
        public var maxLife: Float

        public init(_ p: ParticleParams) {
            velocity = SceneSpace.toScene(p.velocity)
            velocitySpread = p.velocitySpread
            acceleration = SIMD3(0, p.verticalAcceleration, 0)
            drag = p.drag
            // Upstream sorts them, as the world settings editor can leave min above max.
            minLife = min(p.minLife, p.maxLife)
            maxLife = max(p.minLife, p.maxLife)
        }
    }

    public let motion: Motion
    public let halfWidth: Float
    public private(set) var centre: SIMD3<Float>
    public private(set) var positions: [SIMD3<Float>]
    public private(set) var velocities: [SIMD3<Float>]
    /// How far through its life each particle is, 0 to 1.
    public private(set) var ages: [Float]
    private var inverseLives: [Float]
    private var rng: [UInt32]

    public var count: Int { positions.count }

    /// A field already running: like upstream's `makeInitialParticleState`, each particle
    /// starts at a random point in its life, where it would have got to by then.
    public init(motion: Motion, count: Int, halfWidth: Float, centre: SIMD3<Float>, seed: UInt32 = 1) {
        self.motion = motion
        self.halfWidth = max(halfWidth, 0.01)
        self.centre = centre
        let n = max(count, 0)
        positions = []; positions.reserveCapacity(n)
        velocities = []; velocities.reserveCapacity(n)
        ages = []; ages.reserveCapacity(n)
        inverseLives = []; inverseLives.reserveCapacity(n)
        rng = []; rng.reserveCapacity(n)
        var state = seed
        for _ in 0..<n {
            let spawn = centre + Self.pointInUnitCube(&state) * self.halfWidth
            let velocity = motion.velocity + Self.gaussian3(&state) * motion.velocitySpread
            let life = motion.minLife + Self.unitRandom(&state) * (motion.maxLife - motion.minLife)
            let ageFraction = Self.unitRandom(&state)
            let age = ageFraction * life
            let position = spawn + velocity * age + motion.acceleration * (0.5 * age * age)
            positions.append(centre + Self.wrap(position - centre, width: 2 * self.halfWidth))
            velocities.append(velocity)
            ages.append(ageFraction)
            inverseLives.append(1 / life)
            // Each particle carries its own random stream, as upstream's do.
            rng.append(Self.nextUInt(&state))
        }
    }

    /// Moves the cube to `centre` and every particle on by `delta` seconds (upstream's
    /// `particle_update_vert_shader.glsl`).
    public mutating func step(_ delta: Float, centre newCentre: SIMD3<Float>) {
        centre = newCentre
        guard delta > 0 else { return }
        let dt = Self.clampedDelta(delta)
        let motion = motion
        let halfWidth = halfWidth
        let width = 2 * halfWidth
        let damping = exp(-motion.drag * dt)
        let accel = motion.acceleration * dt
        positions.withUnsafeMutableBufferPointer { pos in
            velocities.withUnsafeMutableBufferPointer { vel in
                ages.withUnsafeMutableBufferPointer { age in
                    inverseLives.withUnsafeMutableBufferPointer { invLife in
                        rng.withUnsafeMutableBufferPointer { rng in
                            for i in 0..<pos.count {
                                var a = age[i] + dt * invLife[i]
                                if a >= 1 {
                                    // Born again, partway into the new life by however much the old one overran.
                                    var s = rng[i]
                                    pos[i] = newCentre + Self.pointInUnitCube(&s) * halfWidth
                                    vel[i] = motion.velocity + Self.gaussian3(&s) * motion.velocitySpread
                                    let newInv = 1 / (motion.minLife + Self.unitRandom(&s) * (motion.maxLife - motion.minLife))
                                    a = min((a - 1) * (newInv / invLife[i]), 0.999)
                                    invLife[i] = newInv
                                    rng[i] = s
                                } else {
                                    // Semi-implicit Euler, as upstream.
                                    let v = (vel[i] + accel) * damping
                                    vel[i] = v
                                    pos[i] = newCentre + Self.wrap(pos[i] + v * dt - newCentre, width: width)
                                }
                                age[i] = a
                            }
                        }
                    }
                }
            }
        }
    }

    /// For `PrecipitationGPU`, which starts from this field's particles.
    func inverseLifeForGPU(_ i: Int) -> Float { inverseLives[i] }
    func rngStateForGPU(_ i: Int) -> UInt32 { rng[i] }

    /// The step's length as `step` takes it: a long pause (the app in the background) would
    /// wrap everything, so a quarter second at most.
    public static func clampedDelta(_ delta: Float) -> Float { min(max(delta, 0), 0.25) }

    // MARK: - Random numbers (upstream's shader versions)

    /// PCG hash, as `rngNextUInt` upstream.
    static func nextUInt(_ state: inout UInt32) -> UInt32 {
        state = state &* 747_796_405 &+ 2_891_336_453
        let word = ((state >> ((state >> 28) &+ 4)) ^ state) &* 277_803_737
        return (word >> 22) ^ word
    }

    /// 0 up to but not including 1.
    static func unitRandom(_ state: inout UInt32) -> Float {
        Float(nextUInt(&state) >> 8) * (1 / 16_777_216)
    }

    static func pointInUnitCube(_ state: inout UInt32) -> SIMD3<Float> {
        let x = unitRandom(&state) * 2 - 1
        let y = unitRandom(&state) * 2 - 1
        let z = unitRandom(&state) * 2 - 1
        return SIMD3(x, y, z)
    }

    /// About normal, mean 0 and standard deviation 1: four uniforms summed (Irwin-Hall).
    static func gaussian(_ state: inout UInt32) -> Float {
        let sum = unitRandom(&state) + unitRandom(&state) + unitRandom(&state) + unitRandom(&state)
        return (sum - 2) * 1.732_050_8
    }

    static func gaussian3(_ state: inout UInt32) -> SIMD3<Float> {
        let x = gaussian(&state)
        let y = gaussian(&state)
        let z = gaussian(&state)
        return SIMD3(x, y, z)
    }

    /// Each component into -width/2 ..< width/2.
    static func wrap(_ v: SIMD3<Float>, width: Float) -> SIMD3<Float> {
        v - (v / width + 0.5).rounded(.down) * width
    }
}

/// How much precipitation a phone draws: upstream's density of particles, in a smaller cube.
/// Upstream's default snow is 10,000 flakes in a 40 m cube. Flakes 4 cm across are about a
/// pixel by 12 m away, so the phone fills a 24 m cube at the same density (about 2,200 flakes)
/// and leaves out the far ones nobody would see.
public enum PrecipitationBudget {
    /// The largest half-width the phone simulates, in metres.
    public static let maxHalfWidth: Float = 12
    /// The most particles the phone simulates, whatever a world asks for.
    public static let maxParticles = 6_000
    /// Share of the particles drawn while the phone is warm (any thermal state above Nominal).
    public static let warmShare: Float = 0.5
    /// How many times the world's size the phone draws each particle. At the world's own size
    /// (upstream's 2 cm snow, soft-edged) the flakes all but vanished against the white plaza
    /// and the sky on the phone, with no flakes beyond 12 m to add up, so the
    /// flakes are bigger rather than the cube deeper.
    public static let sizeScale: Float = 1.75

    /// Particles and half-width for these settings.
    public static func plan(_ p: ParticleParams) -> (count: Int, halfWidth: Float) {
        let wanted = max(Int(p.particleCount), 0)
        let radius = p.emitRadius
        guard radius > 0, wanted > 0 else { return (0, max(radius, 0)) }
        let halfWidth = min(radius, maxHalfWidth)
        let share = pow(halfWidth / radius, 3)
        let count = min(max(Int((Float(wanted) * share).rounded()), 1), maxParticles)
        return (count, halfWidth)
    }
}
