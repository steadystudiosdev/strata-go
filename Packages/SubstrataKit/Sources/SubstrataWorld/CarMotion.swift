import Foundation
import simd
import SubstrataProtocol

/// Driving a car or riding a motorbike. Upstream drives cars as Jolt wheeled vehicles
/// (gui_client/CarPhysics.cpp):
/// an engine of `engine_max_torque` up to `engine_max_RPM` through Jolt's default automatic
/// gearbox, brakes of `max_brake_torque` on all four wheels, and front wheels steered up to
/// `max_steering_angle`, eased at 3 per second. This keeps those numbers in a lighter model:
/// the car rolls along the way it faces, turns as a bicycle model does about its rear axle
/// (as tight as its tyres' grip allows), climbs and rolls down slopes, follows the terrain
/// and the tops of objects, and stops at walls. Pulling back brakes, then reverses.
///
/// Bikes (gui_client/BikePhysics.cpp, a Jolt motorcycle) have their own fixed numbers: 390 Nm
/// to 10,000 RPM through six gears, 0.347 m wheels 1.53 m apart, 1,200 Nm of brakes, 30° of
/// steering eased at 2 per second and limited to 20 / speed, half throttle unless boosting,
/// and they lean into turns by atan(sideways acceleration / g), smoothed as upstream.
public struct CarMotion: Sendable {
    public let uid: UID
    public let script: VehicleScript
    /// The object's origin.
    public private(set) var position: SIMD3<Double>
    public let baseRotation: simd_quatd
    public private(set) var yaw: Double = 0
    /// Speed along the way it faces (negative reversing), and falling speed.
    public private(set) var speed: Double = 0
    public private(set) var verticalSpeed: Double = 0
    public private(set) var onGround = true
    /// Steering as eased in, -1 (left) to 1 (right), upstream `cur_steering_right`.
    public private(set) var steering: Double = 0
    public private(set) var yawRate: Double = 0
    /// The gear the gearbox is in, 1 up; 0 reversing.
    public private(set) var gear = 1
    /// A bike's lean into its turn, right positive.
    public private(set) var lean: Double = 0
    let mass: Double
    let drive: Drivetrain
    let rideHeight: Double

    public static let gravity = 9.81
    /// Jolt's default gearbox: forward ratios, reverse, and the differential.
    public static let gears = [2.66, 1.78, 1.3, 1.0, 0.74]
    public static let reverseGear = 2.9
    public static let differential = 3.42

    /// What drives it, from its script (cars) or upstream's fixed bike.
    struct Drivetrain: Sendable {
        var gears: [Double]
        var maxTorque: Double
        var maxRPM: Double
        var wheelRadius: Double
        var brakeTorque: Double
        var maxSteer: Double
        var steeringSpeed: Double
        var wheelbase: Double
        var minMass: Double
        var longitudinalGrip: Double
        var lateralGrip: Double
        var isBike: Bool

        init(_ script: VehicleScript) {
            if script.kind == .bike {
                gears = [2.27, 1.63, 1.3, 1.09, 0.96, 0.88]
                maxTorque = 390
                maxRPM = 10_000
                wheelRadius = 0.34704
                brakeTorque = 500 + 700
                maxSteer = 30 * .pi / 180
                steeringSpeed = 2
                wheelbase = 0.65 + 0.88
                minMass = 150
                longitudinalGrip = 1
                lateralGrip = 1
                isBike = true
            } else {
                gears = CarMotion.gears
                maxTorque = script.engineMaxTorque
                maxRPM = script.engineMaxRPM
                wheelRadius = script.rearWheelRadius
                brakeTorque = 4 * script.maxBrakeTorque
                maxSteer = script.maxSteeringAngle
                steeringSpeed = 3
                wheelbase = max(1, (script.length ?? 4.5) * 0.6)
                minMass = 800
                longitudinalGrip = script.longitudinalFriction
                lateralGrip = script.lateralFriction
                isBike = false
            }
        }
    }
    /// Highest kerb it drives up.
    public static let stepUp = 0.3
    /// Half its width, for walls.
    public static let halfWidth = 0.9

