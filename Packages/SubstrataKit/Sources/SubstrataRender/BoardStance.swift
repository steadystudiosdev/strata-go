import simd

/// How a rider stands on a hoverboard: side on, knees bent, both feet on the middle of the
/// deck, the back foot kicking the ground to push, and both feet pulled up for a kickflip.
/// Lengths are in metres.
public struct BoardStance: Sendable, Equatable {
    /// Whether the board's nose is to the rider's right (riding nose first), so the right foot
    /// is the front one.
    public var noseOnRight = true
    /// Where in a kick-push the back foot is (0 to 1, round and round), or nil when not pushing.
    public var kick: Double?
    /// From the deck down to the ground under it.
    public var groundBelow = 0.22
    /// How far the feet are pulled up (0 to 1), for a kickflip.
    public var tuck = 0.0
    /// How far down the rider has sunk to charge a higher jump (0 to 1), while Jump is held.
    public var charge = 0.0

    public init(noseOnRight: Bool = true, kick: Double? = nil, groundBelow: Double = 0.22, tuck: Double = 0,
                charge: Double = 0) {
        self.noseOnRight = noseOnRight
        self.kick = kick
        self.groundBelow = groundBelow
        self.tuck = tuck
        self.charge = charge
    }

    /// Each foot's distance from the deck's middle, along it.
    public static let footSpacing: Float = 0.2
    /// How far the hips drop for the crouch, and how much more while the back foot reaches
    /// down to the ground.
    public static let crouch: Float = 0.11
    public static let kickCrouch: Float = 0.13
    /// How much lower the hips go when fully charged for a jump.
    public static let chargeCrouch: Float = 0.16

    /// One kick-push, as a skater pushes: (1) turn towards the nose, the front foot pivoting
    /// to about 45° over the front bolts, the back foot stepping off beside the board;
    /// (2) lean over the bent front knee, plant the back foot ahead and push it back along the
    /// ground; (3) the back foot onto the tail, the front foot pivots back across the board and
    /// the rider rises side on, arms out for balance. `p` runs 0 to 1 through it.
    struct Kick {
        /// How far turned towards the nose (0 side on, 1 pushing).
        var turn: Float
        /// The back foot relative to the deck's middle: `along` towards the tail, `out` past
        /// the toe-side edge, `up` above the deck.
        var back: (along: Float, out: Float, up: Float)
        /// How far the back foot is turned to point at the nose (0 to 1).
        var backYaw: Float
        /// The front foot's distance from the middle towards the nose.
        var front: Float
        /// How much the back foot is down on the ground (0 to 1).
        var contact: Float
        /// How far the arms are out for balance (0 to 1).
        var arms: Float
    }

    static func kick(_ phase: Double, groundBelow: Double) -> Kick {
        let p = phase - phase.rounded(.down)
        let g = -groundBelow
        // The back foot's path: (time, along, out, up).
        let keys: [(Double, Double, Double, Double)] = [
            (0, 0.2, 0, 0),
            (0.08, 0.12, 0.08, 0.09),
            (0.15, 0, 0.2, 0.04),
            (0.22, -0.12, 0.21, g),
            (0.55, 0.45, 0.21, g),
            (0.64, 0.46, 0.2, 0.07),
            (0.72, 0.38, 0.07, 0.06),
            (0.8, 0.32, 0, 0),
            (1, 0.2, 0, 0),
        ]
        var foot = curve(keys.map { ($0.0, SIMD3($0.1, $0.2, $0.3)) }, at: p)
        // Once back on the tail, the foot stays on the deck, sliding to its place.
        if p >= 0.8 { foot.y = 0; foot.z = 0 }
        let turn = smooth(p, 0, 0.22) * (1 - smooth(p, 0.68, 0.98))
        return Kick(turn: Float(turn),
                    // Never below the ground, where the curve swings past its keys.
                    back: (Float(foot.x), Float(foot.y), Float(max(foot.z, g))),
                    backYaw: Float(smooth(p, 0.06, 0.2) * (1 - smooth(p, 0.58, 0.78))),
                    front: Float(0.2 + 0.05 * turn),
                    contact: Float(smooth(p, 0.15, 0.23) * (1 - smooth(p, 0.53, 0.62))),
                    arms: Float(smooth(p, 0.66, 0.84) * (1 - smooth(p, 0.86, 1))))
    }

