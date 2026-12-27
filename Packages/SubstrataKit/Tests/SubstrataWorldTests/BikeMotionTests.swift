import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

/// Riding a motorbike on two sprung wheels, as upstream's Jolt motorcycle.
@Suite("Bike motion")
struct BikeMotionTests {
    static func bike(height: Double = 0.62) throws -> BikeMotion {
        let script = try #require(VehicleScript(script: BikeTests.script))
        return BikeMotion(uid: UID(9), script: script, position: SIMD3(0, 0, height), rotation: script.modelToYForwards, mass: 200)
    }

    static func flat(_ x: Double, _ y: Double) -> Double { 0 }

    /// Rides for `seconds`, returning the highest nose-up pitch on the way.
    @discardableResult
    static func ride(_ bike: inout BikeMotion, seconds: Double, throttle: Double, steer: Double = 0, boost: Bool = false,
                     brake: Bool = false, wheelie: Bool = false,
                     ground: @escaping (Double, Double) -> Double = BikeMotionTests.flat) -> Double {
        var highest = -Double.infinity
        for _ in 0 ..< Int(seconds * 60) {
            bike.step(dt: 1.0 / 60, throttle: throttle, steer: steer, boost: boost, brake: brake, wheelie: wheelie,
                      ground: ground, objects: nil)
            highest = max(highest, bike.pitch)
        }
        return highest
    }

    @Test func settlesOnItsSprings() throws {
        var bike = try Self.bike(height: 0.8)
        Self.ride(&bike, seconds: 3, throttle: 0)
        #expect(bike.wheels[0].touching && bike.wheels[1].touching)
        #expect(abs(bike.pitch) < 0.03)
        #expect(abs(bike.verticalSpeed) < 0.01)
        // Resting part way down its springs: front 0.35 m long at most, rear 0.3.
        #expect(bike.wheels[0].length > 0.2 && bike.wheels[0].length < 0.35)
        #expect(bike.wheels[1].length > 0.2 && bike.wheels[1].length < 0.3)
        #expect(bike.speed == 0)
    }

