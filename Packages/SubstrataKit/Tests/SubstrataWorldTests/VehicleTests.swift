import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

/// Vehicle scripts read as upstream reads them, and driving a boat.
@Suite("Vehicles")
struct VehicleTests {
    /// Upstream's summoned jet ski (resources/summoned_jet_ski_script.xml), trimmed.
    static let jetSki = """
    <?xml version="1.0" encoding="utf-8"?>
    <script>
        <boat>
            <model_to_y_forwards_rot_1>0 0 1.57079</model_to_y_forwards_rot_1>
            <thrust_force>2000</thrust_force>
            <propellor_point_os>-2.0 0 -0.2</propellor_point_os>
            <!--right side front -->
            <splash_point>
                <point_os>0.7 -0.6 -0.1</point_os>
                <right_sign>1.0</right_sign>
            </splash_point>
            <seat>
                <seat_position>-0.3 0.0 0.85</seat_position>
                <upper_body_rot_angle>-0.5</upper_body_rot_angle>
                <left_hand_hold_point_os>0.35 0.36 0.91</left_hand_hold_point_os>
            </seat>
            <seat>
                <seat_position>-0.8 0.0 0.85</seat_position>
            </seat>
        </boat>
    </script>
    """

    @Test func readsTheJetSki() throws {
        let script = try #require(VehicleScript(script: Self.jetSki))
        #expect(script.kind == .boat)
        #expect(script.seats == [SIMD3(-0.3, 0, 0.85), SIMD3(-0.8, 0, 0.85)])
        #expect(script.thrustForce == 2000)
        #expect(script.propellerPoint == SIMD3(-2, 0, -0.2))
        // The model faces +x: a quarter turn takes that to +y.
        let forwards = script.modelToYForwards.act(SIMD3<Double>(1, 0, 0))
        #expect(simd_distance(forwards, SIMD3(0, 1, 0)) < 1e-4)
    }

