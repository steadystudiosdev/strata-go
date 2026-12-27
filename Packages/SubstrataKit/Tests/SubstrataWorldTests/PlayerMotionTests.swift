import Foundation
import Testing
@testable import SubstrataWorld

@Suite("Player motion")
struct PlayerMotionTests {
    static func flat(_ x: Double, _ y: Double) -> Double { 10 }

    /// Steps for `seconds` at 60 fps.
    static func run(_ p: inout PlayerMotion, seconds: Double, move: SIMD2<Double> = .zero, run: Bool = false,
                    ground: ((Double, Double) -> Double)? = flat) {
        for _ in 0 ..< Int(seconds * 60) { p.step(dt: 1.0 / 60, move: move, run: run, groundHeight: ground) }
    }

    @Test func fallsOntoTheGroundAndStands() {
        var p = PlayerMotion(position: SIMD3(0, 0, 30))
        Self.run(&p, seconds: 3)
        #expect(p.onGround)
        #expect(abs(p.position.z - (10 + PlayerMotion.eyeHeight)) < 1e-9)
        #expect(p.animState == PlayerMotion.animStateMoveImpulseZero)
    }

    @Test func walksAndRunsAtUpstreamSpeeds() {
        var p = PlayerMotion(position: SIMD3(0, 0, 11.67), heading: .pi / 2) // facing +y
        Self.run(&p, seconds: 0.1)
        let start = p.position
        Self.run(&p, seconds: 1, move: SIMD2(1, 0))
        #expect(abs(p.position.y - start.y - 3) < 0.01)
        #expect(abs(p.position.x - start.x) < 1e-9)
        #expect(p.animState == 0)
        let before = p.position
        Self.run(&p, seconds: 1, move: SIMD2(0, 1), run: true) // right of +y is +x
        #expect(abs(p.position.x - before.x - 15) < 0.01)
    }

    @Test func diagonalInputIsNoFaster() {
        var p = PlayerMotion(position: SIMD3(0, 0, 11.67))
        Self.run(&p, seconds: 0.1)
        let start = p.position
        Self.run(&p, seconds: 1, move: SIMD2(1, 1))
        let d = p.position - start
        #expect(abs((d * d).sum().squareRoot() - 3) < 0.01)
    }

    @Test func jumpsAndLands() {
        var p = PlayerMotion(position: SIMD3(0, 0, 11.67))
        Self.run(&p, seconds: 0.1)
        p.jump()
        var highest = p.position.z
        for _ in 0 ..< 120 {
            p.step(dt: 1.0 / 60, move: .zero, run: false, groundHeight: Self.flat)
            highest = max(highest, p.position.z)
            if !p.onGround { #expect(p.animState & PlayerMotion.animStateInAir != 0) }
        }
        // v²/2g = 4.5² / 19.62 ≈ 1.03 m, a little more in 60 steps a second.
        #expect(abs(highest - 11.67 - 1.05) < 0.05)
        #expect(p.onGround)
    }

    @Test func followsTheGroundDownhillWithoutHopping() {
        let slope: (Double, Double) -> Double = { x, _ in -x * 0.2 }
        var p = PlayerMotion(position: SIMD3(0, 0, PlayerMotion.eyeHeight))
        Self.run(&p, seconds: 0.1, ground: slope)
        for _ in 0 ..< 120 {
            p.step(dt: 1.0 / 60, move: SIMD2(1, 0), run: false, groundHeight: slope)
            #expect(p.onGround)
        }
        #expect(abs(p.feet.z - slope(p.position.x, 0)) < 1e-9)
    }

    @Test func withoutGroundItDoesNotFall() {
        var p = PlayerMotion(position: SIMD3(0, 0, 50))
        Self.run(&p, seconds: 2, ground: nil)
        #expect(p.position.z == 50)
    }

    // MARK: Flying

    static func fly(_ p: inout PlayerMotion, seconds: Double, move: SIMD2<Double> = .zero, vertical: Double = 0) {
        let around = PlayerMotion.Surroundings(groundHeight: flat)
        for _ in 0 ..< Int(seconds * 60) {
            p.step(dt: 1.0 / 60, move: move, run: false, vertical: vertical, surroundings: around)
        }
    }

    @Test func flyingHasNoGravity() {
        var p = PlayerMotion(position: SIMD3(0, 0, 30))
        p.flying = true
        Self.fly(&p, seconds: 2)
        #expect(abs(p.position.z - 30) < 1e-9)
        #expect(!p.onGround)
        #expect(p.animState == PlayerMotion.animStateInAir | PlayerMotion.animStateFlying | PlayerMotion.animStateMoveImpulseZero)
    }

    @Test func flyingUpSpeedsUpThenSlowsToAStop() {
        var p = PlayerMotion(position: SIMD3(0, 0, 11.67))
        p.flying = true
        // Upstream: speeding up at 3 × 3 m/s² while held.
        Self.fly(&p, seconds: 1, vertical: 1)
        #expect(abs(p.velocity.z - 9) < 0.3)
        #expect(p.position.z > 11.67 + 4)
        #expect(p.animState & PlayerMotion.animStateMoveImpulseZero == 0)
        // Let go, and the speed falls away by e^-2t.
        Self.fly(&p, seconds: 3)
        #expect(abs(p.velocity.z) < 0.1)
    }

    @Test func flyingForwardsFollowsTheView() {
        var p = PlayerMotion(position: SIMD3(0, 0, 20))
        p.flying = true
        p.pitch = .pi / 6
        Self.fly(&p, seconds: 1, move: SIMD2(1, 0))
        let d = p.position - SIMD3(0, 0, 20)
        #expect(d.x > 0)
        #expect(abs(d.z / d.x - tan(Double.pi / 6)) < 0.01)
        #expect(abs(d.y) < 1e-9)
    }

    @Test func flyingDownStopsAtTheGround() {
        var p = PlayerMotion(position: SIMD3(0, 0, 14))
        p.flying = true
        Self.fly(&p, seconds: 3, vertical: -1)
        #expect(abs(p.feet.z - 10) < 1e-9)
        #expect(p.onGround)
        #expect(p.animState & PlayerMotion.animStateFlying != 0)
        // Landing (flying off) and walking on as before.
        p.flying = false
        Self.run(&p, seconds: 0.5)
        #expect(p.onGround)
        #expect(abs(p.feet.z - 10) < 1e-9)
    }

    @Test func upAndDownDoNothingWhenWalking() {
        var p = PlayerMotion(position: SIMD3(0, 0, 11.67))
        Self.run(&p, seconds: 0.1)
        Self.fly(&p, seconds: 1, vertical: 1)
        #expect(abs(p.feet.z - 10) < 1e-9)
        #expect(p.animState == PlayerMotion.animStateMoveImpulseZero)
    }
}
