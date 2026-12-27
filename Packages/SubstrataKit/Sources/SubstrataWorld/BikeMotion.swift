import Foundation
import simd
import SubstrataProtocol

/// Riding a motorbike, after upstream's Jolt motorcycle (gui_client/BikePhysics.cpp): two
/// wheels on springs, so the bike pitches over bumps, dips its nose under braking and lifts
/// its front wheel under full throttle; the engine and gearbox upstream gives it; steering
/// that turns less the faster it goes; and a lean into turns.
///
/// Upstream's numbers: 390 Nm to 10,000 RPM through six gears (shifting up at 9,000 and down
/// at 5,000), 0.347 m wheels 0.65 m ahead of and 0.88 m behind the body's origin, springs of
/// 0.1 to 0.35 m (front, 2 Hz) and 0.1 to 0.3 m (rear, 2.5 Hz), brakes of 500 Nm front and
/// 700 Nm rear (eased as it leans, unless boosting), 30° of steering eased at 2 per second
/// and limited to 20 / speed, half throttle unless boosting (Shift on desktop).
///
/// The pitch is worked out in the bike's own vertical plane, as a body on its two springs
/// with the rear wheel's drive and the brakes pushing at the ground below its centre of mass:
/// the moment a wheelie needs. Jolt's full tyre model is left out; turning is still a
/// bicycle model about the rear axle, as tight as the tyres hold.
public struct BikeMotion: Sendable {
    public let uid: UID
    public let script: VehicleScript
    /// The object's origin.
    public private(set) var position: SIMD3<Double>
    public let baseRotation: simd_quatd
    public private(set) var yaw: Double = 0
    /// Nose up, radians.
    public private(set) var pitch: Double = 0
    public private(set) var pitchRate: Double = 0
    /// Into a turn, right positive.
    public private(set) var lean: Double = 0
    /// Along the way it faces (negative reversing), and the body's upward speed.
    public private(set) var speed: Double = 0
    public private(set) var verticalSpeed: Double = 0
    /// Steering as eased in, -1 (left) to 1 (right), upstream `cur_steering_right`.
    public private(set) var steering: Double = 0
    public private(set) var yawRate: Double = 0
    /// The gear the gearbox is in, 1 up; 0 reversing.
    public private(set) var gear = 1
    /// Engine revs, for the engine's sound.
    public private(set) var rpm: Double = Self.idleRPM
    /// Each wheel (front, rear): touching the ground, its spring's length, how far it has
    /// turned (radians, forwards positive), and how fast it skids (m/s), for tyre squeal.
    public private(set) var wheels = [Wheel(attach: 0.65, maxLength: 0.35, frequency: 2),
                                      Wheel(attach: -0.88, maxLength: 0.3, frequency: 2.5)]
    let mass: Double

    public struct Wheel: Sendable, Equatable {
        /// Ahead of the origin along the bike, metres.
        public let attach: Double
        public let maxLength: Double
        public let frequency: Double
        public var touching = false
        public var length: Double
        public var spin: Double = 0
        public var skid: Double = 0

        init(attach: Double, maxLength: Double, frequency: Double) {
            self.attach = attach
            self.maxLength = maxLength
            self.frequency = frequency
            length = maxLength
        }
    }

    public static let gravity = 9.81
    public static let gears = [2.27, 1.63, 1.3, 1.09, 0.96, 0.88]
    public static let reverseGear = 2.9
    public static let differential = 3.42
    public static let maxTorque = 390.0
    public static let maxRPM = 10_000.0
    public static let idleRPM = 1_000.0
    public static let shiftUpRPM = 9_000.0
    public static let shiftDownRPM = 5_000.0
    public static let wheelRadius = 0.34704
    public static let minSpringLength = 0.1
    public static let frontBrakeTorque = 500.0
    public static let rearBrakeTorque = 700.0
    public static let maxSteer = 30 * Double.pi / 180
    public static let steeringSpeed = 2.0
    /// The hardest a full turn of the stick corners, as a share of gravity sideways.
    public static let maxCornering = 0.8
    /// The Brake button's share of the brakes: hard, short of locking them upright.
    public static let brakeButton = 0.8
    /// How strongly a rider holding Wheelie pitches the bike towards it, per radian, per s².
    public static let wheelieBalance = 25.0
    /// Stick movements smaller than this are taken as straight ahead.
    public static let steeringDeadZone = 0.08

