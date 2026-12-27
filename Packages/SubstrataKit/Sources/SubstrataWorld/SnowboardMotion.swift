import Foundation
import simd
import SubstrataProtocol

/// Riding a snowboard over the ground, as upstream gui_client/SnowboardPhysics.cpp without its
/// Jolt body: the board points along its model's +y (after `model_to_y_forwards`) and the
/// rider stands across it. The stick pushes towards whichever end leads (`push_acceleration`),
/// pulling back brakes (`brake_acceleration`), and steering turns at `turn_rate`, but only
/// once moving: a board pivots by carving, banking onto its inside edge, and the edge's grip
/// turns the travel with it. Sideways slip is held back only weakly by a flat base and
/// strongly by an edge. Gravity pulls it down slopes, snow friction and air drag slow it, and
/// it follows the terrain and the tops of objects, stepping up small ledges, falling off big
/// ones and stopping at walls.
///
/// A hoverboard (`script.hovers`) rides the same way, floating `hoverHeight` up with a gentle
/// bob, and skims over water rather than sinking to the bed.
///
/// A snowboard's own tricks (a 360, a backflip, a tail grab), its crouch and its spray are in
/// SnowboardTricks.swift.
public struct SnowboardMotion: Sendable {
    public let uid: UID
    public let script: VehicleScript
    /// The object's origin.
    public private(set) var position: SIMD3<Double>
    public let baseRotation: simd_quatd
    public private(set) var yaw: Double = 0
    /// How fast the board turned on the ground at the last step, radians per second.
    public private(set) var yawRate: Double = 0
    /// Travel over the ground, and falling speed.
    public private(set) var groundVelocity = SIMD2<Double>.zero
    public internal(set) var verticalSpeed: Double = 0
    public internal(set) var onGround = true
    /// Which end leads (1 the nose, -1 the tail): pushing goes that way, as upstream keeps the
    /// feet planted when travel reverses.
    public private(set) var leading: Double = 1
    /// Steering as eased in (upstream `steering`).
    public private(set) var steering: Double = 0
    /// How high the origin rides above the ground under it, from where it was found lying
    /// (a hoverboard: its hover height).
    let rideHeight: Double
    /// A hoverboard's bob: how far it is above its ride height now, and where in the bob it is.
    public private(set) var bob: Double = 0
    private var bobPhase: Double = 0
    /// The ground under the board's middle at the last step, if any was found.
    public private(set) var floorBelow: Double?

    /// How far a hoverboard bobs up and down, metres, and how many times a second.
    public static let bobHeight = 0.022
    public static let bobRate = 0.55
    /// A kickflip's turn of the board about its length so far, radians (0 when not flipping).
    public private(set) var flip: Double = 0
    private var flipping = false
    /// How long a kickflip's whole turn takes, seconds.
    public static let flipDuration = 0.5
    /// How far the board is banked onto its edge in a turn, radians about its length, positive
    /// with its top towards its right (upstream: tan(bank) = v · yaw rate / g, at most 35°).
    public private(set) var bank: Double = 0
    /// How much further the rider leans into the turn than the board, radians, the same way:
    /// upstream's `rider_lean`, so board and rider together lean as far as the turn needs
    /// (at most 45° more).
    public private(set) var riderLean: Double = 0
    /// A hoverboard turns this fraction of its full rate even when stopped, so it can be
    /// pointed away from a wall.
    public static let hoverPivot = 0.45

    /// Turning in the air: a 360 and a backflip, which may run together. The rider is strapped
    /// on, so both turn with the board.
    public internal(set) var spin: AirTurn?
    public internal(set) var backflip: AirTurn?
    /// Whether the rider means to hold the back of the board (the button is held), and how far
    /// the hand has got there (0 to 1): only in the air, and let go before landing.
    public var wantsGrab = false
    public internal(set) var grab: Double = 0
    /// How far a held Jump has charged (0 to 1), which sinks the rider.
    public var charge: Double = 0
    /// A snowboarder's crouch, as upstream's: 0 standing, 1 fully crouched at speed, up to 1.5.
    public internal(set) var crouch: Double = 0.4
    /// How hard the last landing still presses the rider down, 0 to 1.
    var landing: Double = 0
    /// How long since leaving the ground, seconds.
    public internal(set) var airTime: Double = 0
    /// How fast the board landed in the last step, m/s downwards, or 0 if it didn't.
    public internal(set) var landedAt: Double = 0
    /// How fast the ground has been rising under the board, m/s: off the top of a ramp or in
    /// a jump, it keeps going up at that.
    public internal(set) var climb: Double = 0
    /// Which way the ground under a snowboard faces, eased: the board lies along slopes.
    var groundNormal = SIMD3<Double>(0, 0, 1)
    /// The snow thrown up at the last step (`spray`).
    var scrape = Scrape()
    /// The board's size.
    public let size: BoardSize