    /// A smooth path through `keys` (time, value), times 0 to 1 with the last key the same as
    /// the first, round and round: each key passed with the slope from its neighbours, so the
    /// foot never stops at one (cubic Hermite with finite-difference tangents).
    static func curve(_ keys: [(Double, SIMD3<Double>)], at t: Double) -> SIMD3<Double> {
        let n = keys.count
        guard n >= 3 else { return keys.first?.1 ?? .zero }
        let i = min(keys.lastIndex { $0.0 <= t } ?? 0, n - 2)
        // Neighbours, wrapping round past the ends (key n-1 is key 0 again).
        func key(_ j: Int) -> (Double, SIMD3<Double>) {
            if j < 0 { return (keys[n - 1 + j].0 - 1, keys[n - 1 + j].1) }
            if j >= n { return (keys[j - n + 1].0 + 1, keys[j - n + 1].1) }
            return keys[j]
        }
        let k0 = key(i - 1), k1 = key(i), k2 = key(i + 1), k3 = key(i + 2)
        let span = k2.0 - k1.0
        guard span > 1e-9 else { return k1.1 }
        let m1 = (k2.1 - k0.1) / (k2.0 - k0.0), m2 = (k3.1 - k1.1) / (k3.0 - k1.0)
        let u = (t - k1.0) / span, u2 = u * u, u3 = u2 * u
        let h00 = 2 * u3 - 3 * u2 + 1, h10 = u3 - 2 * u2 + u, h01 = -2 * u3 + 3 * u2, h11 = u3 - u2
        return k1.1 * h00 + m1 * (h10 * span) + k2.1 * h01 + m2 * (h11 * span)
    }

    static func smooth(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

extension AvatarModel {
    /// `poses` with the rider in `stance`. The model faces +z with +y up and its left along +x
    /// (Mixamo rigs), its feet at the deck. Legs are bent by two-bone inverse kinematics with
    /// the knees forwards, and the feet keep the angle they had.
    public func boardPose(_ poses: [JointPose], stance: BoardStance) -> [JointPose] {
        guard poses.count == skeletonNodes.count,
              let hips = joint(named: "Hips"),
              let lUp = joint(named: "LeftUpLeg"), let lLeg = joint(named: "LeftLeg"), let lFoot = joint(named: "LeftFoot"),
              let rUp = joint(named: "RightUpLeg"), let rLeg = joint(named: "RightLeg"), let rFoot = joint(named: "RightFoot")
        else { return poses }
        var poses = poses
        func at(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
        var g = modelSpace(poses)
        // Model units per metre, from the legs (a grown-up's are about 0.85 m).
        let leg = simd_distance(at(g[lUp]), at(g[lLeg])) + simd_distance(at(g[lLeg]), at(g[lFoot]))
        guard leg > 1e-4 else { return poses }
        let unit = leg / 0.85
        let restFeet = (left: g[lFoot], right: g[rFoot])
        let ankleY = min(at(g[lFoot]).y, at(g[rFoot]).y)
        let kick = stance.kick.map { BoardStance.kick($0, groundBelow: stance.groundBelow) }
            ?? BoardStance.Kick(turn: 0, back: (BoardStance.footSpacing, 0, 0), backYaw: 0,
                                front: BoardStance.footSpacing, contact: 0, arms: 0)
        // Model +x is the rider's left; the tail is on the left when the nose is on the right.
        let tail: Float = stance.noseOnRight ? 1 : -1
        // Facing the nose is a quarter turn about +y.
        let toNose = -tail * .pi / 2
        let turn = 0.83 * toNose * kick.turn

        // Crouch, deeper over the front knee while pushing: the hips down and a little back,
        // and over towards the front foot as the rider turns.
        var lowered = g[hips]
        let charge = Float(min(max(stance.charge, 0), 1))
        lowered.columns.3.y -= (BoardStance.crouch + BoardStance.kickCrouch * kick.contact
                                + BoardStance.chargeCrouch * charge) * unit
        lowered.columns.3.z -= (0.04 + 0.05 * charge) * unit
        lowered.columns.3.x -= tail * 0.07 * kick.turn * unit
        let parent = skeletonParents[hips]
        poses[hips] = Self.decompose(parent < 0 ? lowered : g[parent].inverse * lowered)
        g = modelSpace(poses)
        if turn != 0 {
            rotate(&poses, joint: hips, by: simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)), in: g)
            g = modelSpace(poses)
        }
        let facing = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)).act(SIMD3<Float>(0, 0, 1))
        if let spine = joint(named: "Spine") {
            let lean = 0.22 + 0.25 * kick.turn + 0.1 * kick.contact + 0.2 * charge
            rotate(&poses, joint: spine, by: simd_quatf(angle: lean, axis: simd_normalize(simd_cross(SIMD3(0, 1, 0), facing))), in: g)
            g = modelSpace(poses)
        }

