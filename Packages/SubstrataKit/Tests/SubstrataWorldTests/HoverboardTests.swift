import Foundation
import simd
import Testing
@testable import SubstrataProtocol
@testable import SubstrataWorld

/// The hoverboard: summoned as a snowboard whose script hovers (servers only take upstream's
/// six models), drawn here with its own model, and ridden like a snowboard a little above the
/// ground.
@Suite("Hoverboards")
struct HoverboardTests {
    @Test func scriptHovers() throws {
        let script = try #require(VehicleScript(script: SummonedVehicle.hoverboard.script))
        #expect(script.kind == .snowboard)
        #expect(script.hovers)
        #expect(script.hoverHeight == 0.2)
        let snowboard = try #require(VehicleScript(script: SummonedVehicle.snowboard.script))
        #expect(!snowboard.hovers)
    }

    @Test func goesUpAsASnowboard() {
        let ob = SummonedVehicle.hoverboard.newObject(eyes: SIMD3(0, 0, 1.67), heading: 0)
        #expect(ob.modelURL == SummonedVehicle.snowboard.modelURL)
        #expect(ob.materials.count == 4)
        // Floating at its hover height.
        #expect(abs(ob.position.z - 0.2) < 1e-9)
    }

    @Test func isDrawnWithItsOwnModel() {
        let me = UserID(5)
        var ob = SummonedVehicle.hoverboard.newObject(eyes: .zero, heading: 0)
        ob.creatorID = me
        let drawn = SummonedVehicle.drawnLocally(ob)
        #expect(drawn.modelURL == SummonedVehicle.hoverboardModelURL)
        #expect(drawn.maxModelLODLevel == 0)
        #expect(SummonedVehicle.hoverboard.isSummoned(drawn, by: me))
        #expect(!SummonedVehicle.snowboard.isSummoned(drawn, by: me))

        var board = SummonedVehicle.snowboard.newObject(eyes: .zero, heading: 0)
        board.creatorID = me
        #expect(SummonedVehicle.drawnLocally(board) == board)
        #expect(SummonedVehicle.snowboard.isSummoned(board, by: me))
        #expect(!SummonedVehicle.hoverboard.isSummoned(board, by: me))

        // The world holds it as drawn.
        var world = WorldState()
        ob.uid = UID(7)
        world.apply(.objectCreated(ob))
        #expect(world.objects[UID(7)]?.modelURL == SummonedVehicle.hoverboardModelURL)
    }

    @Test func bundlesItsModel() throws {
        let bytes = try #require(SummonedVehicle.hoverboardModelFile)
        #expect(bytes.count > 1000)
        // The .bmesh magic number.
        #expect(bytes.prefix(4) == [0x2F, 0x13, 0xBE, 0x00])
    }