    public static let gravity = 9.81
    /// Highest ledge the board rides up.
    public static let stepUp = 0.4
    /// Snow friction for a waxed base, and air drag per (m/s)² (upstream: ρ 0.9, CdA 0.5, 80 kg).
    public static let friction = 0.05
    public static let drag = 0.9 * 0.5 / (2 * 80)

    public init(uid: UID, script: VehicleScript, position: SIMD3<Double>, rotation: simd_quatd,
                size: BoardSize? = nil,
                ground: ((Double, Double) -> Double)? = nil, objects: CollisionWorld? = nil) {
        self.uid = uid
        self.size = size ?? BoardSize()
        self.script = script
        self.position = position
        // A snowboard left lying along a slope (or on its back) is set level first: it tilts to
        // the ground as it rides.
        let up = rotation.act(script.modelToYForwards.inverse.act(SIMD3(0, 0, 1)))
        baseRotation = script.hovers || up.z > 1 - 1e-9 ? rotation : (simd_quatd(from: simd_normalize(up), to: SIMD3(0, 0, 1)) * rotation).normalized
        let floor = Self.floor(at: SIMD2(position.x, position.y), below: position.z + 0.2, ground: ground, objects: objects, ignoring: uid)
        floorBelow = floor
        if script.hovers {
            rideHeight = script.hoverHeight
        } else {
            // Its base on the snow when its size is known. A summoned board appears a little up
            // in the air (upstream drops it), and used to ride at that height.
            let lying = floor.map { min(max(position.z - $0, 0), 0.5) } ?? 0
            rideHeight = size.map { min(lying, $0.bottom + 0.01) } ?? lying
        }
    }

    /// The board's heading, without any kickflip: where the rider stands.
    public var rotation: simd_quatd { simd_quatd(angle: yaw, axis: SIMD3(0, 0, 1)) * baseRotation }

    /// The board as drawn: `rotation` banked into a turn and turned by any kickflip, both
    /// about its length.
    public var boardRotation: simd_quatd {
        guard flip != 0 || bank != 0 || !script.hovers else { return rotation }
        let a = along
        return airTurn * lie * simd_quatd(angle: flip + bank, axis: SIMD3(a.x, a.y, 0)) * rotation
    }

    /// Where the rider stands: the board's heading, leaning into a turn with the board and a
    /// little further, about the line through the feet, as upstream leans the rider about
    /// the bindings. No kickflip: the board turns under the feet.
    ///
    /// A snowboarder is strapped on: they turn exactly with the board, and lean further from
    /// the ankles up (`riderLean`, drawn by the avatar's pose).
    public var riderRotation: simd_quatd {
        guard script.hovers else { return boardRotation }
        let lean = bank + riderLean
        guard lean != 0 else { return rotation }
        let a = along
        return simd_quatd(angle: lean, axis: SIMD3(a.x, a.y, 0)) * rotation
    }

    /// How far through a kickflip it is (0 to 1), or nil when not flipping.
    public var kickflipProgress: Double? { flipping ? flip / (2 * .pi) : nil }

    /// How much faster a fully charged jump (Jump held down) leaves the ground.
    public static let chargedJumpBoost = 0.6

    /// Leaves the ground, flipping the board under the rider if `kickflip`; `charge` (0 to 1,
    /// from holding Jump) makes it higher. In the air, a kickflip starts the board flipping
    /// there. False when there is nothing to do: in the air without a kickflip, or already
    /// flipping.
    @discardableResult
    public mutating func jump(kickflip: Bool = false, charge: Double = 0) -> Bool {
        guard onGround else {
            guard kickflip, !flipping else { return false }
            flipping = true
            flip = 0
            return true
        }
        verticalSpeed = script.jumpSpeed * (1 + Self.chargedJumpBoost * min(max(charge, 0), 1)) + (script.hovers ? 0 : min(max(climb, 0), Self.maxClimb))
        onGround = false
        airTime = 0
        if kickflip {
            flipping = true
            flip = 0
        }
        return true
    }