    /// Riders hold the handlebars where each seat says: the driver's left hand here, the
    /// passenger's hands nowhere.
    @Test func readsHandHolds() throws {
        let script = try #require(VehicleScript(script: Self.jetSki))
        #expect(script.handHolds == [VehicleScript.HandHolds(left: SIMD3(0.35, 0.36, 0.91)), VehicleScript.HandHolds()])
        let held = script.handHolds(0, position: SIMD3(10, 20, 1), rotation: simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        #expect(simd_distance(try #require(held.left), SIMD3(9.64, 20.35, 1.91)) < 1e-4)
        #expect(held.right == nil)
        #expect(script.handHolds(5, position: .zero, rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)) == VehicleScript.HandHolds())
    }

    @Test func otherScriptsAreNotVehicles() {
        #expect(VehicleScript(script: "") == nil)
        #expect(VehicleScript(script: "function onUserUsedObject(a, o) end") == nil)
        #expect(VehicleScript(script: "<script><follow_path></follow_path></script>") == nil)
        // A vehicle needs a seat.
        #expect(VehicleScript(script: "<script><boat></boat></script>") == nil)
        #expect(VehicleScript(script: "<script><hover_car><seat><seat_position>0 0 1</seat_position></seat></hover_car></script>")?.kind == .hoverCar)
    }

    @Test func seatsTurnWithTheVehicle() throws {
        let script = try #require(VehicleScript(script: Self.jetSki))
        // Turned a quarter turn about z: the model's +x (forwards) now points along +y.
        let seat = script.seatToWorld(0, position: SIMD3(10, 20, 1), rotation: simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        #expect(simd_distance(seat.position, SIMD3(10, 19.7, 1.85)) < 1e-4)
        // Seat space faces +y: in the world, the way the jet ski points.
        #expect(simd_distance(seat.rotation.act(SIMD3<Double>(0, 1, 0)), SIMD3(0, 1, 0)) < 1e-4)
        #expect(simd_distance(seat.rotation.act(SIMD3<Double>(0, 0, 1)), SIMD3(0, 0, 1)) < 1e-4)
    }

    @Test func usingAVehicleRidesIt() {
        var ob = WorldObject(uid: UID(1))
        ob.script = Self.jetSki
        ob.targetURL = "https://example.com"
        #expect(ObjectUse(ob) == .ride)
    }

    static func jetSki(at position: SIMD3<Double> = .zero) throws -> BoatMotion {
        BoatMotion(uid: UID(99), script: try #require(VehicleScript(script: jetSki)), position: position,
                   rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
    }

    /// Deep water everywhere below x = 50, land beyond.
    static func ground(_ x: Double, _ y: Double) -> Double { x < 50 ? -10 : 5 }

    @Test func drivesForwardsToATopSpeedAndStopsAtTheShore() throws {
        var boat = try Self.jetSki()
        #expect(simd_distance(boat.forwards, SIMD2(1, 0)) < 1e-4) // The script turns by 1.57079, not quite π/2.
        for _ in 0 ..< 120 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, ground: Self.ground) }
        #expect(boat.position.x > 3)
        #expect(abs(boat.position.y) < 1e-3)
        #expect(boat.position.z == 0)
        for _ in 0 ..< 600 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, ground: Self.ground) }
        // Up against the shore, short of the land.
        #expect(boat.position.x < 50 && boat.position.x > 45)
        #expect(simd_length(boat.velocity) < 0.5)
    }

    @Test func reachesItsTopSpeed() throws {
        var boat = try Self.jetSki()
        for _ in 0 ..< 600 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0) }
        #expect(abs(simd_length(boat.velocity) - BoatMotion.topSpeed) < 0.5)
    }

    @Test func turnsOnlyWhenMoving() throws {
        var boat = try Self.jetSki()
        for _ in 0 ..< 60 { boat.step(dt: 1.0 / 60, throttle: 0, steer: 1, boost: false, waterZ: 0) }
        #expect(abs(boat.yaw) < 1e-9)
        for _ in 0 ..< 60 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 1, boost: false, waterZ: 0) }
        // Steering right turns clockwise seen from above.
        #expect(boat.yaw < -0.2)
        #expect(boat.position.y < 0)
    }

    @Test func doesNotMoveOnLand() throws {
        var boat = try Self.jetSki(at: SIMD3(60, 0, 5))
        for _ in 0 ..< 60 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, ground: Self.ground) }
        #expect(boat.position == SIMD3(60, 0, 5))
        #expect(!boat.afloat)
    }

    @Test func stopsAtWallsButCanLeaveThem() throws {
        let world = CollisionTests.world([(SIMD3(10, -10, -2), SIMD3(10.5, 10, 3))])
        var boat = try Self.jetSki()
        for _ in 0 ..< 600 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, objects: world) }
        #expect(boat.position.x < 10 - BoatMotion.hullRadius + 0.3)
        #expect(boat.position.x > 8)
        let stopped = boat.position.x
        for _ in 0 ..< 120 { boat.step(dt: 1.0 / 60, throttle: -1, steer: 0, boost: false, waterZ: 0, objects: world) }
        #expect(boat.position.x < stopped)
    }

    /// As upstream, only the propeller needs to be in the water: a jet ski over shallow
    /// ground, or floating on a solid water mesh or beside a jetty, still goes.
    @Test func drivesWhereverItsPropellerIsWet() throws {
        // Ground just under the water, and a solid flat "water" object at the surface.
        let world = CollisionTests.world([(SIMD3(-50, -50, -0.5), SIMD3(50, 50, 0))])
        var boat = try Self.jetSki(at: SIMD3(0, 0, 0.1))
        for _ in 0 ..< 120 {
            boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, ground: { _, _ in -0.2 }, objects: world)
        }
        #expect(boat.afloat)
        #expect(boat.position.x > 3)
    }

    @Test func slidesAlongAJetty() throws {
        // A jetty wall just beside the hull, along its course.
        let world = CollisionTests.world([(SIMD3(-50, 0.5, -2), SIMD3(50, 1, 1))])
        var boat = try Self.jetSki()
        for _ in 0 ..< 120 { boat.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: false, waterZ: 0, objects: world) }
        #expect(boat.position.x > 3)
    }

    @Test func tellsOthersWhereItIs() throws {
        var boat = try Self.jetSki(at: SIMD3(1, 2, 3))
        boat.step(dt: 0.1, throttle: 1, steer: 0, boost: false, waterZ: 5)
        let t = boat.transform(at: 42)
        #expect(t.uid == UID(99))
        #expect(t.position == boat.position)
        #expect(t.clientTime == 42)
        #expect(t.linearVelocity.x > 0)
        let (_, angle) = t.axisAngle
        #expect(abs(angle) < 1e-5)
    }
}