    @Test func halfThrottleKeepsTheFrontWheelDown() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 0.5, throttle: 0)
        let highest = Self.ride(&bike, seconds: 4, throttle: 1)
        #expect(highest < 0.1)
        #expect(bike.speed > 10)
        #expect(bike.gear >= 1)
    }

    /// Upstream chose its engine as about the weakest that wheelies at full throttle.
    @Test func fullThrottleWheelies() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 0.5, throttle: 0)
        var frontUp = false
        var highest = -Double.infinity
        for _ in 0 ..< 120 {
            bike.step(dt: 1.0 / 60, throttle: 1, steer: 0, boost: true, ground: Self.flat, objects: nil)
            highest = max(highest, bike.pitch)
            if !bike.wheels[0].touching { frontUp = true }
        }
        #expect(frontUp)
        #expect(highest > 0.2)
        // Held, not looped over.
        #expect(highest < 0.8)
        // Letting go brings the front wheel down again.
        Self.ride(&bike, seconds: 3, throttle: 0)
        #expect(bike.wheels[0].touching)
        #expect(abs(bike.pitch) < 0.05)
    }

    @Test func brakingDipsTheNose() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 4, throttle: 1)
        let fast = bike.speed
        var lowest = Double.infinity
        for _ in 0 ..< 60 {
            bike.step(dt: 1.0 / 60, throttle: -1, steer: 0, ground: Self.flat, objects: nil)
            lowest = min(lowest, bike.pitch)
        }
        #expect(bike.speed < fast - 3)
        #expect(lowest < -0.01)
        #expect(bike.wheels[0].length < bike.wheels[1].length)
    }

    @Test func leansIntoTurnsAndSteersLessWhenFast() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 4, throttle: 1, boost: true)
        Self.ride(&bike, seconds: 1, throttle: 0.3, steer: 1)
        #expect(bike.steering <= 20 / bike.speed + 0.01)
        #expect(bike.yaw < -0.1)
        #expect(bike.lean > 0.1)
        Self.ride(&bike, seconds: 3, throttle: 0.3)
        #expect(abs(bike.lean) < 0.05)
    }

    @Test func steeringIsGentleNearTheMiddleOfTheStick() {
        #expect(BikeMotion.steeringCurve(0.05) == 0)
        #expect(abs(BikeMotion.steeringCurve(1) - 1) < 1e-12)
        #expect(abs(BikeMotion.steeringCurve(-1) + 1) < 1e-12)
        // A quarter of the stick turns well under a quarter.
        #expect(BikeMotion.steeringCurve(0.25) < 0.1)
        #expect(BikeMotion.steeringCurve(-0.5) < -0.2 && BikeMotion.steeringCurve(-0.5) > -0.4)
    }

    @Test func aFullTurnCornersNoHarderThanTheTyresHold() {
        // Walking pace: full lock.
        #expect(BikeMotion.steeringLimit(speed: 0.5) == 1)
        for v in [5.0, 10, 20, 30] {
            let angle = BikeMotion.steeringLimit(speed: v) * BikeMotion.maxSteer
            let sideways = v * v * tan(angle) / BikeMotion.wheelbase
            #expect(sideways <= BikeMotion.maxCornering * BikeMotion.gravity + 1e-9)
            #expect(BikeMotion.steeringLimit(speed: v) <= 20 / v + 1e-12)
        }
    }

    @Test func barsShowTheSteeringAtSpeed() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 0.5, throttle: 0)
        Self.ride(&bike, seconds: 4, throttle: 1, boost: true)
        Self.ride(&bike, seconds: 1, throttle: 0.5, steer: 1)
        // Barely turned in fact, but drawn turned the same way, enough to see.
        #expect(bike.steerAngle > 0 && bike.steerAngle < 0.1)
        #expect(bike.visibleSteerAngle > 0.2)
        Self.ride(&bike, seconds: 1, throttle: 0.5, steer: -1)
        #expect(bike.visibleSteerAngle < -0.2)
    }

    @Test func theBrakeButtonStopsWithoutReversing() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 0.5, throttle: 0)
        Self.ride(&bike, seconds: 4, throttle: 1)
        #expect(bike.speed > 15)
        // Held with the stick still forward: the brake wins.
        Self.ride(&bike, seconds: 4, throttle: 1, brake: true)
        #expect(bike.speed == 0)
        #expect(bike.gear != 0)
    }

    @Test func theWheelieButtonHoldsTheFrontUp() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 0.5, throttle: 0)
        let peak = Self.ride(&bike, seconds: 3, throttle: 0, wheelie: true)
        #expect(!bike.wheels[0].touching)
        #expect(bike.pitch > 0.2 && bike.pitch < 0.6)
        #expect(peak < 0.8)
        // Let go, it comes back down.
        Self.ride(&bike, seconds: 3, throttle: 0)
        #expect(bike.wheels[0].touching)
        #expect(abs(bike.pitch) < 0.05)
    }

    @Test func wheelsTurnWithTheGround() throws {
        var bike = try Self.bike()
        Self.ride(&bike, seconds: 2, throttle: 1)
        // Turned as far as it travelled.
        let travelled = simd_length(SIMD2(bike.position.x, bike.position.y))
        #expect(abs(bike.wheels[1].spin * BikeMotion.wheelRadius - travelled) < 0.1)
        #expect(bike.rpm > BikeMotion.idleRPM)
    }

    @Test func fallsOffALedgeAndLands() throws {
        var bike = try Self.bike(height: 2.62)
        let ledge: (Double, Double) -> Double = { _, y in y < 3 ? 2 : 0 }
        Self.ride(&bike, seconds: 0.5, throttle: 0, ground: ledge)
        Self.ride(&bike, seconds: 3, throttle: 1, ground: ledge)
        #expect(bike.position.y > 5)
        #expect(bike.position.z < 1)
        Self.ride(&bike, seconds: 2, throttle: 0, ground: ledge)
        #expect(bike.wheels[0].touching && bike.wheels[1].touching)
    }
}