    /// `mass` is the object's; a car left at the default object mass would weigh 50 kg, so
    /// it is taken as at least 800 (a bike 150).
    public init(uid: UID, script: VehicleScript, position: SIMD3<Double>, rotation: simd_quatd, mass: Double,
                ground: ((Double, Double) -> Double)? = nil, objects: CollisionWorld? = nil) {
        self.uid = uid
        self.script = script
        self.position = position
        baseRotation = rotation
        drive = Drivetrain(script)
        self.mass = max(mass.isFinite ? mass : 0, drive.minMass)
        let floor = SnowboardMotion.floor(at: SIMD2(position.x, position.y), below: position.z + 0.3, ground: ground, objects: objects, ignoring: uid)
        rideHeight = floor.map { min(max(position.z - $0, 0), 1.5) } ?? 0
    }

    public var rotation: simd_quatd {
        let level = simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation
        guard lean != 0 else { return level }
        let f = forwards
        return simd_quatd(angle: lean, axis: SIMD3(f.x, f.y, 0)) * level
    }

    /// The way it faces, flat.
    public var forwards: SIMD2<Double> {
        let f = (simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation).act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        let flat = SIMD2(f.x, f.y)
        let length = simd_length(flat)
        return length > 1e-6 ? flat / length : SIMD2(0, 1)
    }

    /// Front axle to rear axle: most of its length.
    public var wheelbase: Double { drive.wheelbase }

