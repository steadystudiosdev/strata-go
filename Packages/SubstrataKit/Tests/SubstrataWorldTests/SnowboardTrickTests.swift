import Foundation
import simd
import Testing
@testable import SubstrataProtocol
@testable import SubstrataWorld

/// The summoned snowboard's jumps, tricks, crouch and spray.
@Suite("Snowboard tricks")
struct SnowboardTrickTests {
    static let flat: @Sendable (Double, Double) -> Double = { _, _ in 0 }

    static func board(ground: @escaping (Double, Double) -> Double = flat) throws -> SnowboardMotion {
        let ob = SummonedVehicle.snowboard.newObject(eyes: SIMD3(0, 0, 1.67), heading: 0)
        let script = try #require(VehicleScript(script: ob.script))
        return SnowboardMotion(uid: UID(99), script: script, position: SIMD3(0, 0, 0.25), rotation: ob.orientation,
                               size: BoardSize(ob, script: script), ground: ground)
    }

    static func ride(_ board: inout SnowboardMotion, seconds: Double, push: Double = 0, steer: Double = 0, rate: Double = 60,
                     over ground: @escaping (Double, Double) -> Double = flat, each: ((SnowboardMotion) -> Void)? = nil) {
        for _ in 0 ..< Int((seconds * rate).rounded()) {
            board.step(dt: 1 / rate, push: push, steer: steer, ground: ground, objects: nil)
            each?(board)
        }
    }

    static func up(_ board: SnowboardMotion) -> SIMD3<Double> {
        board.boardRotation.act(board.script.modelToYForwards.inverse.act(SIMD3(0, 0, 1)))
    }

    @Test func liesWithItsBaseOnTheSnow() throws {
        var board = try Self.board()
        #expect(abs(board.size.halfLength - 0.951) < 0.001)
        Self.ride(&board, seconds: 0.1)
        #expect(abs(board.position.z - board.size.bottom - 0.01) < 1e-9)
        #expect(Self.up(board).z > 0.9999)
    }

    /// At any frame rate: a jump's first step used to land again at 60 or more a second.
    @Test(arguments: [30.0, 60, 120])
    func jumpsHigherTheLongerItIsHeld(rate: Double) throws {
        func highest(_ charge: Double) throws -> Double {
            var board = try Self.board()
            Self.ride(&board, seconds: 0.1, rate: rate)
            let jumped = board.jump(charge: charge)
            #expect(jumped)
            var top = 0.0
            Self.ride(&board, seconds: 2, rate: rate, each: { top = max(top, $0.position.z) })
            #expect(board.onGround)
            return top
        }
        let tap = try highest(0), held = try highest(1)
        #expect(tap > 0.6)
        #expect(held > tap + 0.7)
    }

    @Test func backflipGoesOverBackwardsAndLandsUpright() throws {
        var board = try Self.board()
        Self.ride(&board, seconds: 2, push: 1)
        let along = board.along
        let started = board.start(.backflip, ground: Self.flat, objects: nil)
        #expect(started)
        let again = board.start(.backflip, ground: Self.flat, objects: nil)
        #expect(!again)
        var lowest = 1.0, noseUpFirst: Bool?, lowestTip = Double.infinity
        Self.ride(&board, seconds: 1.5, each: { b in
            let up = Self.up(b)
            lowest = min(lowest, up.z)
            let nose = b.boardRotation.act(b.script.modelToYForwards.inverse.act(SIMD3<Double>(0, 1, 0)))
            if noseUpFirst == nil, abs(nose.z) > 0.3 { noseUpFirst = nose.z > 0 }
            for end in [-1.0, 1] { lowestTip = min(lowestTip, b.drawnPosition.z + nose.z * end * b.size.halfLength) }
            // The rider goes round with the board.
            let seatUp = b.seat(0).rotation.act(SIMD3<Double>(0, 0, 1))
            #expect(simd_distance(seatUp, up) < 0.01)
        })
        #expect(lowest < -0.99)
        #expect(noseUpFirst == true)
        // Its ends clear the snow.
        #expect(lowestTip > 0)
        #expect(board.onGround && board.backflip == nil)
        #expect(Self.up(board).z > 0.999)
        #expect(simd_distance(board.along, along) < 1e-9)
    }

    @Test func turnsWholeWayRoundInTheAir() throws {
        for steer in [-1.0, 0, 1] {
            var board = try Self.board()
            Self.ride(&board, seconds: 2, push: 1)
            Self.ride(&board, seconds: 0.2, push: 1, steer: steer)
            let jumped = board.jump()
            #expect(jumped)
            Self.ride(&board, seconds: 0.1)
            let started = board.start(.spin360, ground: Self.flat, objects: nil)
            #expect(started)
            var turned = 0.0, last = board.airTurn
            Self.ride(&board, seconds: 1.2, each: { b in
                let step = b.airTurn * last.inverse
                turned += remainder(2 * atan2(step.imag.z, step.real), 2 * .pi)
                last = b.airTurn
                #expect(Self.up(b).z > 0.7)
            })
            // The way it steers, else clockwise.
            #expect(abs(turned - (steer < 0 ? 2 : -2) * .pi) < 1e-6)
            #expect(board.spin == nil && board.onGround)
        }
    }

