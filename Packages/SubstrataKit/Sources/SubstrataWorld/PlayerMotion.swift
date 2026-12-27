import Foundation
import SubstrataProtocol

/// Walking our own avatar, after upstream gui_client/PlayerPhysics.cpp: walk at 3 m/s, run five
/// times as fast, jump at 4.5 m/s, fall under gravity, and steer only a little in the air.
///
/// Upstream moves a Jolt character capsule through the world's collision meshes. Here the
/// capsule is pushed sideways out of walls (anything steeper than 50°), stands on the highest
/// floor or terrain under it, walks up steps up to 0.4 m and bumps its head on ceilings.
public struct PlayerMotion: Sendable, Equatable {
    public static let moveSpeed: Double = 3
    /// Upstream `run_factor`: how much faster running is.
    public static let runFactor: Double = 5
    public static let jumpSpeed: Double = 4.5
    /// Upstream `max_air_speed`: how fast sideways speed can change in the air, m/s².
    public static let maxAirAcceleration: Double = 8
    public static let gravity: Double = 9.81
    public static let eyeHeight: Double = 1.67
    /// Ground this far below the feet is still stood on, so walking downhill doesn't hop.
    public static let stepDown: Double = 0.3
    /// Upstream allows a jump pressed this long before landing.
    public static let jumpPeriod: Double = 0.1

    /// Upstream `AvatarGraphics::ANIM_STATE_*`.
    public static let animStateInAir: UInt32 = 1
    public static let animStateFlying: UInt32 = 2
    public static let animStateMoveImpulseZero: UInt32 = 4

    /// Where the eyes are (Substrata, z up), as avatar positions are sent.
    public var position: SIMD3<Double>
    public var velocity: SIMD3<Double> = .zero
    /// The way we face, radians around z: 0 faces +x.
    public var heading: Double
    /// How far the view looks above the horizontal, radians. Flying forwards goes this way, as
    /// upstream flies along the camera's forwards vector.
    public var pitch: Double = 0
    /// Upstream fly mode (F on desktop): no gravity, and moving up and down.
    public var flying = false
    public private(set) var onGround = false
    /// The object we stand on, if any (not the terrain): a moving one carries us along
    /// (`carry`), as upstream's player on a kinematic platform.
    public private(set) var standingOn: UID?
    /// Whether the last step had no move input.
    public private(set) var moveImpulseZero = true
    private var sinceJumpPressed: Double = .infinity
    /// The objects we bumped into or stood on in the last step, for their scripts'
    /// `onUserTouchedObject` (upstream's character contacts).
    public private(set) var touched: Set<UID> = []

    public init(position: SIMD3<Double>, heading: Double = 0) {
        self.position = position
        self.heading = heading
    }

    public var forwards: SIMD3<Double> { SIMD3(cos(heading), sin(heading), 0) }
    public var right: SIMD3<Double> { SIMD3(sin(heading), -cos(heading), 0) }
    public var feet: SIMD3<Double> { position - SIMD3(0, 0, Self.eyeHeight) }

    /// The low byte of the transform update flags, which tells others which animation to play.
    public var animState: UInt32 {
        (onGround ? 0 : Self.animStateInAir) | (flying ? Self.animStateFlying : 0)
            | (moveImpulseZero ? Self.animStateMoveImpulseZero : 0)
    }

    /// Moves us with what we stand on: `carry` takes a point on it from where it was to where
    /// it is now, and it turned `turn` radians about z (we turn with it).
    public mutating func carry(_ carry: (SIMD3<Double>) -> SIMD3<Double>, turn: Double) {
        position = carry(feet) + SIMD3(0, 0, Self.eyeHeight)
        heading += turn
    }

    /// Asks for a jump, taken on the ground within `jumpPeriod`.
    public mutating func jump() { sinceJumpPressed = 0 }

    /// Moves on by `dt` seconds over ground alone (no objects). See `step(dt:move:run:surroundings:)`.
    public mutating func step(dt: Double, move: SIMD2<Double>, run: Bool, groundHeight: ((Double, Double) -> Double)?) {
        step(dt: dt, move: move, run: run, surroundings: groundHeight.map { Surroundings(groundHeight: $0) })
    }

    /// What we walk on and into: the ground's height at a point, and the solid objects around.
    public struct Surroundings {
        public var groundHeight: (Double, Double) -> Double
        public var objects: CollisionWorld?

        public init(groundHeight: @escaping (Double, Double) -> Double, objects: CollisionWorld? = nil) {
            self.groundHeight = groundHeight
            self.objects = objects
        }
    }