    public func seat(_ index: Int) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        script.seatToWorld(index, position: position, rotation: rotation)
    }

    public var velocity: SIMD3<Double> { SIMD3(forwards.x * speed, forwards.y * speed, verticalSpeed) }

    public func transform(at time: Double) -> ObjectPhysicsTransform {
        let q = rotation.normalized
        return ObjectPhysicsTransform(
            uid: uid, position: position,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)),
            linearVelocity: SIMD3<Float>(velocity), angularVelocity: SIMD3(0, 0, Float(yawRate)), clientTime: time)
    }

    /// The fastest the engine can turn the wheels in a gear, m/s.
    func topSpeed(ratio: Double) -> Double {
        drive.maxRPM * 2 * .pi / 60 / (ratio * Self.differential) * drive.wheelRadius
    }

    /// `throttle` forwards (1) to braking and reversing (-1), `steer` right (1) to left (-1).
    /// `boost` gives a bike full throttle (upstream's Shift); it rides on half otherwise.
    public mutating func step(dt: Double, throttle: Double, steer: Double, boost: Bool = false,
                              ground: ((Double, Double) -> Double)?, objects: CollisionWorld?) {
        guard dt > 0 else { return }
        let f = forwards
        let here = SIMD2(position.x, position.y)
        let feet = position.z - rideHeight
        // A bike's bars turn less the faster it goes, as upstream.
        let limit = drive.isBike ? min(max(20 / max(abs(speed), 1e-6), 0), 1) : 1
        let target = min(max(steer, -limit), limit)
        steering += min(max(target - steering, -drive.steeringSpeed * dt), drive.steeringSpeed * dt)
        steering = min(max(steering, -limit), limit)

        if onGround {
            let grip = Self.gravity * min(drive.longitudinalGrip, 1.2)
            let input = min(max(throttle, -1), 1) * (drive.isBike && !boost ? 0.5 : 1)
            var accel = 0.0
            if input > 0, speed > -0.5 {
                // The lowest gear that isn't over the engine's revs.
                if let g = drive.gears.firstIndex(where: { abs(speed) < topSpeed(ratio: $0) }) {
                    gear = g + 1
                    accel = min(drive.maxTorque * drive.gears[g] * Self.differential / (drive.wheelRadius * mass), grip) * input
                }
            } else if input < 0, speed < 0.5 {
                gear = 0
                if -speed < topSpeed(ratio: Self.reverseGear) {
                    accel = -min(drive.maxTorque * Self.reverseGear * Self.differential / (drive.wheelRadius * mass), grip) * -input
                }
            }
            // Brakes against the way it rolls: pulling back going forwards, or pushing going backwards.
            var brake = 0.0
            if (input < 0 && speed >= 0.5) || (input > 0 && speed <= -0.5) {
                brake = min(drive.brakeTorque / (drive.wheelRadius * mass), grip) * min(abs(throttle), 1)
            }
            // Down the slope along the car.
            let ahead = SnowboardMotion.floor(at: here + f, below: feet + Self.stepUp + 1, ground: ground, objects: objects, ignoring: uid) ?? feet
            let behind = SnowboardMotion.floor(at: here - f, below: feet + Self.stepUp + 1, ground: ground, objects: objects, ignoring: uid) ?? feet
            let slope = (ahead - behind) / 2
            accel -= Self.gravity * slope / (1 + slope * slope).squareRoot()
            speed += accel * dt
            // Brakes, rolling resistance and Jolt's linear damping slow it, never reverse it.
            let resist = (brake + 0.015 * Self.gravity) * dt + 0.05 * abs(speed) * dt
            speed = abs(speed) <= resist ? 0 : speed - resist * (speed > 0 ? 1 : -1)
            // Turning about the rear axle, as tight as the tyres can hold.
            var rate = speed * tan(steering * drive.maxSteer) / wheelbase
            let sideGrip = Self.gravity * min(drive.lateralGrip, 1.2)
            if abs(speed) > 0.1 { rate = min(max(rate, -sideGrip / abs(speed)), sideGrip / abs(speed)) }
            yawRate = -rate
            yaw += yawRate * dt
            if drive.isBike {
                // Leaning so the tyres' sideways push and the weight balance (upstream
                // desired_roll_angle), eased in by min(0.1, 4 dt).
                let wanted = atan(speed * rate / Self.gravity)
                lean += (wanted - lean) * min(0.1, 4 * dt)
            }
        } else {
            yawRate = 0
        }

        let next = here + forwards * speed * dt
        let nextFeet = feet + verticalSpeed * dt
        // Into a wall at the bumper it leads with: stop.
        if speed != 0 {
            let bumper = (wheelbase / 2 + 0.3) * (speed > 0 ? 1 : -1)
            let room = clearance(next + forwards * bumper, feet: feet, objects: objects)
            if room < Self.halfWidth / 2, room < clearance(here + forwards * bumper, feet: feet, objects: objects) - 1e-4 {
                speed = 0
                return
            }
        }
        if let floor = SnowboardMotion.floor(at: next, below: max(feet, nextFeet) + Self.stepUp, ground: ground, objects: objects, ignoring: uid) {
            if floor >= nextFeet - 0.05 || (onGround && floor >= feet - Self.stepUp) {
                position = SIMD3(next.x, next.y, floor + rideHeight)
                verticalSpeed = 0
                onGround = true
            } else {
                position = SIMD3(next.x, next.y, nextFeet + rideHeight)
                verticalSpeed -= Self.gravity * dt
                onGround = false
            }
        } else if SnowboardMotion.floor(at: next, below: .infinity, ground: ground, objects: objects, ignoring: uid) != nil {
            // A step too high to drive up.
            speed = 0
        } else {
            position = SIMD3(next.x, next.y, nextFeet + rideHeight)
            verticalSpeed -= Self.gravity * dt
            onGround = false
        }
    }

    /// How far a bumper at `p`, from above the kerb height to the roof, is from a wall.
    func clearance(_ p: SIMD2<Double>, feet: Double, objects: CollisionWorld?) -> Double {
        let r = Self.halfWidth / 2
        guard let objects else { return r }
        let bottom = SIMD3(p.x, p.y, feet + Self.stepUp + r)
        let top = SIMD3(p.x, p.y, feet + 1.4)
        var nearest = r
        for t in objects.triangles(from: bottom - SIMD3(r, r, r), to: top + SIMD3(r, r, r), excluding: uid) where t.owner != uid && abs(t.normal.z) < 0.7 {
            let (a, b) = Geometry.closestPoints(segment: bottom, top, triangle: t)
            nearest = min(nearest, simd_distance(a, b))
        }
        return nearest
    }
}