    /// The way the nose points, flat: the board's +y.
    public var along: SIMD2<Double> {
        let a = rotation.act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        let flat = SIMD2(a.x, a.y)
        let length = simd_length(flat)
        return length > 1e-6 ? flat / length : SIMD2(0, 1)
    }

    /// Speed over the ground.
    public var speed: Double { simd_length(groundVelocity) }
    /// Speed towards the nose (negative riding tail first).
    public var forwardSpeed: Double { simd_dot(groundVelocity, along) }

    public func seat(_ index: Int) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        script.seatToWorld(index, position: drawnPosition, rotation: riderRotation)
    }

    public var velocity: SIMD3<Double> { SIMD3(groundVelocity.x, groundVelocity.y, verticalSpeed) }

    public func transform(at time: Double) -> ObjectPhysicsTransform {
        let q = boardRotation.normalized
        return ObjectPhysicsTransform(
            uid: uid, position: drawnPosition,
            rotation: SIMD4(Float(q.imag.x), Float(q.imag.y), Float(q.imag.z), Float(q.real)),
            linearVelocity: SIMD3<Float>(velocity), angularVelocity: SIMD3<Float>(angularVelocity), clientTime: time)
    }

    /// `push` forwards (1) or braking (-1), `steer` right (1) or left (-1). A hoverboard
    /// floats over water at `waterZ`, where the world has a sea.
    public mutating func step(dt: Double, push: Double, steer: Double,
                              ground terrain: ((Double, Double) -> Double)?, objects: CollisionWorld?, waterZ: Double? = nil) {
        guard dt > 0 else { return }
        let hovers = script.hovers
        // Over the sea, a hoverboard's ground is the water's surface.
        let ground: ((Double, Double) -> Double)? = if hovers, let waterZ {
            { x, y in max(terrain?(x, y) ?? -.infinity, waterZ) }
        } else {
            terrain
        }
        if hovers {
            // Physics runs without the bob; it goes back on at the end.
            position.z -= bob
            bob = 0
            bobPhase = (bobPhase + dt * Self.bobRate * 2 * .pi).truncatingRemainder(dividingBy: 2 * .pi)
        }
        defer {
            if hovers {
                // The ground under it, for the glow. Then the bob, only while floating at its
                // height, not in the air off a ledge.
                floorBelow = Self.floor(at: SIMD2(position.x, position.y), below: position.z - rideHeight + 0.05,
                                        ground: ground, objects: objects, ignoring: uid)
                bob = onGround ? Self.bobHeight * sin(bobPhase) : 0
                position.z += bob
            }
        }
        landedAt = 0
        scrape = Scrape()
        yawRate = 0
        defer { if !hovers { stepRider(dt: dt) } }
        let here = SIMD2(position.x, position.y)
        let feet = position.z - rideHeight
        let steerInput = min(max(steer, -1), 1)
        steering += (steerInput - steering) * (1 - exp(-8 * dt))
        if flipping {
            flip += 2 * .pi * dt / Self.flipDuration
            if flip >= 2 * .pi {
                flip = 0
                flipping = false
            }
        }

        let f = along
        if onGround {
            let right = SIMD2(f.y, -f.x)
            var forwardSpeed = simd_dot(groundVelocity, f)
            if forwardSpeed > 0.5 { leading = 1 } else if forwardSpeed < -0.5 { leading = -1 }

            // Downhill: the slope under the board, from the ground either side of it.
            func height(_ d: SIMD2<Double>) -> Double {
                Self.floor(at: here + d, below: feet + Self.stepUp, ground: ground, objects: objects, ignoring: uid) ?? feet
            }
            let slope = SIMD2(height(SIMD2(0.5, 0)) - height(SIMD2(-0.5, 0)), height(SIMD2(0, 0.5)) - height(SIMD2(0, -0.5)))
            let tilt = (1 + simd_length_squared(slope)).squareRoot()
            if !hovers {
                let normal = SIMD3(-slope.x, -slope.y, 1) / tilt
                groundNormal = simd_normalize(groundNormal + (normal - groundNormal) * (1 - exp(-12 * dt)))
            }
            let load = Self.gravity / tilt
            var accel = -slope * (Self.gravity / tilt)
            // A hoverboard pushes either way along itself: back on the stick brakes it, then
            // rides it backwards. A snowboard pushes towards whichever end leads.
            let alongSpeed = simd_dot(groundVelocity, f)
            let braking = hovers ? push * alongSpeed < 0 && abs(alongSpeed) > 0.3 : push < 0
            if hovers {
                if !braking { accel += f * (min(max(push, -1), 1) * script.pushAcceleration) }
            } else {
                accel += f * (leading * min(max(push, 0), 1) * script.pushAcceleration)
            }
            groundVelocity += accel * dt

            // Banked onto an edge while carving (upstream: tan(bank) = v · yaw rate / g), the
            // edge grips; flat, the base lets it slip sideways.
            let carve = min(max(speed / 3, 0), 1)
            let yawRate = -steering * script.turnRate * (hovers ? max(carve, Self.hoverPivot) : carve)
            forwardSpeed = simd_dot(groundVelocity, f)
            let bank = min(max(atan2(-forwardSpeed * yawRate, load), -35 * .pi / 180), 35 * .pi / 180)
            let edge = min(abs(sin(bank)) / sin(35 * .pi / 180), 1)
            // Drawn banked and leaning, eased as upstream's righting torque and rider_lean.
            self.bank += (bank - self.bank) * (1 - exp(-8 * dt))
            let leanTarget = Self.lean(forwardSpeed: forwardSpeed, yawRate: yawRate, bank: self.bank, gravity: load)
            riderLean += (leanTarget - riderLean) * (1 - exp(-6 * dt))
            let sideways = simd_dot(groundVelocity, right)
            self.yawRate = yawRate
            scrape = Scrape(edge: edge, sideways: sideways, braking: braking ? min(abs(push), 1) : 0)
            let gripLimit = load * (0.12 + 1.1 * edge)
            var resistance = right * min(max(sideways * (0.6 + 4.4 * edge), -gripLimit), gripLimit)
            let v = simd_length(groundVelocity)
            if v > 1e-3 {
                let dir = groundVelocity / v
                resistance += groundVelocity * (Self.drag * v) + dir * (Self.friction * load)
                if braking { resistance += dir * min(script.brakeAcceleration * min(abs(push), 1), load * 1.1) }
            }
            // Resistance slows, never reverses.
            let most = v / dt
            if simd_length(resistance) > most { resistance = simd_normalize(resistance) * most }
            groundVelocity -= resistance * dt
            if simd_length(groundVelocity) < 1e-4 { groundVelocity = .zero }
            yaw += yawRate * dt
        } else {
            // In the air, the board comes level and the rider upright.
            bank -= bank * (1 - exp(-3 * dt))
            riderLean -= riderLean * (1 - exp(-6 * dt))
            if steerInput != 0 {
                // A little twist in the air.
                yaw -= steering * script.turnRate * 0.6 * dt
            }
        }

        var next = here + groundVelocity * dt
        let nextFeet = feet + verticalSpeed * dt
        // Into the side of an object: slide along it if one way along x or y keeps clear,
        // else stop (but anything already touching may be left). Stopping dead whenever a
        // move came closer left a board brushing a wall stuck there.
        let room = clearance(next, feet: feet, objects: objects)
        let roomHere = room < Self.riderRadius ? clearance(here, feet: feet, objects: objects) : Self.riderRadius
        if room < Self.riderRadius, room < roomHere - 1e-4 {
            let parts = [SIMD2(groundVelocity.x, 0), SIMD2(0, groundVelocity.y)]
                .filter { simd_length($0) > 1e-3 }
                .sorted { simd_length($0) > simd_length($1) }
            let slide = parts.first { part in
                let c = clearance(here + part * dt, feet: feet, objects: objects)
                return c >= Self.riderRadius || c >= roomHere - 1e-4
            }
            guard let slide else {
                groundVelocity = .zero
                return
            }
            groundVelocity = slide
            next = here + slide * dt
        }
        if let floor = Self.floor(at: next, below: max(feet, nextFeet) + Self.stepUp, ground: ground, objects: objects, ignoring: uid) {
            if !hovers { floorBelow = floor }
            // On the way up, only ground that rises to meet it: a jump's first step (5 cm at
            // 60 frames a second) used to land again at once.
            let near = verticalSpeed > 0 ? 0 : 0.05
            if floor >= nextFeet - near || (onGround && floor >= feet - Self.stepUp && !leavesRamp(floor: floor, feet: feet, dt: dt)) {
                // Riding on, over small bumps and down small drops.
                if onGround {
                    climb += ((floor - feet) / dt - climb) * (1 - exp(-10 * dt))
                } else {
                    landedAt = max(-verticalSpeed, 0)
                    climb = 0
                }
                position = SIMD3(next.x, next.y, floor + rideHeight)
                verticalSpeed = 0
                onGround = true
                // Landed before a kickflip finished: the board is back under the feet.
                if flipping {
                    flipping = false
                    flip = 0
                }
            } else {
                // Off a ledge.
                fall(to: next, from: nextFeet, dt: dt)
            }
        } else if Self.floor(at: next, below: .infinity, ground: ground, objects: objects, ignoring: uid) != nil {
            // Something higher than a step: a wall.
            groundVelocity = .zero
        } else {
            fall(to: next, from: nextFeet, dt: dt)
        }
    }

    /// A step in the air. A snowboard leaves a ramp still rising as the ramp did.
    private mutating func fall(to next: SIMD2<Double>, from nextFeet: Double, dt: Double) {
        var height = nextFeet
        if onGround {
            airTime = 0
            if !script.hovers, climb > 0 {
                verticalSpeed = min(climb, Self.maxClimb)
                height += verticalSpeed * dt
            }
        }
        position = SIMD3(next.x, next.y, height + rideHeight)
        verticalSpeed -= airGravity * dt
        airTime += dt
        onGround = false
    }

    /// How close the rider is to stand on a wall, metres.
    public static let riderRadius = 0.3

    /// How far a rider standing at `p` (from above the board to head height) is from any solid
    /// object, up to `riderRadius`.
    func clearance(_ p: SIMD2<Double>, feet: Double, objects: CollisionWorld?) -> Double {
        let r = Self.riderRadius
        guard let objects else { return r }
        let bottom = SIMD3(p.x, p.y, feet + Self.stepUp + r)
        let top = SIMD3(p.x, p.y, feet + 1.7)
        var nearest = r
        for t in objects.triangles(from: bottom - SIMD3(r, r, r), to: top + SIMD3(r, r, r), excluding: uid) where t.owner != uid && abs(t.normal.z) < 0.7 {
            // Walls only: the water's surface, a jetty's deck or a floor below are not in the way.
            let (a, b) = Geometry.closestPoints(segment: bottom, top, triangle: t)
            nearest = min(nearest, simd_distance(a, b))
        }
        return nearest
    }

    /// The highest ground at `p` no higher than `below`: terrain, or the top of a solid object.
    static func floor(at p: SIMD2<Double>, below: Double, ground: ((Double, Double) -> Double)?,
                      objects: (any CollisionQuery)?, ignoring uid: UID) -> Double? {
        var best: Double?
        if let ground {
            let h = ground(p.x, p.y)
            if h <= below { best = h }
        }
        if let objects {
            let top = below.isFinite ? below : 10_000
            // A region is only a few metres deep: look in it first, and down in the world
            // only if nothing is found there (anything deeper is lower than what it holds).
            var deep: (any CollisionQuery) = objects
            if let region = objects as? CollisionRegion {
                let column = (SIMD3(p.x - 0.01, p.y - 0.01, region.lo.z), SIMD3(p.x + 0.01, p.y + 0.01, top))
                if column.0.z < column.1.z, region.holds(from: column.0, to: column.1, excluding: uid) {
                    for t in region.triangles(from: column.0, to: column.1, excluding: uid) where t.owner != uid && t.normal.z > 0.3 {
                        if let h = Geometry.heightOf(t, x: p.x, y: p.y), h <= below, h > (best ?? -.infinity) { best = h }
                    }
                    if let found = best, found >= region.lo.z { return best }
                }
                deep = region.world
            }
            for t in deep.triangles(from: SIMD3(p.x - 0.01, p.y - 0.01, top - 50), to: SIMD3(p.x + 0.01, p.y + 0.01, top), excluding: uid)
            where t.owner != uid && t.normal.z > 0.3 {
                if let h = Geometry.heightOf(t, x: p.x, y: p.y), h <= below, h > (best ?? -.infinity) { best = h }
            }
        }
        return best
    }
}