/// Others riding and driving, as upstream's ClientThread takes it in.
@Suite("Others' vehicles")
struct OthersVehicleTests {
    @Test func movesOnlyFromWhoeverSimulatesIt() {
        var world = WorldState(ownAvatarUID: UID(1))
        var ob = WorldObject(uid: UID(9))
        ob.physicsOwnerID = 5
        world.apply(.objectInitialSend(ob))
        var t = ObjectPhysicsTransform(uid: UID(9), position: SIMD3(1, 2, 3),
                                       rotation: ObjectPhysicsTransform.rotation(axis: SIMD3(0, 0, 1), angle: 0.5),
                                       senderAvatarUID: 6, clientTime: 1)
        #expect(world.apply(.objectPhysicsTransformUpdate(t)) == [])
        t.senderAvatarUID = 5
        #expect(world.apply(.objectPhysicsTransformUpdate(t)) == .objectMotion)
        #expect(world.objects[UID(9)]?.position == SIMD3(1, 2, 3))
        #expect(abs((world.objects[UID(9)]?.angle ?? 0) - 0.5) < 1e-5)
        #expect(world.objectMotion[UID(9)] == t)
        // Someone else takes over.
        world.apply(.objectPhysicsOwnershipTaken(UID(9), ownerAvatarUID: 6, globalTime: 2, renewal: false))
        #expect(world.objects[UID(9)]?.physicsOwnerID == 6)
        // Ours, coming back, is ignored.
        t.senderAvatarUID = 1
        t.position = .zero
        #expect(world.apply(.objectPhysicsTransformUpdate(t)) == [])
    }

    @Test func remembersWhoRidesWhat() {
        var world = WorldState(ownAvatarUID: UID(1))
        world.apply(.avatarIsHere(Avatar(uid: UID(5), name: "alice")))
        #expect(world.apply(.avatarEnteredVehicle(avatar: UID(5), vehicle: UID(9), seat: 0)) == .avatars)
        // Renewals change nothing.
        #expect(world.apply(.avatarEnteredVehicle(avatar: UID(5), vehicle: UID(9), seat: 0)) == [])
        #expect(world.avatarVehicles[UID(5)] == WorldState.Riding(vehicle: UID(9), seat: 0))
        #expect(world.apply(.avatarExitedVehicle(UID(5))) == .avatars)
        #expect(world.avatarVehicles.isEmpty)
        world.apply(.avatarEnteredVehicle(avatar: UID(5), vehicle: UID(9), seat: 1))
        world.apply(.avatarDestroyed(UID(5)))
        #expect(world.avatarVehicles.isEmpty)
    }
}

/// Riding a snowboard over the ground.
@Suite("Snowboards")
struct SnowboardTests {
    static let script = """
    <script><snowboard>
        <push_acceleration>3</push_acceleration>
        <seat><seat_position>0 0 0.1</seat_position></seat>
    </snowboard></script>
    """