        // Feet: on the deck's middle line, the back one stepping off to push.
        let lift = Float(stance.tuck) * 0.22 * unit
        for (up, legJ, foot, rest, side) in [(lUp, lLeg, lFoot, restFeet.left, Float(1)), (rUp, rLeg, rFoot, restFeet.right, Float(-1))] {
            let isBack = side == tail
            let target: SIMD3<Float>
            let yaw: Float
            if isBack {
                target = SIMD3(tail * kick.back.along * unit, ankleY + kick.back.up * unit + lift, kick.back.out * unit)
                yaw = toNose * kick.backYaw
            } else {
                target = SIMD3(-tail * kick.front * unit, ankleY + lift, 0)
                // About 45° over the front bolts while pushing.
                yaw = toNose * 0.5 * kick.turn
            }
            twoBone(&poses, upper: up, lower: legJ, end: foot, target: target,
                    pole: simd_normalize(facing + SIMD3(target.x > 0 ? 0.25 : -0.25, 0, 0)))
            // The foot keeps its own angle (flat), turned about the vertical by `yaw`.
            g = modelSpace(poses)
            let now = simd_quatf(Self.rotationPart(g[foot]))
            let want = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(Self.rotationPart(rest))
            rotate(&poses, joint: foot, by: simd_normalize(want * now.inverse), in: g)
        }

        // Arms held out a little for balance, as a skater rides; further as the rider rises
        // side on after a push or tucks for a kickflip, less while turned to push.
        let arms = min((0.55 + 0.45 * kick.arms + 0.3 * Float(stance.tuck)) * (1 - 0.5 * kick.turn), 1)
        if arms > 0.01 {
            let left = simd_quatf(angle: turn, axis: SIMD3(0, 1, 0)).act(SIMD3<Float>(1, 0, 0))
            for (side, sign) in [(Side.left, Float(1)), (.right, Float(-1))] {
                let prefix = side == .left ? "Left" : "Right"
                guard let shoulder = jointPosition(prefix + "Arm", poses), let wrist = jointPosition(prefix + "Hand", poses) else { continue }
                let out = shoulder + (left * sign * 0.5 + SIMD3(0, -0.22, 0) + facing * 0.08) * unit
                poses = reach(poses, side: side, wrist: wrist + (out - wrist) * arms)
            }
        }

        // Looking where the board is going, over the front shoulder: the neck and head turn
        // the rest of the way towards the leading end, and lift against the spine's lean so
        // the eyes stay level.
        let lookYaw = 0.9 * (toNose - turn)
        for (name, share) in [("Neck", Float(0.4)), ("Head", Float(0.6))] {
            guard let j = joint(named: name) else { continue }
            g = modelSpace(poses)
            let look = simd_quatf(angle: toNose * 0.9, axis: SIMD3(0, 1, 0)).act(SIMD3<Float>(0, 0, 1))
            let lift = simd_quatf(angle: 0.3 * share, axis: simd_normalize(simd_cross(look, SIMD3(0, 1, 0))))
            rotate(&poses, joint: j, by: lift * simd_quatf(angle: lookYaw * share, axis: SIMD3(0, 1, 0)), in: g)
        }
        return poses
    }

    static func rotationPart(_ m: simd_float4x4) -> simd_float3x3 {
        func n(_ c: SIMD4<Float>) -> SIMD3<Float> {
            let v = SIMD3(c.x, c.y, c.z)
            let l = simd_length(v)
            return l > 1e-6 ? v / l : v
        }
        return simd_float3x3(n(m.columns.0), n(m.columns.1), n(m.columns.2))
    }

    /// Bends a limb so `end` reaches `target` (model space), the middle joint towards `pole`.
    func twoBone(_ poses: inout [JointPose], upper: Int, lower: Int, end: Int, target: SIMD3<Float>, pole: SIMD3<Float>) {
        func at(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
        var g = modelSpace(poses)
        let root = at(g[upper]), mid = at(g[lower]), tip = at(g[end])
        let a = simd_distance(root, mid), b = simd_distance(mid, tip)
        guard a > 1e-4, b > 1e-4 else { return }
        let toTarget = target - root
        let d = min(max(simd_length(toTarget), abs(a - b) + 1e-3), a + b - 1e-3)
        guard simd_length(toTarget) > 1e-4 else { return }
        let dir = simd_normalize(toTarget)
        var side = pole - dir * simd_dot(pole, dir)
        if simd_length(side) < 1e-4 { side = SIMD3(0, 0, 1) - dir * dir.z }
        side = simd_normalize(side)
        let x = (a * a - b * b + d * d) / (2 * d)
        let h = max(a * a - x * x, 0).squareRoot()
        let knee = root + dir * x + side * h
        let reached = root + dir * d
        // The upper bone to the knee, then the lower bone to the end.
        let fromUpper = mid - root, toUpper = knee - root
        if simd_length(fromUpper) > 1e-4, simd_length(toUpper) > 1e-4 {
            rotate(&poses, joint: upper, by: simd_quatf(from: simd_normalize(fromUpper), to: simd_normalize(toUpper)), in: g)
        }
        g = modelSpace(poses)
        let midNow = at(g[lower]), tipNow = at(g[end])
        let fromLower = tipNow - midNow, toLower = reached - midNow
        if simd_length(fromLower) > 1e-4, simd_length(toLower) > 1e-4 {
            rotate(&poses, joint: lower, by: simd_quatf(from: simd_normalize(fromLower), to: simd_normalize(toLower)), in: g)
        }
    }
}