    /// The capsule we collide as, after upstream: 0.3 m radius, 1.9 m tall.
    public static let radius: Double = 0.3
    public static let height: Double = 1.9
    /// Upstream `mWalkStairsStepUp`: steps this high are walked up.
    public static let stepUp: Double = 0.4
    /// Surfaces at most this steep are stood on (Jolt's default 50°); steeper ones are walls.
    public static let maxSlopeCos: Double = cos(50 * Double.pi / 180)
    /// The furthest we move between collision checks, in metres.
    static let maxSubstep: Double = 0.15

    /// Moves on by `dt` seconds. `move` is forwards and right, each -1 to 1, and `vertical` is
    /// up (1) or down (-1) while flying. `surroundings` is nil while the ground isn't known,
    /// which keeps us from falling (upstream turns gravity off until the area around has loaded).
    public mutating func step(dt: Double, move: SIMD2<Double>, run: Bool, vertical: Double = 0, surroundings: Surroundings?) {
        guard dt > 0 else { return }
        touched = []
        var input = move
        let length = (input * input).sum().squareRoot()
        if length > 1 { input /= length }
        let up = flying ? min(max(vertical, -1), 1) : 0
        moveImpulseZero = length < 1e-4 && up == 0
        let ahead = flying ? SIMD3(cos(heading) * cos(pitch), sin(heading) * cos(pitch), sin(pitch)) : forwards
        let desired = (ahead * input.x + right * input.y + SIMD3(0, 0, up)) * Self.moveSpeed * (run ? Self.runFactor : 1)
        sinceJumpPressed += dt

        guard let surroundings else {
            velocity = desired
            position += velocity * dt
            onGround = true
            standingOn = nil
            return
        }

        if flying {
            // Upstream: keep the speed but turn it towards where we're going, and speed up
            // that way; let go, and we slow to a stop.
            let speed = Geometry.length(velocity)
            let wanted = Geometry.length(desired) < 1e-4 ? SIMD3<Double>.zero : desired / Geometry.length(desired) * speed
            velocity += (desired * 3 + (wanted - velocity) * 2) * dt
            sinceJumpPressed = .infinity
        } else if onGround {
            velocity = SIMD3(desired.x, desired.y, 0)
            if sinceJumpPressed < Self.jumpPeriod {
                velocity.z = Self.jumpSpeed
                onGround = false
                sinceJumpPressed = .infinity
            }
        } else {
            // In the air, sideways speed turns towards what's asked for, but only so fast.
            var change = SIMD2(desired.x - velocity.x, desired.y - velocity.y)
            let changeLength = (change * change).sum().squareRoot()
            let maxChange = Self.maxAirAcceleration * dt
            if changeLength > maxChange { change *= maxChange / changeLength }
            velocity.x += change.x
            velocity.y += change.y
            velocity.z = max(velocity.z - Self.gravity * dt, -100)
        }

        // The triangles we might touch this step, found once.
        let travel = Geometry.length(velocity * dt)
        var triangles: [CollisionTriangle] = []
        if let objects = surroundings.objects {
            let reach = travel + Self.radius + Self.stepUp + 0.5
            let f = feet
            triangles = objects.triangles(from: f - SIMD3(reach, reach, reach),
                                          to: f + SIMD3(reach, reach, reach + Self.height))
        }
        let walls = triangles.filter { abs($0.normal.z) < Self.maxSlopeCos }
        let floors = triangles.filter { abs($0.normal.z) >= Self.maxSlopeCos }

        let substeps = min(max(Int((travel / Self.maxSubstep).rounded(.up)), 1), 40)
        let h = dt / Double(substeps)
        for _ in 0 ..< substeps {
            advance(h, walls: walls, floors: floors, groundHeight: surroundings.groundHeight)
        }
    }

    private mutating func advance(_ h: Double, walls: [CollisionTriangle], floors: [CollisionTriangle],
                                  groundHeight: (Double, Double) -> Double) {
        var f = feet
        let before = f

        // Sideways, pushed out of walls and sliding along them.
        f.x += velocity.x * h
        f.y += velocity.y * h
        if !walls.isEmpty {
            // Low edges are stepped over, so the bottom of the capsule is lifted by the step
            // height while walking on the ground.
            let lift = onGround && !flying ? Self.stepUp : 0.05
            for (normal, owner) in Self.pushOut(&f, walls: walls, lift: lift, from: before) {
                if let owner { touched.insert(owner) }
                let into = velocity.x * normal.x + velocity.y * normal.y
                if into < 0 {
                    velocity.x -= into * normal.x
                    velocity.y -= into * normal.y
                }
            }
        }

        // Up or down.
        f.z += velocity.z * h
        if velocity.z > 0, let ceiling = Self.lowestCeiling(above: f.x, f.y, from: before.z + Self.height,
                                                            to: f.z + Self.height, floors: floors) {
            f.z = ceiling - Self.height
            velocity.z = 0
        }

        // Standing: the highest surface under us, no higher than a step up.
        let top = max(before.z, f.z) + (onGround && !flying ? Self.stepUp : 0.05)
        let (ground, groundOwner) = Self.groundHeight(at: f, below: top, floors: floors, terrain: groundHeight)
        let above = f.z - ground
        if let groundOwner, above <= Self.stepDown { touched.insert(groundOwner) }
        standingOn = !flying && above <= Self.stepDown ? groundOwner : nil
        if flying {
            // Flying stops at the ground, without sticking to it.
            if above <= 0 {
                f.z = ground
                velocity.z = max(velocity.z, 0)
            }
            onGround = above <= 1e-6
        } else if above <= 0 || (onGround && velocity.z <= 0 && above <= Self.stepDown) {
            f.z = ground
            velocity.z = 0
            onGround = true
            // A jump pressed just before landing.
            if sinceJumpPressed < Self.jumpPeriod {
                velocity.z = Self.jumpSpeed
                onGround = false
                sinceJumpPressed = .infinity
            }
        } else {
            onGround = false
        }
        position = f + SIMD3(0, 0, Self.eyeHeight)
    }

