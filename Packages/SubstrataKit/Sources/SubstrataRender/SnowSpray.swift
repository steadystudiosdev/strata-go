import Foundation
import simd
import SubstrataWorld

/// The snow a board throws up (`SnowboardMotion.spray`): flakes that fly off, slow in the air,
/// fall, grow and fade, after upstream's carve particles. Upstream has up to 8,192 fine ones;
/// a phone gets fewer and bigger. In the world's coordinates less `origin`, z up. No RealityKit, so it tests
/// anywhere; `SnowSprayEntity` draws it.
public struct SnowSpray: Sendable {
    public struct Flake: Sendable, Equatable {
        public var position: SIMD3<Float>
        public var velocity: SIMD3<Float>
        /// 0 to 1.
        public var age: Float = 0
        public var life: Float
    }

    public private(set) var flakes: [Flake] = []
    /// Parts of a flake owed from the last step.
    private var owed: Float = 0
    private var rng: UInt32 = 0x9E37_79B9

    /// The most there can be at once, a second's worth at full spray, and in one landing.
    public static let most = 700
    static let perSecond: Float = 850
    static let perLanding: Float = 70
    /// Upstream's lives, 0.4 to 1.4 s, a little shorter.
    static let life: ClosedRange<Float> = 0.35 ... 1.1
    static let drag: Float = 1
    /// Radius when thrown and at the end, metres.
    static let startRadius: Float = 0.022
    static let endRadius: Float = 0.085

    public init() {}

    private mutating func random() -> Float {
        // xorshift32
        rng ^= rng << 13
        rng ^= rng >> 17
        rng ^= rng << 5
        return Float(rng >> 8) / Float(1 << 24)
    }

    /// A random direction and length within a unit ball.
    private mutating func randomInBall() -> SIMD3<Float> {
        for _ in 0 ..< 8 {
            let v = SIMD3(random(), random(), random()) * 2 - 1
            if simd_length_squared(v) <= 1 { return v }
        }
        return .zero
    }

    /// Moves the flakes on by `dt` seconds, then adds what `sprays` throw up.
    public mutating func step(_ dt: Float, sprays: [SnowboardMotion.Spray], origin: SIMD3<Double>) {
        guard dt > 0, dt.isFinite else { return }
        let slow = exp(-Self.drag * dt)
        for i in flakes.indices {
            flakes[i].velocity = flakes[i].velocity * slow + SIMD3(0, 0, -9.81 * dt)
            flakes[i].position += flakes[i].velocity * dt
            flakes[i].age += dt / flakes[i].life
        }
        flakes.removeAll { $0.age >= 1 }
        for spray in sprays {
            owed += Float(spray.rate) * Self.perSecond * dt
            let count = Int(owed)
            owed -= Float(count)
            throwUp(count + Int(Float(spray.burst) * Self.perLanding), of: spray, over: dt, origin: origin)
        }
    }

    private mutating func throwUp(_ count: Int, of spray: SnowboardMotion.Spray, over dt: Float, origin: SIMD3<Double>) {
        let centre = SIMD3<Float>(spray.centre - origin), half = SIMD3<Float>(spray.halfLine)
        let velocity = SIMD3<Float>(spray.velocity), spread = Float(spray.spread)
        guard centre.x.isFinite, centre.y.isFinite, centre.z.isFinite, velocity.x.isFinite else { return }
        for _ in 0 ..< min(count, Self.most - flakes.count) {
            let v = velocity + randomInBall() * spread
            // Thrown at some moment in the step, so a fast board leaves a stream, not clumps.
            let since = random() * dt
            let at = centre + half * (random() * 2 - 1) + randomInBall() * 0.03 - velocity * since * 0.5
            flakes.append(Flake(position: at, velocity: v, life: Self.life.lowerBound + random() * (Self.life.upperBound - Self.life.lowerBound)))
        }
    }
}
