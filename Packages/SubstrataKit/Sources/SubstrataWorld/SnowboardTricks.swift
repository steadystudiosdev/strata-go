import Foundation
import simd
import SubstrataProtocol

/// A board's size, for where its edges and tail are.
public struct BoardSize: Sendable, Equatable {
    public var halfLength: Double
    public var halfWidth: Double
    /// From the board's origin down to its base.
    public var bottom: Double

    /// Without numbers, upstream's summoned snowboard.
    public init(halfLength: Double = 0.95, halfWidth: Double = 0.19, bottom: Double = 0.1325) {
        self.halfLength = halfLength
        self.halfWidth = halfWidth
        self.bottom = bottom
    }

    /// From an object's bounds (model space) and scale; nil if it has none to speak of.
    public init?(_ ob: WorldObject, script: VehicleScript) {
        let scale = SIMD3<Double>(ob.scale)
        let turn = script.modelToYForwards
        let a = turn.act(SIMD3<Double>(ob.boundsMin) * scale), b = turn.act(SIMD3<Double>(ob.boundsMax) * scale)
        let half = simd_max(a, b) - simd_min(a, b)
        guard half.x.isFinite, half.y.isFinite, half.z.isFinite, half.y > 0.2, half.y < 10, half.x > 0.02 else { return nil }
        self.init(halfLength: half.y / 2, halfWidth: half.x / 2, bottom: min(max(-simd_min(a, b).z, 0), 0.5))
    }
}

/// A snowboard's tricks, how its rider crouches, and the snow it throws up. Hoverboards have
/// their own (`SnowboardMotion.jump(kickflip:)`, `BoardStance`).
extension SnowboardMotion {
    /// A whole turn in the air, under way.
    public struct AirTurn: Sendable, Equatable {
        /// 0 to 1.
        public var progress = 0.0
        /// Seconds from start to end, fitted to the time left in the air.
        public var duration: Double
        /// +1 anticlockwise seen from above (a 360), or nose up and over backwards (a flip).
        public var direction: Double

        /// How far round it is, radians: quickest in the middle.
        public var angle: Double {
            direction * (2 * .pi * progress - 0.5 * sin(2 * .pi * progress))
        }
        /// How fast it turns, radians per second.
        var rate: Double { direction * (2 * .pi - .pi * cos(2 * .pi * progress)) / duration }
        /// Largest halfway: how far the rider is tucked up.
        public var tuck: Double { sin(.pi * progress) }
    }

    public enum Trick: Sendable, CaseIterable {
        case spin360, backflip

        /// The shortest and longest it may take, seconds: too little air left for the shortest,
        /// and it can't be started.
        var seconds: ClosedRange<Double> {
            switch self {
            case .spin360: 0.42 ... 0.95
            case .backflip: 0.5 ... 1.1
            }
        }

        /// The least a jump is charged when the trick itself starts it from the ground.
        var charge: Double {
            switch self {
            case .spin360: 0.3
            case .backflip: 0.7
            }
        }
    }

    /// Snowboards fall a little slower than life, so a jump has time for a trick in it.
    static let hangTime = 0.7
    var airGravity: Double { script.hovers ? Self.gravity : Self.gravity * Self.hangTime }
    /// The fastest a ramp throws a board up, m/s.
    static let maxClimb = 7.0
    /// How high above the board a flip turns about: the crouched rider's middle.
    static let flipCentre = 0.75

    /// Starts a trick: in the air if there is time left for it, or from the ground with a jump
    /// (`charge` as for `jump`). A 360 goes the way the stick steers, else clockwise, opening
    /// the rider's chest to the way they ride. False if it can't be done now.
    @discardableResult
    public mutating func start(_ trick: Trick, charge: Double = 0, ground: ((Double, Double) -> Double)?,
                               objects: CollisionWorld?) -> Bool {
        guard !script.hovers else { return false }
        if trick == .spin360, spin != nil { return false }
        if trick == .backflip, backflip != nil { return false }
        let before = self
        if onGround { jump(charge: max(charge, trick.charge)) }
        let left = timeToLand(ground: ground, objects: objects)
        guard left * 0.92 >= trick.seconds.lowerBound else {
            self = before
            return false
        }
        let duration = min(left * 0.92, trick.seconds.upperBound)
        switch trick {
        case .spin360: spin = AirTurn(duration: duration, direction: steering < -0.15 ? 1 : steering > 0.15 ? -1 : -leading)
        case .backflip: backflip = AirTurn(duration: duration, direction: leading)
        }
        return true
    }

    /// How long until it comes down, from where it is heading. Looks at the ground a few times
    /// along the way, so for a button press, not every frame.
    func timeToLand(ground: ((Double, Double) -> Double)?, objects: CollisionWorld?) -> Double {
        let feet = position.z - rideHeight
        let step = 0.1
        var above = 0.0
        for i in 1 ... 25 {
            let t = Double(i) * step
            let z = feet + verticalSpeed * t - airGravity * t * t / 2
            let at = SIMD2(position.x, position.y) + groundVelocity * t
            guard let floor = Self.floor(at: at, below: max(feet, z) + 1, ground: ground, objects: objects, ignoring: uid) else { continue }
            let gap = z - floor
            if gap <= 0 {
                // Between this look and the last.
                return t - step * (above > 0 ? -gap / (above - gap) : 0)
            }
            above = gap
        }
        return 2.5
    }

