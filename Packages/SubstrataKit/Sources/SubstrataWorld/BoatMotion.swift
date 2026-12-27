import Foundation
import simd
import SubstrataProtocol

/// Driving a boat or jet ski on the water. Upstream simulates boats as Jolt rigid bodies with
/// buoyancy, thrust at the propeller and water drag (gui_client/BoatPhysics.cpp); this is a
/// lighter model with the same feel: thrust pushes along the hull only while there is water
/// under it, reversing is weak, steering works by moving (a rudder needs flow), water drag
/// sets the top speed, and sideways slide dies away quickly. It stays level at the height it
/// was found floating at, and stops against shores and solid objects.
public struct BoatMotion: Sendable {
    public let uid: UID
    public let script: VehicleScript
    /// The object's origin.
    public private(set) var position: SIMD3<Double>
    /// The object's rotation when we got on; turning adds `yaw` about z.
    public let baseRotation: simd_quatd
    public private(set) var yaw: Double = 0
    public private(set) var velocity = SIMD2<Double>.zero
    public private(set) var yawRate: Double = 0
    /// Whether the last step found water to push against.
    public private(set) var afloat = true

    /// Thrust at full throttle, m/s². Boost doubles it, as upstream's Shift.
    public static let thrust = 5.0
    /// Speed at full throttle without boost, where water drag matches thrust.
    public static let topSpeed = 14.0
    /// Reverse thrust, as a fraction (upstream 0.2; a little more, as there's no throttle).
    public static let reverse = 0.35
    /// Turning rate at full lock once moving, radians per second.
    public static let turnRate = 1.5
    /// How far above the sea the propeller may be and still push: this model doesn't bob, so
    /// a hull resting a little high still drives.
    public static let waterSlack = 0.5
    /// How far around the hull we look for shores and objects, metres.
    public static let hullRadius = 0.9

    public init(uid: UID, script: VehicleScript, position: SIMD3<Double>, rotation: simd_quatd) {
        self.uid = uid
        self.script = script
        self.position = position
        baseRotation = rotation
    }

    public var rotation: simd_quatd { simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation }

    /// The way the hull points, flat on the water.
    public var forwards: SIMD2<Double> {
        let f = rotation.act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        let flat = SIMD2(f.x, f.y)
        let length = simd_length(flat)
        return length > 1e-6 ? flat / length : SIMD2(0, 1)
    }

    /// Where a seat is, and which way it faces.
    public func seat(_ index: Int) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        script.seatToWorld(index, position: position, rotation: rotation)
    }

    /// The physics transform to tell others, at server time `time`.
    public func transform(at time: Double) -> ObjectPhysicsTransform {
        let q = rotation.normalized
        return ObjectPhysicsTransform(
            uid: uid, position: position,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)),
            linearVelocity: SIMD3(Float(velocity.x), Float(velocity.y), 0),
            angularVelocity: SIMD3(0, 0, Float(yawRate)), clientTime: time)
    }

    /// Moves on `dt` seconds. `throttle` is forwards (1) to backwards (-1), `steer` right (1) to
    /// left (-1). `ground` gives the terrain height (nil if unknown), `waterZ` the sea level, and
    /// `objects` what can be bumped into.
    public mutating func step(dt: Double, throttle: Double, steer: Double, boost: Bool, waterZ: Double,
                              ground: ((Double, Double) -> Double)? = nil, objects: CollisionWorld? = nil) {
        guard dt > 0 else { return }
        let f = forwards
        let right = SIMD2(f.y, -f.x)
        var along = simd_dot(velocity, f)
        var sideways = simd_dot(velocity, right)

        // As upstream, the propeller pushes only while it is under the water.
        let propeller = position + rotation.act(script.propellerPoint)
        afloat = propeller.z <= waterZ + Self.waterSlack
        if afloat {
            var push = min(max(throttle, -1), 1) * Self.thrust
            if push < 0 { push *= Self.reverse } else if boost { push *= 2 }
            // Drag goes with the square of speed: full thrust balances it at the top speed.
            let drag = Self.thrust * along * abs(along) / (Self.topSpeed * Self.topSpeed)
            along += (push - drag) * dt
        } else {
            // Run aground: stop.
            along *= exp(-6 * dt)
        }
        sideways *= exp(-3 * dt)

        // A rudder turns by the water flowing past it: none at a standstill, full by 3 m/s, and
        // the other way round going backwards.
        let grip = min(max(along / 3, -1), 1)
        let wanted = -min(max(steer, -1), 1) * Self.turnRate * grip
        yawRate += (wanted - yawRate) * min(1, 5 * dt)
        yaw += yawRate * dt

        let turned = forwards
        velocity = turned * along + SIMD2(turned.y, -turned.x) * sideways
        let next = SIMD2(position.x, position.y) + velocity * dt
        // Against something already (a jetty it was moored at), it may still move away.
        let room = clearance(next, objects: objects)
        if !isLand(next, waterZ: waterZ, ground: ground), room >= Self.hullRadius || room >= clearance(SIMD2(position.x, position.y), objects: objects) - 1e-4 {
            position.x = next.x
            position.y = next.y
        } else {
            velocity = .zero
        }
    }

    /// Whether the bow would run up onto land: ground above the sea.
    func isLand(_ p: SIMD2<Double>, waterZ: Double, ground: ((Double, Double) -> Double)?) -> Bool {
        guard let ground else { return false }
        let bow = p + forwards * Self.hullRadius
        return ground(bow.x, bow.y) > waterZ
    }

    /// How far the hull, a short upright span at `p` from the waterline up, is from the nearest
    /// solid object other than itself, up to `hullRadius`.
    func clearance(_ p: SIMD2<Double>, objects: CollisionWorld?) -> Double {
        let r = Self.hullRadius
        guard let objects else { return r }
        let bottom = SIMD3(p.x, p.y, position.z + 0.3)
        let top = SIMD3(p.x, p.y, position.z + 1.2)
        var nearest = r
        for t in objects.triangles(from: bottom - SIMD3(r, r, r), to: top + SIMD3(r, r, r), excluding: uid) where t.owner != uid && abs(t.normal.z) < 0.7 {
            // Walls only: the water's surface, a jetty's deck or a floor below are not in the way.
            let (a, b) = Geometry.closestPoints(segment: bottom, top, triangle: t)
            nearest = min(nearest, simd_distance(a, b))
        }
        return nearest
    }
}
