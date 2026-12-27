import Foundation
import simd
import SubstrataProtocol

/// Flying a hover car. Upstream (gui_client/HoverCarPhysics.cpp) holds a Jolt body up with a
/// force that exactly cancels gravity, so it hangs where it is; up and down push it 0.6 g
/// either way, the throttle pushes it along at 10 m/s², steering turns it at up to 2 rad/s
/// and rolls it into the turn, and air drag and lift from its top, sides and front (by area)
/// slow it and turn its travel towards the way it faces. This is that without the rigid
/// body: it stays level but for the roll, keeps clear of the ground below it, and stops
/// against walls.
public struct HoverCarMotion: Sendable {
    public let uid: UID
    public let script: VehicleScript
    /// The object's origin.
    public private(set) var position: SIMD3<Double>
    public let baseRotation: simd_quatd
    public private(set) var yaw: Double = 0
    public private(set) var yawRate: Double = 0
    /// Rolled into turns, about the way it faces.
    public private(set) var roll: Double = 0
    public private(set) var velocity = SIMD3<Double>.zero
    let mass: Double
    /// How high it hovers over the ground at the lowest: as high as it was found.
    let hoverHeight: Double

    public static let gravity = 9.81
    public static let thrust = 10.0
    public static let lift = 0.6
    public static let turnRate = 2.0
    /// Upstream's areas, m²: front, sides, top.
    public static let areas = (front: 2.0, side: 4.0, top: 8.0)
    public static let airDensity = 1.293
    public static let hullRadius = 1.2

    public init(uid: UID, script: VehicleScript, position: SIMD3<Double>, rotation: simd_quatd, mass: Double,
                ground: ((Double, Double) -> Double)? = nil, objects: CollisionWorld? = nil) {
        self.uid = uid
        self.script = script
        self.position = position
        baseRotation = rotation
        self.mass = mass.isFinite && mass > 1 ? mass : 50
        let floor = SnowboardMotion.floor(at: SIMD2(position.x, position.y), below: position.z + 0.3, ground: ground, objects: objects, ignoring: uid)
        hoverHeight = floor.map { min(max(position.z - $0, 0.2), 2) } ?? 0.5
    }

    public var rotation: simd_quatd {
        let level = simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation
        let f = level.act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        return simd_quatd(angle: roll, axis: simd_length(f) > 1e-6 ? simd_normalize(f) : SIMD3(0, 1, 0)) * level
    }

    /// The way it faces, flat.
    public var forwards: SIMD2<Double> {
        let f = (simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation).act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        let flat = SIMD2(f.x, f.y)
        let length = simd_length(flat)
        return length > 1e-6 ? flat / length : SIMD2(0, 1)
    }

    public func seat(_ index: Int) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        script.seatToWorld(index, position: position, rotation: rotation)
    }

    public func transform(at time: Double) -> ObjectPhysicsTransform {
        let q = rotation.normalized
        return ObjectPhysicsTransform(
            uid: uid, position: position,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)),
            linearVelocity: SIMD3<Float>(velocity), angularVelocity: SIMD3(0, 0, Float(yawRate)), clientTime: time)
    }

    /// `throttle` forwards (1) to backwards (-1), `steer` right (1) to left (-1), `vertical`
    /// up (1) to down (-1).
    public mutating func step(dt: Double, throttle: Double, steer: Double, vertical: Double,
                              ground: ((Double, Double) -> Double)?, objects: CollisionWorld?) {
        guard dt > 0 else { return }
        let f2 = forwards
        let f = SIMD3(f2.x, f2.y, 0)
        let right = SIMD3(f2.y, -f2.x, 0)
        let up = SIMD3<Double>(0, 0, 1)
        let accel = f * (Self.thrust * min(max(throttle, -1), 1)) + up * (Self.lift * Self.gravity * min(max(vertical, -1), 1))

        let v = simd_length(velocity)
        var resistance = SIMD3<Double>.zero
        if v > 1e-3 {
            let dir = velocity / v
            let q = 0.5 * Self.airDensity * v * v / mass
            // Drag on whatever faces the air.
            let drag = 0.2 * Self.areas.front * abs(simd_dot(dir, f)) + 0.5 * Self.areas.side * abs(simd_dot(dir, right))
                + 0.75 * Self.areas.top * abs(simd_dot(dir, up))
            resistance += dir * (q * drag)
            // Lift from a surface the air meets at a shallow angle (under 25°), across the flow,
            // pushing back against the slip: this is what makes it go where it points.
            for (normal, area) in [(up, Self.areas.top), (right, Self.areas.side)] {
                let along = simd_dot(dir, normal)
                guard abs(along) < sin(25 * Double.pi / 180), abs(along) > 1e-6 else { continue }
                let across = normal - dir * along
                guard simd_length(across) > 1e-3 else { continue }
                resistance += simd_normalize(across) * (q * 2 * area * along)
            }
        }
        // The air slows it, never sends it back.
        if simd_length(resistance) * dt > v { resistance = simd_normalize(resistance) * (v / dt) }
        velocity += (accel - resistance) * dt

        let wanted = -min(max(steer, -1), 1) * Self.turnRate
        yawRate += (wanted - yawRate) * (1 - exp(-1.5 * dt))
        yaw += yawRate * dt
        let wantedRoll = 0.4 * min(max(steer, -1), 1)
        roll += (wantedRoll - roll) * (1 - exp(-3 * dt))

        var next = position + velocity * dt
        // Walls: stop moving into them (anything already touching may be left).
        let room = clearance(next, objects: objects)
        if room < Self.hullRadius, room < clearance(position, objects: objects) - 1e-4 {
            velocity.x = 0
            velocity.y = 0
            next.x = position.x
            next.y = position.y
        }
        // Never lower than it hovers over what's under it.
        let below = SnowboardMotion.floor(at: SIMD2(next.x, next.y), below: max(position.z, next.z), ground: ground, objects: objects, ignoring: uid)
        if let below, next.z < below + hoverHeight {
            next.z = below + hoverHeight
            velocity.z = max(velocity.z, 0)
        }
        position = next
    }

    /// How far the hull at `p` is from a wall, up to `hullRadius`.
    func clearance(_ p: SIMD3<Double>, objects: CollisionWorld?) -> Double {
        let r = Self.hullRadius
        guard let objects else { return r }
        let bottom = p + SIMD3(0, 0, 0.3)
        let top = p + SIMD3(0, 0, 1.2)
        var nearest = r
        for t in objects.triangles(from: bottom - SIMD3(r, r, r), to: top + SIMD3(r, r, r), excluding: uid) where t.owner != uid && abs(t.normal.z) < 0.7 {
            let (a, b) = Geometry.closestPoints(segment: bottom, top, triangle: t)
            nearest = min(nearest, simd_distance(a, b))
        }
        return nearest
    }
}