    // MARK: Where it is drawn

    /// The turn of any 360 and backflip.
    var airTurn: simd_quatd {
        guard spin != nil || backflip != nil else { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        let a = along
        let flip = simd_quatd(angle: backflip?.angle ?? 0, axis: SIMD3(a.y, -a.x, 0))
        return simd_quatd(angle: spin?.angle ?? 0, axis: SIMD3(0, 0, 1)) * flip
    }

    /// A snowboard's tilt to lie along the ground.
    var lie: simd_quatd {
        guard !script.hovers, groundNormal.z < 1 - 1e-9 else { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatd(from: SIMD3(0, 0, 1), to: groundNormal)
    }

    /// Where the board is drawn. Riding, `position`; in a flip it goes round the rider's
    /// middle, and tucked up it is pulled up to the rider.
    public var drawnPosition: SIMD3<Double> {
        guard !script.hovers, backflip != nil || tuck > 0 else { return position }
        let up = SIMD3<Double>(0, 0, Self.flipCentre)
        return position + up - airTurn.act(up) + SIMD3(0, 0, 0.2 * tuck)
    }

    /// How far the rider is tucked up in the air, 0 to 1.
    public var tuck: Double { max(grab, backflip?.tuck ?? 0, 0.5 * (spin?.tuck ?? 0)) }

    /// How the board turns now, for others to carry it on between updates.
    var angularVelocity: SIMD3<Double> {
        guard !script.hovers else { return .zero }
        let a = along
        let turned = simd_quatd(angle: spin?.angle ?? 0, axis: SIMD3(0, 0, 1))
        return SIMD3(0, 0, yawRate + (spin?.rate ?? 0)) + turned.act(SIMD3(a.y, -a.x, 0)) * (backflip?.rate ?? 0)
    }

    // MARK: Step by step

    /// Whether the ground drops away at the end of a ramp quickly enough to leave it.
    func leavesRamp(floor: Double, feet: Double, dt: Double) -> Bool {
        !script.hovers && climb > 1 && speed > 3 && feet + climb * dt - floor > 0.12
    }

    /// The rider and any trick, at the end of each step.
    mutating func stepRider(dt: Double) {
        func ease(_ value: inout Double, to target: Double, rate: Double) {
            value += (target - value) * (1 - exp(-rate * dt))
        }
        // Landing in the middle of a turn, the rest of it is hurried round.
        let hurry = onGround ? 4.0 : 1
        func carryOn(_ turn: AirTurn?) -> AirTurn? {
            guard var turn else { return nil }
            turn.progress += dt / turn.duration * hurry
            return turn.progress < 1 ? turn : nil
        }
        spin = carryOn(spin)
        backflip = carryOn(backflip)

        if landedAt > 0 { landing = max(landing, min(landedAt / 6, 1)) }
        ease(&landing, to: 0, rate: 3.5)
        // Let go in time to land on both feet.
        let height = position.z - rideHeight - (floorBelow ?? -.infinity)
        let landingSoon = verticalSpeed < 0 && height < 0.1 - 0.18 * verticalSpeed
        ease(&grab, to: wantsGrab && !onGround && airTime > 0.05 && !landingSoon ? 1 : 0, rate: 11)
        if grab < 1e-3 { grab = 0 }
        if !onGround {
            // Level again in the air.
            groundNormal = simd_normalize(groundNormal + (SIMD3(0, 0, 1) - groundNormal) * (1 - exp(-2 * dt)))
        }

        var target: Double
        if onGround {
            // Lower the faster it goes and the harder it turns; lower still charging a jump,
            // and pressed down by a landing.
            let edge = min(abs(bank) / (35 * .pi / 180), 1)
            target = Self.ridingCrouch(speed: speed, edge: edge, fastSpeed: script.fastSpeed)
            target = max(target, 0.5 + charge, 0.5 + landing)
        } else if airTime < 0.18, verticalSpeed > 0 {
            // Legs straighten to jump.
            target = 0.05
        } else {
            target = 0.65 + 0.85 * tuck
        }
        ease(&crouch, to: target, rate: airTime < 0.18 && !onGround ? 14 : landedAt > 0 ? 20 : 9)
    }

    /// A rider's crouch on the ground: knees soft standing still, bent once moving, lower the
    /// faster it goes and the harder it turns (`edge`, 0 to 1).
    static func ridingCrouch(speed: Double, edge: Double, fastSpeed: Double) -> Double {
        min(0.4 + 0.25 * min(speed / 2, 1) + 0.3 * min(speed / fastSpeed, 1) + 0.35 * edge, 1.2)
    }

    /// How much further than the board a rider leans into a turn, as upstream's `rider_lean`:
    /// tan(whole lean) = v · yaw rate / g, at most 45° past the board. Positive to the board's
    /// right.
    public static func lean(forwardSpeed: Double, yawRate: Double, bank: Double, gravity g: Double = gravity) -> Double {
        min(max(atan2(-forwardSpeed * yawRate, g) - bank, -.pi / 4), .pi / 4) * min(abs(forwardSpeed), 1)
    }

    /// How someone else's snowboarder rides, from what their client sends of the board: their
    /// lean past it, their crouch, the board's bank and which end leads.
    public static func rider(on board: ObjectPhysicsTransform?, script: VehicleScript) -> (lean: Double, crouch: Double, bank: Double, noseLeads: Bool) {
        guard let board else { return (0, 0.4, 0, true) }
        let q = simd_quatd(vector: SIMD4<Double>(board.rotation)).normalized * script.modelToYForwards.inverse
        let along = q.act(SIMD3(0, 1, 0)), up = q.act(SIMD3(0, 0, 1))
        let v = SIMD3<Double>(board.linearVelocity)
        let speed = simd_length(v)
        guard up.z > 0.5, speed.isFinite else { return (0, 0.8, 0, true) }
        let right = simd_normalize(simd_cross(along, SIMD3(0, 0, 1)))
        let bank = asin(min(max(simd_dot(up, right), -1), 1))
        let lean = lean(forwardSpeed: simd_dot(v, along), yawRate: Double(board.angularVelocity.z), bank: bank)
        return (lean, ridingCrouch(speed: speed, edge: min(abs(bank) / (35 * .pi / 180), 1), fastSpeed: script.fastSpeed),
                bank, simd_dot(v, along) > -0.5)
    }

    // MARK: Snow

    /// How the board met the ground at a step.
    struct Scrape: Sendable, Equatable {
        /// 0 flat, 1 right up on its edge.
        var edge = 0.0
        /// How fast it slips sideways, to its right.
        var sideways = 0.0
        /// 0 to 1.
        var braking = 0.0
    }

    /// Snow being thrown up: from a line on the board, at a velocity give or take a spread.
    public struct Spray: Sendable, Equatable {
        /// In the world: the line's middle, and from there to its end.
        public var centre: SIMD3<Double>
        public var halfLine: SIMD3<Double>
        public var velocity: SIMD3<Double>
        public var spread: Double
        /// Flakes per second as a share of the most there can be, 0 to 1.
        public var rate = 0.0
        /// Flakes thrown at once, the same way (a landing).
        public var burst = 0.0
    }

    /// The snow this step threw up. From the edge while carving or skidding, as upstream's
    /// `emitCarveParticles` (the edge ploughs it along, so it leaves at about the board's own
    /// speed, fanning outwards from the turn). `onSnow` also has a little powder trailing off
    /// the tail at speed, and a puff on landing.
    public func spray(onSnow: Bool) -> [Spray] {
        guard !script.hovers, onGround else { return [] }
        let a = along
        let forwards = SIMD3(a.x, a.y, 0), right = SIMD3(a.y, -a.x, 0), up = SIMD3<Double>(0, 0, 1)
        let base = position - up * (rideHeight - 0.03)
        let travel = SIMD3(groundVelocity.x, groundVelocity.y, climb)
        var out: [Spray] = []
        let intensity = min(8, scrape.edge * speed * 0.5 + abs(scrape.sideways) + scrape.braking * min(speed, 8) * 0.5)
        if intensity > 1 {
            // The lower edge is on the side the board's top tips to; a flat board skids on the
            // side it slips to.
            let carving = abs(bank) > 0.03
            let side: Double = (carving ? bank : scrape.sideways) > 0 ? 1 : -1
            // Out of the turn, or ahead of a skid.
            let outwards = right * (carving ? -side : side)
            out.append(Spray(centre: base + right * side * size.halfWidth - forwards * leading * 0.2 * size.halfLength,
                             halfLine: forwards * 0.7 * size.halfLength,
                             velocity: travel * 0.95 + outwards * intensity * 0.6 + up * intensity * 0.25,
                             spread: 0.3 + intensity * 0.12,
                             rate: (intensity - 1) / 7))
        }
        guard onSnow else { return out }
        if speed > 2 {
            out.append(Spray(centre: base - forwards * leading * 0.8 * size.halfLength,
                             halfLine: right * size.halfWidth,
                             velocity: travel * 0.55 + up * (0.4 + min(speed, 14) * 0.09),
                             spread: 0.35 + min(speed, 14) * 0.04,
                             rate: 0.25 * min((speed - 2) / 8, 1)))
        }
        if landedAt > 1 {
            for side in [-1.0, 1] {
                out.append(Spray(centre: base + right * side * size.halfWidth, halfLine: forwards * 0.9 * size.halfLength,
                                 velocity: travel * 0.7 + right * side * landedAt * 0.35 + up * landedAt * 0.3,
                                 spread: 0.6, burst: min(landedAt / 6, 1)))
            }
        }
        return out
    }
}