    static func board(ground: @escaping (Double, Double) -> Double = { _, _ in 0 }) throws -> SnowboardMotion {
        let script = try #require(VehicleScript(script: SummonedVehicle.hoverboard.script))
        return SnowboardMotion(uid: UID(99), script: script, position: SIMD3(0, 0, 0.2),
                               rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), ground: ground)
    }

    @Test func floatsAndBobs() throws {
        var board = try Self.board()
        var lowest = Double.infinity, highest = -Double.infinity
        for _ in 0 ..< 240 {
            board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil)
            lowest = min(lowest, board.position.z)
            highest = max(highest, board.position.z)
        }
        #expect(board.speed > 1)
        #expect(lowest > 0.2 - SnowboardMotion.bobHeight - 1e-6)
        #expect(highest < 0.2 + SnowboardMotion.bobHeight + 1e-6)
        #expect(highest - lowest > SnowboardMotion.bobHeight)
        #expect(board.floorBelow == 0)
    }

    @Test func followsTheGroundUpASlope() throws {
        let slope: (Double, Double) -> Double = { _, y in max(y, 0) * 0.1 }
        var board = try Self.board(ground: slope)
        for _ in 0 ..< 240 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: slope, objects: nil) }
        let above = board.position.z - board.bob - slope(board.position.x, board.position.y)
        #expect(abs(above - 0.2) < 0.03)
    }

    @Test func skimsTheWater() throws {
        let seabed: (Double, Double) -> Double = { _, _ in -3 }
        var board = try Self.board(ground: seabed)
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: seabed, objects: nil, waterZ: 0) }
        #expect(abs(board.position.z - board.bob - 0.2) < 1e-6)
    }

    /// Back on the stick brakes, then rides it backwards.
    @Test func ridesBackwards() throws {
        var board = try Self.board()
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        #expect(board.forwardSpeed > 1)
        for _ in 0 ..< 240 { board.step(dt: 1.0 / 60, push: -1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        #expect(board.forwardSpeed < -1)
    }

    /// Unlike a snowboard, it turns on the spot, so it can be pointed away from a wall.
    @Test func pivotsStandingStill() throws {
        var board = try Self.board()
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 0, steer: 1, ground: { _, _ in 0 }, objects: nil) }
        #expect(board.yaw < -0.3)
    }

    @Test func jumpsAndKickflips() throws {
        var board = try Self.board()
        board.step(dt: 1.0 / 60, push: 0, steer: 0, ground: { _, _ in 0 }, objects: nil)
        let jumped = board.jump(kickflip: true)
        let jumpedAgain = board.jump()
        #expect(jumped)
        #expect(!jumpedAgain)
        var highest = 0.0, flipped = false
        for _ in 0 ..< 120 {
            board.step(dt: 1.0 / 60, push: 0, steer: 0, ground: { _, _ in 0 }, objects: nil)
            highest = max(highest, board.position.z)
            if let p = board.kickflipProgress, p > 0.4, p < 0.6 {
                // Upside down halfway.
                let up = board.boardRotation.act(board.rotation.inverse.act(SIMD3<Double>(0, 0, 1)))
                flipped = flipped || up.z < -0.9
            }
        }
        #expect(highest > 0.2 + 0.6)
        #expect(flipped)
        #expect(board.onGround)
        #expect(board.kickflipProgress == nil)
        #expect(board.flip == 0)
    }

    /// Carving, the board banks onto its inside edge and the rider leans with it, as desktop;
    /// riding straight again, both come level.
    @Test func leansIntoTurns() throws {
        var board = try Self.board()
        for _ in 0 ..< 180 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        #expect(abs(board.bank) < 0.01)
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 1, steer: 1, ground: { _, _ in 0 }, objects: nil) }
        // Turning right: the board's top tips to its right, into the turn.
        #expect(board.bank > 0.2)
        #expect(board.riderLean >= -0.01)
        let right = SIMD3(board.along.y, -board.along.x, 0)
        let up = board.riderRotation.act(board.rotation.inverse.act(SIMD3<Double>(0, 0, 1)))
        #expect(simd_dot(up, right) > 0.2)
        let seatUp = board.seat(0).rotation.act(SIMD3<Double>(0, 0, 1))
        #expect(simd_dot(seatUp, right) > 0.2)
        for _ in 0 ..< 180 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        #expect(abs(board.bank) < 0.05)
        #expect(abs(board.riderLean) < 0.05)
    }

    /// Holding Jump charges a higher jump, and Kickflip in the air flips the board there.
    @Test func chargedJumpGoesHigherAndFlipsInTheAir() throws {
        func highest(charge: Double, flipAfter: Int?) throws -> (height: Double, flipped: Bool, flipStarted: Bool) {
            var board = try Self.board()
            board.step(dt: 1.0 / 60, push: 0, steer: 0, ground: { _, _ in 0 }, objects: nil)
            let jumped = board.jump(charge: charge)
            var top = 0.0, flipped = false, started = false
            for frame in 0 ..< 180 {
                if frame == flipAfter {
                    started = board.jump(kickflip: true)
                }
                board.step(dt: 1.0 / 60, push: 0, steer: 0, ground: { _, _ in 0 }, objects: nil)
                top = max(top, board.position.z)
                flipped = flipped || board.kickflipProgress != nil
            }
            return (jumped ? top : 0, flipped, started)
        }
        let plain = try highest(charge: 0, flipAfter: nil)
        let charged = try highest(charge: 1, flipAfter: 10)
        #expect(charged.height > plain.height + 1)
        #expect(!plain.flipped)
        #expect(charged.flipStarted)
        #expect(charged.flipped)
    }

    /// Brushing past a wall slides along it rather than sticking.
    @Test func slidesAlongWalls() throws {
        // The board (nose along -x unturned) heads a little to +y, into a wall along x.
        let world = CollisionTests.world([(SIMD3(-60, 0.4, -1), SIMD3(60, 0.9, 3))])
        let script = try #require(VehicleScript(script: SummonedVehicle.hoverboard.script))
        var board = SnowboardMotion(uid: UID(99), script: script, position: SIMD3(0, 0, 0.2),
                                    rotation: simd_quatd(angle: -0.2, axis: SIMD3(0, 0, 1)), ground: { _, _ in 0 })
        #expect(board.along.y > 0.1)
        for _ in 0 ..< 300 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: world) }
        #expect(board.position.y < 0.4)
        #expect(board.position.x < -3)
    }
}