    /// How far the bars may turn at `speed` (1 = `maxSteer`): upstream's 20 / speed, and no
    /// more than corners at `maxCornering` (tan(angle) = a × wheelbase / v²).
    public static func steeringLimit(speed: Double) -> Double {
        let v = abs(speed)
        let grip = v < 1 ? 1 : atan(maxCornering * gravity * wheelbase / (v * v)) / maxSteer
        return min(max(min(20 / max(v, 1e-6), grip), 0), 1)
    }

    /// The stick's sideways push, past a small dead zone and curved (power 1.8), so the
    /// first part of the stick turns gently and the end of it turns fully.
    public static func steeringCurve(_ steer: Double) -> Double {
        let x = min(max(steer, -1), 1)
        let past = max(abs(x) - steeringDeadZone, 0) / (1 - steeringDeadZone)
        return pow(past, 1.8) * (x < 0 ? -1 : 1)
    }
    public static let wheelbase = 0.65 + 0.88
    /// How hard the tyres can push along the ground, in g: enough for full throttle in a low
    /// gear to lift the front wheel, as upstream's engine was chosen to (and half throttle not to).
    public static let longitudinalGrip = 1.6
    public static let lateralGrip = 1.2
    /// The centre of mass, rider included, above the body's origin.
    public static let massAbove = 0.1
    /// Nose up past this, the throttle eases off, so a wheelie is held rather than looped.
    public static let wheelieLimit = 0.3
    public static let maxPitch = 1.2
    /// Highest kerb it rides up, and half its width, for walls.
    public static let stepUp = 0.3
    public static let halfWidth = 0.3
    /// Most substeps a frame (1/240 s each, so frames slower than 50 fps take longer ones).
    static let maxSubsteps = 5
    /// How far from its centre the bike looks for ground and walls in a frame, before it moves:
    /// past its wheels and bumpers with room to spare.
    static let reach = 2.0

    /// `mass` is the object's, taken as at least 150 kg.
    public init(uid: UID, script: VehicleScript, position: SIMD3<Double>, rotation: simd_quatd, mass: Double,
                ground: ((Double, Double) -> Double)? = nil, objects: CollisionWorld? = nil) {
        self.uid = uid
        self.script = script
        self.position = position
        baseRotation = rotation
        self.mass = max(mass.isFinite ? mass : 0, 150)
    }

    public var rotation: simd_quatd {
        let f = forwards
        let right = SIMD3(f.y, -f.x, 0)
        var q = simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation
        if pitch != 0 { q = simd_quatd(angle: pitch, axis: right) * q }
        if lean != 0 { q = simd_quatd(angle: lean, axis: SIMD3(f.x, f.y, 0) * cos(pitch) + SIMD3(0, 0, sin(pitch))) * q }
        return q
    }

    /// The way it faces, flat.
    public var forwards: SIMD2<Double> {
        let f = (simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation).act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        let flat = SIMD2(f.x, f.y)
        let length = simd_length(flat)
        return length > 1e-6 ? flat / length : SIMD2(0, 1)
    }

    public var velocity: SIMD3<Double> { SIMD3(forwards.x * speed, forwards.y * speed, verticalSpeed) }

    /// The front wheel's steering angle, radians, right positive.
    public var steerAngle: Double { steering * Self.maxSteer }
    /// The angle to draw the handlebars at: the real one, but at speed (where the bike turns
    /// with barely any steering) at least `visibleSteer` at full stick, so the bars and the
    /// rider's hands still show which way it is being steered.
    public var visibleSteerAngle: Double {
        let fraction = steering / max(Self.steeringLimit(speed: speed), 1e-6)
        let shown = max(abs(steerAngle), abs(fraction) * Self.visibleSteer)
        return steering < 0 ? -shown : shown
    }
    /// How far the bars are drawn turned at full stick, at any speed (radians).
    public static let visibleSteer = 0.25