    @Test func wontStartATrickTooLateToLand() throws {
        var board = try Self.board()
        Self.ride(&board, seconds: 0.1)
        board.jump()
        Self.ride(&board, seconds: 0.7)
        #expect(!board.onGround)
        let flips = board.start(.backflip, ground: Self.flat, objects: nil)
        #expect(!flips)
        #expect(board.backflip == nil)
    }

    @Test func grabsOnlyInTheAirAndLetsGoToLand() throws {
        var board = try Self.board()
        board.wantsGrab = true
        Self.ride(&board, seconds: 0.5, push: 1)
        #expect(board.grab == 0)
        board.jump(charge: 1)
        var most = 0.0, landing = 1.0
        Self.ride(&board, seconds: 2, each: { b in
            most = max(most, b.grab)
            if b.landedAt > 0 { landing = b.grab }
        })
        #expect(most > 0.95)
        #expect(landing < 0.35)
        #expect(board.grab == 0)
        // Pulled up to the rider, then back on the snow.
        #expect(abs(board.drawnPosition.z - board.position.z) < 1e-9)
    }

    @Test func crouchesWithSpeedTurnsAndLandings() throws {
        var board = try Self.board()
        Self.ride(&board, seconds: 0.5)
        let still = board.crouch
        Self.ride(&board, seconds: 4, push: 1)
        let fast = board.crouch
        Self.ride(&board, seconds: 0.7, push: 1, steer: 1)
        let turning = board.crouch
        #expect(still < fast - 0.2)
        #expect(fast < turning - 0.15)
        #expect(board.bank > 0.3)
        var landed = try Self.board()
        landed.jump(charge: 1)
        var deepest = 0.0
        Self.ride(&landed, seconds: 2, each: { if $0.onGround { deepest = max(deepest, $0.crouch) } })
        #expect(deepest > still + 0.3)
        Self.ride(&landed, seconds: 2)
        #expect(abs(landed.crouch - still) < 0.02)
    }

    @Test func liesAlongSlopesAndLeavesRamps() throws {
        let hill: (Double, Double) -> Double = { x, y in -0.4 * x }
        var down = try Self.board(ground: hill)
        Self.ride(&down, seconds: 1, over: hill)
        #expect(simd_dot(Self.up(down), simd_normalize(SIMD3(0.4, 0, 1))) > 0.99)

        // Got off and on again there, it lies the same way, not twice as steep.
        var again = SnowboardMotion(uid: UID(99), script: down.script, position: down.position, rotation: down.boardRotation,
                                    size: down.size, ground: hill)
        #expect(Self.up(again).z > 0.9999)
        Self.ride(&again, seconds: 1, over: hill)
        #expect(simd_distance(Self.up(again), Self.up(down)) < 0.01)

        // A kicker along the way it rides, 5 m on, 1 m high.
        var board = try Self.board()
        let along = board.along
        let ramp: (Double, Double) -> Double = { x, y in
            let d = x * along.x + y * along.y
            return d > 8 && d < 12 ? (d - 8) * 0.3 : 0
        }
        var top = 0.0, left = false
        Self.ride(&board, seconds: 5, push: 1, over: ramp, each: { b in
            top = max(top, b.position.z)
            left = left || b.airTime > 0.3
        })
        #expect(left)
        #expect(top > 1.3)
        #expect(board.onGround)
    }

    @Test func throwsSnowOutOfTheTurn() throws {
        var board = try Self.board()
        #expect(board.spray(onSnow: true).isEmpty)
        Self.ride(&board, seconds: 4, push: 1)
        // Straight on: only a little powder, and none off snow.
        #expect(board.spray(onSnow: false).isEmpty)
        let powder = board.spray(onSnow: true)
        #expect(powder.count == 1)
        Self.ride(&board, seconds: 0.7, push: 1, steer: 1)
        let carve = try #require(board.spray(onSnow: false).first)
        #expect(carve.rate > 0.3)
        // Turning right on the right edge, it flies off to the left.
        let right = SIMD3(board.along.y, -board.along.x, 0)
        #expect(simd_dot(carve.centre - board.position, right) > 0.1)
        #expect(simd_dot(carve.velocity - SIMD3(board.groundVelocity.x, board.groundVelocity.y, 0), right) < -1)
        #expect(carve.velocity.z > 0)
        // None in the air.
        board.jump()
        Self.ride(&board, seconds: 0.1)
        #expect(board.spray(onSnow: true).isEmpty)
    }

    /// Others see the lean from what we send of the board.
    @Test func othersLeanAsWeDo() throws {
        var board = try Self.board()
        Self.ride(&board, seconds: 4, push: 1)
        Self.ride(&board, seconds: 1, push: 1, steer: 1)
        let seen = SnowboardMotion.rider(on: board.transform(at: 0), script: board.script)
        #expect(abs(seen.bank - board.bank) < 0.02)
        #expect(abs(seen.lean - board.riderLean) < 0.1)
        #expect(seen.noseLeads)
    }

    /// A hoverboard keeps its own ride: no snowboard tricks, crouch or spray.
    @Test func hoverboardsAreUnchanged() throws {
        var board = try HoverboardTests.board()
        let started = board.start(.backflip, ground: Self.flat, objects: nil)
        #expect(!started)
        #expect(board.spray(onSnow: true).isEmpty)
        #expect(board.drawnPosition == board.position)
    }
}