    /// Where we stand at `f`: the terrain, or the highest floor below `top` within the
    /// capsule's footprint (sampled at its centre and around it, so we stand on edges).
    static func groundHeight(at f: SIMD3<Double>, below top: Double, floors: [CollisionTriangle],
                             terrain: (Double, Double) -> Double) -> (height: Double, owner: UID?) {
        var best = terrain(f.x, f.y)
        var owner: UID?
        guard !floors.isEmpty else { return (best, nil) }
        let r = radius * 0.7
        let samples: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(r, 0), SIMD2(-r, 0), SIMD2(0, r), SIMD2(0, -r)]
        for t in floors {
            for s in samples {
                guard let z = Geometry.heightOf(t, x: f.x + s.x, y: f.y + s.y), z <= top, z > best else { continue }
                best = z
                owner = t.owner
            }
        }
        return (best, owner)
    }

    /// The lowest flat surface above our head as it rises from `from` to `to`.
    static func lowestCeiling(above x: Double, _ y: Double, from: Double, to: Double, floors: [CollisionTriangle]) -> Double? {
        var best: Double?
        for t in floors {
            guard let z = Geometry.heightOf(t, x: x, y: y), z >= from - 1e-6, z <= to else { continue }
            if best == nil || z < best! { best = z }
        }
        return best
    }

    /// Moves feet `f` out of the walls the capsule overlaps, sideways only. Returns the
    /// (horizontal, unit) directions it was pushed in.
    static func pushOut(_ f: inout SIMD3<Double>, walls: [CollisionTriangle], lift: Double, from before: SIMD3<Double>) -> [(normal: SIMD2<Double>, owner: UID?)] {
        var normals: [(normal: SIMD2<Double>, owner: UID?)] = []
        for _ in 0 ..< 4 {
            var moved = false
            for t in walls {
                let bottom = f + SIMD3(0, 0, lift + radius)
                let top = f + SIMD3(0, 0, height - radius)
                // Quick reject by box.
                let lo = SIMD3(f.x - radius, f.y - radius, bottom.z - radius)
                let hi = SIMD3(f.x + radius, f.y + radius, top.z + radius)
                guard Geometry.overlaps(t.boundsMin, t.boundsMax, lo, hi) else { continue }
                let (onSegment, onTriangle) = Geometry.closestPoints(segment: bottom, top, triangle: t)
                var away = SIMD2(onSegment.x - onTriangle.x, onSegment.y - onTriangle.y)
                let gap = Geometry.length(onSegment - onTriangle)
                guard gap < radius - 1e-6 else { continue }
                var awayLength = (away * away).sum().squareRoot()
                var needed: Double
                if awayLength < 1e-6 {
                    // Touching the wall's face: away is along its normal, to the side we came from.
                    away = SIMD2(t.normal.x, t.normal.y)
                    let side = Geometry.dot(t.normal, before + SIMD3(0, 0, height / 2) - t.a)
                    if side < 0 { away = -away }
                    awayLength = (away * away).sum().squareRoot()
                    guard awayLength > 1e-9 else { continue }
                    needed = (radius - gap) / awayLength
                } else {
                    // Out along the horizontal until the gap is a radius.
                    let vertical = max(gap * gap - awayLength * awayLength, 0)
                    needed = (radius * radius - vertical).squareRoot() - awayLength
                }
                let direction = away / awayLength
                guard needed.isFinite, needed > 0 else { continue }
                f.x += direction.x * (needed + 1e-4)
                f.y += direction.y * (needed + 1e-4)
                normals.append((direction, t.owner))
                moved = true
            }
            if !moved { break }
        }
        return normals
    }
}