    public func transform(at time: Double) -> ObjectPhysicsTransform {
        let q = rotation.normalized
        return ObjectPhysicsTransform(
            uid: uid, position: position,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)),
            linearVelocity: SIMD3<Float>(velocity), angularVelocity: SIMD3(0, 0, Float(yawRate)), clientTime: time)
    }

    /// Jolt's default engine torque curve: 0.8 of the most at rest, all of it at two thirds of
    /// the top revs, 0.8 again at the top.
    static func torque(rpm: Double) -> Double {
        let x = min(max(rpm / maxRPM, 0), 1)
        let f = x < 2.0 / 3 ? 0.8 + 0.2 * x / (2.0 / 3) : 1 - 0.2 * (x - 2.0 / 3) / (1.0 / 3)
        return rpm >= maxRPM ? 0 : maxTorque * f
    }

    /// Engine revs at `speed` in a gear of `ratio`.
    static func revs(speed: Double, ratio: Double) -> Double {
        abs(speed) / wheelRadius * ratio * differential * 60 / (2 * .pi)
    }

    /// `throttle` forwards (1) to braking and reversing (-1), `steer` right (1) to left (-1).
    /// `boost` gives full throttle and double brakes (upstream's Shift); it rides on half otherwise.
    /// `brake` (the Brake button) brakes hard whatever the throttle, and stops without
    /// reversing. `wheelie` (the Wheelie button) gives full throttle and the rider leans back,
    /// lifting the front wheel and holding it up near `wheelieLimit`.
    public mutating func step(dt: Double, throttle: Double, steer: Double, boost: Bool = false,
                              brake: Bool = false, wheelie: Bool = false,
                              ground: ((Double, Double) -> Double)?, objects: CollisionWorld?) {
        guard dt > 0 else { return }
        var throttle = throttle, boost = boost
        if brake {
            throttle = 0
        } else if wheelie {
            throttle = 1
            boost = true
        }
        // Steering, eased, and turning less the faster it goes. Upstream clamps a keyboard's
        // full turn at 20 / speed; a thumb stick is never quite centred and was twitchy that
        // way, so here the whole stick spans what the bike can take at this speed (no harder
        // than `maxCornering`), with a curve that keeps small movements gentle.
        let limit = Self.steeringLimit(speed: speed)
        let target = Self.steeringCurve(steer) * limit
        // Turning in eases as upstream; letting go comes back to straight twice as fast.
        let rate = abs(target) < abs(steering) || target * steering < 0 ? Self.steeringSpeed * 2 : Self.steeringSpeed
        steering += min(max(target - steering, -rate * dt), rate * dt)
        steering = min(max(steering, -limit), limit)

        // Springs need small steps; capped, so a slow frame doesn't make the next slower.
        let substeps = min(max(1, Int((dt / (1.0 / 240)).rounded(.up))), Self.maxSubsteps)
        let h = dt / Double(substeps)
        // Everything solid the bike can reach this frame, taken from the world once: the
        // springs and bumpers look at it several times a substep.
        let region = objects.map { world -> CollisionRegion in
            let reach = Self.reach + abs(speed) * dt
            // A few metres down is enough for the springs; deeper ground is looked for in the world.
            let lo = SIMD3(position.x - reach, position.y - reach, position.z - 4 - abs(verticalSpeed) * dt)
            let hi = SIMD3(position.x + reach, position.y + reach, position.z + 3 + abs(verticalSpeed) * dt)
            return CollisionRegion(world, from: lo, to: hi, excluding: uid)
        }
        for _ in 0 ..< substeps {
            substep(h, throttle: min(max(throttle, -1), 1), boost: boost, braking: brake, wheelie: wheelie, ground: ground, objects: region)
        }
    }

    private mutating func substep(_ dt: Double, throttle: Double, boost: Bool, braking: Bool = false, wheelie: Bool = false,
                                  ground: ((Double, Double) -> Double)?, objects: CollisionRegion?) {
        let f = forwards
        let here = SIMD2(position.x, position.y)
        let g = Self.gravity

        // Each wheel: where its spring is fixed to the body, and the ground beneath.
        var force = [0.0, 0.0]
        var floors: [Double?] = [nil, nil]
        for i in wheels.indices {
            let along = wheels[i].attach * cos(pitch)
            let attachZ = position.z + wheels[i].attach * sin(pitch)
            let at = here + f * along
            floors[i] = SnowboardMotion.floor(at: at, below: attachZ - Self.wheelRadius + Self.stepUp, ground: ground,
                                              objects: objects, ignoring: uid)
            guard let floor = floors[i] else {
                wheels[i].touching = false
                wheels[i].length = wheels[i].maxLength
                continue
            }
            let length = attachZ - Self.wheelRadius - floor
            let before = wheels[i].length
            if length >= wheels[i].maxLength {
                wheels[i].touching = false
                wheels[i].length = wheels[i].maxLength
                continue
            }
            // Jolt's spring: at rest at full length, `frequency` with half damping, for half the bike.
            let omega = 2 * Double.pi * wheels[i].frequency
            let k = mass / 2 * omega * omega
            let c = mass / 2 * omega
            let rate = (min(length, wheels[i].maxLength) - before) / dt
            var push = k * (wheels[i].maxLength - length) - c * rate
            if length < Self.minSpringLength {
                // The end stop: much stiffer.
                push += 20 * k * (Self.minSpringLength - length) - 4 * c * min(rate, 0)
            }
            force[i] = max(push, 0)
            wheels[i].touching = true
            wheels[i].length = max(length, 0)
        }
        let front = wheels[0].touching, rear = wheels[1].touching
        let onGround = front || rear

        // Drive and brakes, along the ground.
        var drive = 0.0, brake = 0.0
        if rear {
            let input = throttle * (boost ? 1 : 0.5)
            if input > 0, speed > -0.5 {
                // Upstream's gearbox: up at 9,000 RPM, down at 5,000.
                if gear < 1 { gear = 1 }
                while gear < Self.gears.count, Self.revs(speed: speed, ratio: Self.gears[gear - 1]) > Self.shiftUpRPM { gear += 1 }
                while gear > 1, Self.revs(speed: speed, ratio: Self.gears[gear - 1]) < Self.shiftDownRPM { gear -= 1 }
                let ratio = Self.gears[gear - 1]
                let engine = Self.torque(rpm: max(Self.revs(speed: speed, ratio: ratio), Self.idleRPM)) * ratio * Self.differential / Self.wheelRadius
                // Easing off as the nose rises past the wheelie limit.
                let ease = 1 - min(max((pitch - Self.wheelieLimit) / 0.2, 0), 1)
                drive = min(engine, Self.longitudinalGrip * mass * g) * input * ease
            } else if input < 0, speed < 0.5 {
                gear = 0
                let engine = Self.torque(rpm: max(Self.revs(speed: speed, ratio: Self.reverseGear), Self.idleRPM)) * Self.reverseGear * Self.differential / Self.wheelRadius
                drive = -min(engine, Self.longitudinalGrip * mass * g) * -input * 0.5
            }
        }
        if onGround, (throttle < 0 && speed >= 0.5) || (throttle > 0 && speed <= -0.5) {
            let torque = (front ? Self.frontBrakeTorque : 0) + (rear ? Self.rearBrakeTorque : 0)
            // Half braking, as upstream's half throttle; boosting doubles it.
            var amount = abs(throttle) * (boost ? 1 : 0.5)
            // Leaned over, the brakes are eased so the tyres don't slide out (upstream), unless boosting.
            if !boost { amount *= (1 - abs(sin(lean))) * (1 - abs(sin(lean))) }
            brake = torque / Self.wheelRadius * amount
        }
        if braking, onGround, abs(speed) > 0.05 {
            // The Brake button: both brakes hard, eased when leaned over as upstream does.
            let torque = (front ? Self.frontBrakeTorque : 0) + (rear ? Self.rearBrakeTorque : 0)
            let upright = (1 - abs(sin(lean))) * (1 - abs(sin(lean)))
            brake = max(brake, torque / Self.wheelRadius * Self.brakeButton * upright)
        }
        var skid = [0.0, 0.0]
        let brakeGrip = Self.lateralGrip * mass * g
        if brake > brakeGrip {
            skid = [front ? (brake - brakeGrip) / (mass * g) * 2 : 0, rear ? (brake - brakeGrip) / (mass * g) * 2 : 0]
            brake = brakeGrip
        }

        // Along the slope beneath, the drag of the air and of rolling.
        var accel = drive / mass
        if let a = floors[0], let b = floors[1] {
            let slope = (a - b) / Self.wheelbase
            if onGround { accel -= g * slope / (1 + slope * slope).squareRoot() }
        }
        accel -= 0.5 * 1.2 * 0.6 * speed * abs(speed) / mass
        speed += accel * dt
        let resist = ((onGround ? brake / mass + 0.015 * g : 0) + 0.05 * abs(speed)) * dt
        speed = abs(speed) <= resist ? 0 : speed - resist * (speed > 0 ? 1 : -1)

        // Turning about the rear axle, as tight as the tyres hold, while the front wheel is down.
        if front {
            let wanted = speed * tan(steerAngle) / Self.wheelbase
            var rate = wanted
            let sideGrip = g * Self.lateralGrip
            if abs(speed) > 0.1 { rate = min(max(rate, -sideGrip / abs(speed)), sideGrip / abs(speed)) }
            skid[0] += abs(wanted - rate) * abs(speed) / 4
            skid[1] += abs(wanted - rate) * abs(speed) / 4
            yawRate = -rate
            // Leaning so the tyres' sideways push and the weight balance (upstream
            // desired_roll_angle), eased in by min(0.1, 4 dt) a frame.
            let lateral = speed * rate
            lean += (atan(lateral / g) - lean) * min(0.1, 4 * dt)
        } else {
            yawRate *= max(0, 1 - 3 * dt)
            if !onGround { lean *= max(0, 1 - dt) }
        }
        yaw += yawRate * dt
        for i in wheels.indices { wheels[i].skid = wheels[i].touching ? skid[i] : 0 }

        // Up and down, and pitching, on the springs: the drive and brakes push at the ground,
        // below the centre of mass, tipping the nose up or down.
        let floorBelow = [floors[0], floors[1]].compactMap { $0 }.max() ?? (position.z - 1)
        let height = max(position.z + Self.massAbove - floorBelow, 0.2)
        let inertia = 0.3 * mass
        let zAccel = (force[0] + force[1]) / mass - g
        var pitchAccel = (force[0] * wheels[0].attach * cos(pitch) + force[1] * wheels[1].attach * cos(pitch)) / inertia
        pitchAccel += (drive - brake * (speed >= 0 ? 1 : -1)) * height / inertia
        // The rider and the air steady it.
        pitchAccel -= 2 * pitchRate
        if wheelie, rear {
            // The rider leans back to lift the front and balances it near the limit.
            pitchAccel += Self.wheelieBalance * (Self.wheelieLimit + 0.05 - pitch) - 4 * pitchRate
        }
        verticalSpeed += zAccel * dt
        pitchRate += pitchAccel * dt
        pitch += pitchRate * dt
        if pitch > Self.maxPitch { pitch = Self.maxPitch; pitchRate = min(pitchRate, 0) }
        if pitch < -0.6 { pitch = -0.6; pitchRate = max(pitchRate, 0) }

        // Along the ground, stopping at walls and kerbs too high to climb.
        let next = here + f * speed * dt
        if speed != 0 {
            let lead = speed > 0 ? wheels[0].attach + Self.wheelRadius : wheels[1].attach - Self.wheelRadius
            let floorZ = position.z - Self.wheelRadius - 0.25
            let room = Self.clearance(next + f * lead, feet: floorZ, objects: objects, ignoring: uid)
            if room < Self.halfWidth / 2, room < Self.clearance(here + f * lead, feet: floorZ, objects: objects, ignoring: uid) - 1e-4 {
                speed = 0
                return
            }
        }
        position = SIMD3(next.x, next.y, position.z + verticalSpeed * dt)

        // The wheels turn with the ground going by; a wheel in the air keeps spinning.
        for i in wheels.indices where wheels[i].touching || i == 1 {
            wheels[i].spin += speed / Self.wheelRadius * dt
        }
        rpm = gear == 0 ? max(Self.revs(speed: speed, ratio: Self.reverseGear), Self.idleRPM)
            : max(Self.revs(speed: speed, ratio: Self.gears[max(gear, 1) - 1]), Self.idleRPM)
    }

    /// How far a point at `p`, from above the kerb height to head height, is from a wall.
    static func clearance(_ p: SIMD2<Double>, feet: Double, objects: (any CollisionQuery)?, ignoring uid: UID) -> Double {
        let r = halfWidth / 2
        guard let objects else { return r }
        let bottom = SIMD3(p.x, p.y, feet + stepUp + r)
        let top = SIMD3(p.x, p.y, feet + 1.4)
        var nearest = r
        for t in objects.triangles(from: bottom - SIMD3(r, r, r), to: top + SIMD3(r, r, r), excluding: uid) where t.owner != uid && abs(t.normal.z) < 0.7 {
            let (a, b) = Geometry.closestPoints(segment: bottom, top, triangle: t)
            nearest = min(nearest, simd_distance(a, b))
        }
        return nearest
    }

    public func seat(_ index: Int) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        script.seatToWorld(index, position: position, rotation: rotation)
    }
}