    static func board(at position: SIMD3<Double> = SIMD3(0, 0, 0.05), ground: @escaping (Double, Double) -> Double = { _, _ in 0 }) throws -> SnowboardMotion {
        SnowboardMotion(uid: UID(99), script: try #require(VehicleScript(script: script)), position: position,
                        rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), ground: ground)
    }

    @Test func readsTheSnowboard() throws {
        let script = try #require(VehicleScript(script: Self.script))
        #expect(script.kind == .snowboard)
        #expect(script.seats == [SIMD3(0, 0, 0.1)])
        #expect(script.turnRate == 1.6)
    }

    /// The board's nose is its +y; the rider stands across it, facing its -x edge, the nose
    /// to their right, as upstream.
    @Test func riderStandsAcrossTheBoard() throws {
        let board = try Self.board()
        #expect(simd_distance(board.along, SIMD2(0, 1)) < 1e-9)
        let seat = board.seat(0)
        #expect(simd_distance(seat.rotation.act(SIMD3<Double>(0, 1, 0)), SIMD3(-1, 0, 0)) < 1e-9)
        #expect(simd_distance(seat.rotation.act(SIMD3<Double>(1, 0, 0)), SIMD3(0, 1, 0)) < 1e-9)
    }

    @Test func pushesAlongTheBoardOnly() throws {
        var board = try Self.board()
        for _ in 0 ..< 120 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        #expect(board.position.y > 1)
        #expect(abs(board.position.x) < 1e-9)
        // Riding as high above the snow as it was lying.
        #expect(abs(board.position.z - 0.05) < 1e-9)
    }

    /// A board doesn't pivot on the spot like a car: turning needs speed.
    @Test func doesNotTurnStandingStill() throws {
        var board = try Self.board()
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 0, steer: 1, ground: { _, _ in 0 }, objects: nil) }
        #expect(board.yaw == 0)
        #expect(board.position == SIMD3(0, 0, 0.05))
    }

    /// Carving: steering at speed turns the board, and its edge turns the travel with it.
    @Test func carvesRoundWithItsTravel() throws {
        var board = try Self.board()
        for _ in 0 ..< 120 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: nil) }
        for _ in 0 ..< 60 { board.step(dt: 1.0 / 60, push: 1, steer: 1, ground: { _, _ in 0 }, objects: nil) }
        // Steering right turns clockwise.
        #expect(board.yaw < -0.5)
        let right = SIMD2(board.along.y, -board.along.x)
        #expect(abs(simd_dot(board.groundVelocity, right)) < 0.45 * board.speed)
        #expect(board.forwardSpeed > 2)
    }

    /// Pointed across a slope, a flat base slips sideways only slowly; pointed down it, it runs.
    @Test func slidesDownhillOnItsOwn() throws {
        let hill: (Double, Double) -> Double = { _, y in -0.3 * y }
        var board = try Self.board(ground: hill)
        for _ in 0 ..< 180 { board.step(dt: 1.0 / 60, push: 0, steer: 0, ground: hill, objects: nil) }
        #expect(board.speed > 3)
        #expect(abs(board.position.z - (hill(0, board.position.y) + 0.05)) < 1e-6)
        // Braking slows it.
        let fast = board.speed
        for _ in 0 ..< 30 { board.step(dt: 1.0 / 60, push: -1, steer: 0, ground: hill, objects: nil) }
        #expect(board.speed < fast)

        let across: (Double, Double) -> Double = { x, _ in -0.3 * x }
        var sideways = try Self.board(ground: across)
        for _ in 0 ..< 180 { sideways.step(dt: 1.0 / 60, push: 0, steer: 0, ground: across, objects: nil) }
        #expect(sideways.speed < fast * 0.75)
    }

    @Test func stopsAtWalls() throws {
        let world = CollisionTests.world([(SIMD3(-5, 3, -1), SIMD3(5, 3.5, 3))])
        var board = try Self.board()
        for _ in 0 ..< 300 { board.step(dt: 1.0 / 60, push: 1, steer: 0, ground: { _, _ in 0 }, objects: world) }
        #expect(board.position.y < 3)
        #expect(board.position.y > 2)
    }
}

/// Driving cars, as upstream's wheeled vehicles.
@Suite("Cars")
struct CarTests {
    /// Upstream's summoned car (resources/summoned_car_script.xml), trimmed: a y-up model
    /// facing +z.
    static let script = """
    <script><car>
        <model_to_y_forwards_rot_1>1.57079632679 0 0</model_to_y_forwards_rot_1>
        <model_to_y_forwards_rot_2>0 0 3.1415926535897932384626433832795</model_to_y_forwards_rot_2>
        <rear_wheel_radius>0.45</rear_wheel_radius>
        <max_steering_angle>0.78</max_steering_angle>
        <engine_max_torque>1500</engine_max_torque>
        <max_brake_torque>2000</max_brake_torque>
        <longitudinal_friction_factor>5</longitudinal_friction_factor>
        <lateral_friction_factor>3</lateral_friction_factor>
        <convex_hull_points>
            <point>0.95 0.5 2.5</point>
            <point>-1.0 0.2 -2.96</point>
            <point>1.0 -0.15 -1.2</point>
        </convex_hull_points>
        <seat><seat_position>0.5 0.2 -0.44</seat_position></seat>
        <seat><seat_position>-0.5 0.2 -0.44</seat_position></seat>
    </car></script>
    """

    static func car(ground: @escaping (Double, Double) -> Double = { _, _ in 0 }) throws -> CarMotion {
        // Placed upright, facing +y, as its script's turn does.
        let script = try #require(VehicleScript(script: script))
        return CarMotion(uid: UID(7), script: script, position: SIMD3(0, 0, 0.5),
                         rotation: script.modelToYForwards, mass: 1500, ground: ground)
    }

    static func drive(_ car: inout CarMotion, seconds: Double, throttle: Double, steer: Double = 0,
                      ground: @escaping (Double, Double) -> Double = { _, _ in 0 }, objects: CollisionWorld? = nil) {
        for _ in 0 ..< Int(seconds * 60) { car.step(dt: 1.0 / 60, throttle: throttle, steer: steer, ground: ground, objects: objects) }
    }

    @Test func readsTheCar() throws {
        let script = try #require(VehicleScript(script: Self.script))
        #expect(script.kind == .car)
        #expect(script.maxSteeringAngle == 0.78)
        #expect(script.engineMaxTorque == 1500)
        #expect(script.engineMaxRPM == 6000)
        #expect(script.maxBrakeTorque == 2000)
        #expect(script.rearWheelRadius == 0.45)
        // Bumper to bumper along the model's +z, which faces forwards.
        #expect(abs(try #require(script.length) - 5.46) < 1e-6)
        let car = try Self.car()
        #expect(simd_distance(car.forwards, SIMD2(0, 1)) < 1e-6)
    }

    @Test func drivesForwardsAndStaysOnTheGround() throws {
        var car = try Self.car()
        Self.drive(&car, seconds: 3, throttle: 1)
        #expect(car.speed > 15)
        #expect(car.position.y > 15)
        #expect(abs(car.position.x) < 1e-6)
        #expect(abs(car.position.z - 0.5) < 1e-9)
        #expect(car.gear >= 1)
    }

    /// Steering needs the car to roll: standing still, it doesn't turn on the spot.
    @Test func turnsOnlyWhenMoving() throws {
        var car = try Self.car()
        Self.drive(&car, seconds: 1, throttle: 0, steer: 1)
        #expect(car.yaw == 0)
        #expect(car.steering == 1)
        Self.drive(&car, seconds: 2, throttle: 0.5, steer: 1)
        // Right is clockwise.
        #expect(car.yaw < -0.3)
    }

    @Test func brakesThenReverses() throws {
        var car = try Self.car()
        Self.drive(&car, seconds: 2, throttle: 1)
        let fast = car.speed
        Self.drive(&car, seconds: 0.5, throttle: -1)
        #expect(car.speed < fast - 3)
        #expect(car.speed >= 0)
        Self.drive(&car, seconds: 6, throttle: -1)
        #expect(car.speed < -1)
        #expect(car.gear == 0)
    }

    @Test func rollsDownHillsAndStopsAtWalls() throws {
        let hill: (Double, Double) -> Double = { _, y in -0.2 * y }
        var car = try Self.car(ground: hill)
        Self.drive(&car, seconds: 2, throttle: 0, ground: hill)
        #expect(car.speed > 2)
        #expect(abs(car.position.z - (hill(0, car.position.y) + 0.5)) < 1e-6)

        let world = CollisionTests.world([(SIMD3(-5, 20, -1), SIMD3(5, 21, 3))])
        var walled = try Self.car()
        Self.drive(&walled, seconds: 6, throttle: 1, objects: world)
        #expect(walled.position.y < 20)
        #expect(walled.speed == 0)
    }
}

/// Flying hover cars, as upstream.
@Suite("Hover cars")
struct HoverCarTests {
    static let script = """
    <script><hover_car>
        <model_to_y_forwards_rot_1>1.57079632679 0 0</model_to_y_forwards_rot_1>
        <model_to_y_forwards_rot_2>0 0 3.1415926535897932384626433832795</model_to_y_forwards_rot_2>
        <seat><seat_position>0.45 0.43 -0.2</seat_position></seat>
    </hover_car></script>
    """

    static func hoverCar() throws -> HoverCarMotion {
        let script = try #require(VehicleScript(script: script))
        return HoverCarMotion(uid: UID(8), script: script, position: SIMD3(0, 0, 1),
                              rotation: script.modelToYForwards, mass: 1000, ground: { _, _ in 0 })
    }

    static func fly(_ h: inout HoverCarMotion, seconds: Double, throttle: Double = 0, steer: Double = 0, vertical: Double = 0) {
        for _ in 0 ..< Int(seconds * 60) {
            h.step(dt: 1.0 / 60, throttle: throttle, steer: steer, vertical: vertical, ground: { _, _ in 0 }, objects: nil)
        }
    }

    @Test func hangsWhereItIs() throws {
        var h = try Self.hoverCar()
        Self.fly(&h, seconds: 2)
        #expect(h.position == SIMD3(0, 0, 1))
    }

    @Test func climbsSinksAndKeepsOffTheGround() throws {
        var h = try Self.hoverCar()
        Self.fly(&h, seconds: 1, vertical: 1)
        #expect(h.position.z > 3)
        Self.fly(&h, seconds: 6, vertical: -1)
        // Never lower than it was found hovering.
        #expect(abs(h.position.z - 1) < 1e-9)
    }

    @Test func fliesWhereItPointsAndTurns() throws {
        var h = try Self.hoverCar()
        Self.fly(&h, seconds: 2, throttle: 1)
        #expect(h.position.y > 15)
        #expect(abs(h.position.x) < 1e-6)
        Self.fly(&h, seconds: 2, throttle: 1, steer: 1)
        // Turned right (clockwise), banked into the turn, and pushing the new way.
        #expect(h.yaw < -1)
        #expect(h.roll > 0.2)
        #expect(h.velocity.x > 5)
    }
}

/// Riding motorbikes, as upstream's Jolt motorcycle.
@Suite("Bikes")
struct BikeTests {
    static let script = """
    <script><bike>
        <model_to_y_forwards_rot_1>1.57079 0 0</model_to_y_forwards_rot_1>
        <model_to_y_forwards_rot_2>0 0 0</model_to_y_forwards_rot_2>
        <seat>
            <seat_position>0 0.33 0.28</seat_position>
            <left_hand_hold_point_os>-0.18 0.23 -0.45</left_hand_hold_point_os>
            <right_hand_hold_point_os>0.2 0.23 -0.45</right_hand_hold_point_os>
        </seat>
    </bike></script>
    """

    static func bike() throws -> CarMotion {
        let script = try #require(VehicleScript(script: script))
        return CarMotion(uid: UID(9), script: script, position: SIMD3(0, 0, 0.35), rotation: script.modelToYForwards, mass: 200,
                         ground: { _, _ in 0 })
    }

    static func ride(_ bike: inout CarMotion, seconds: Double, throttle: Double, steer: Double = 0, boost: Bool = false) {
        for _ in 0 ..< Int(seconds * 60) {
            bike.step(dt: 1.0 / 60, throttle: throttle, steer: steer, boost: boost, ground: { _, _ in 0 }, objects: nil)
        }
    }

    @Test func readsTheBike() throws {
        let script = try #require(VehicleScript(script: Self.script))
        #expect(script.kind == .bike)
        #expect(script.handHolds[0].left == SIMD3(-0.18, 0.23, -0.45))
        let bike = try Self.bike()
        #expect(simd_distance(bike.forwards, SIMD2(0, 1)) < 1e-4)
        #expect(abs(bike.wheelbase - 1.53) < 1e-9)
    }

    /// Half throttle normally, as upstream; boosting gives it all.
    @Test func boostIsFaster() throws {
        var normal = try Self.bike()
        var boosted = try Self.bike()
        Self.ride(&normal, seconds: 4, throttle: 1)
        Self.ride(&boosted, seconds: 4, throttle: 1, boost: true)
        #expect(normal.speed > 10)
        #expect(boosted.speed > normal.speed + 5)
    }

    /// Turning right, it leans right, and the faster it goes the less the bars turn.
    @Test func leansIntoTurns() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 4, throttle: 1, boost: true)
        #expect(bike.speed > 20)
        Self.ride(&bike, seconds: 1, throttle: 1, steer: 1, boost: true)
        #expect(bike.steering < 20 / bike.speed + 0.01)
        #expect(bike.yaw < -0.2)
        #expect(bike.lean > 0.2)
        // The way it leans: its up tips towards its right.
        let up = bike.rotation.act(bike.script.modelToYForwards.inverse.act(SIMD3<Double>(0, 0, 1)))
        let right = SIMD3(bike.forwards.y, -bike.forwards.x, 0)
        #expect(simd_dot(up, right) > 0.15)
        Self.ride(&bike, seconds: 3, throttle: 1, boost: true)
        #expect(abs(bike.lean) < 0.05)
    }
}
