import simd
import SubstrataProtocol
import SubstrataWorld

/// How someone riding a board stands on it.
public enum RiderStance: Sendable, Equatable {
    case hoverboard(BoardStance)
    case snowboard(SnowboardStance)

    /// Strapped to the board, so they turn whichever way it does. On a hoverboard they stay
    /// upright while it flips under them.
    var strappedOn: Bool {
        if case .snowboard = self { true } else { false }
    }
}

/// How a rider stands on a snowboard: strapped in side on, crouching lower with speed, leaning
/// into turns from the ankles while the chest stays more upright, and holding the back of the
/// board in the air. After upstream's rider (`SnowboardPhysics::updateRiderPose` and the
/// snowboard part of `AvatarGraphics::setOverallTransform`).
///
/// Points are as `VehicleScript.inSeat` gives them: x towards the rider's right (the board's
/// nose), y to their front, z up, in metres from the bindings.
public struct SnowboardStance: Sendable, Equatable {
    /// The ankles.
    public var leftFoot: SIMD3<Float>
    public var rightFoot: SIMD3<Float>
    /// Where the back hand holds the board: near the end that trails.
    public var grabPoint: SIMD3<Float>
    /// Whether the nose, to the rider's right, leads.
    public var noseLeads = true
    /// 0 standing, 1 crouched at speed, up to 1.5.
    public var crouch: Float = 0.35
    /// How much further than the board the rider leans, radians, positive backwards (towards
    /// their heels).
    public var lean: Float = 0
    /// How far the board itself is banked, the same way.
    public var bank: Float = 0
    /// Steering, -1 left to 1 right: the shoulders lead the turn.
    public var steer: Float = 0
    /// How far the back hand is to the board, 0 to 1.
    public var grab: Float = 0
    /// How far the arms are pulled in, for a flip, 0 to 1.
    public var tuck: Float = 0

    /// Upstream's stance without a script's numbers: feet 30% of a leg out from the middle
    /// and 12 cm towards the heels.
    public init(leftFoot: SIMD3<Float>? = nil, rightFoot: SIMD3<Float>? = nil, grabPoint: SIMD3<Float>? = nil) {
        self.leftFoot = leftFoot ?? SIMD3(-0.255, -0.12, 0.0765)
        self.rightFoot = rightFoot ?? SIMD3(0.255, -0.12, 0.0765)
        self.grabPoint = grabPoint ?? SIMD3(-0.82, -0.05, 0)
    }
}

extension AvatarModel {
    /// `poses` with the rider in `stance`. The model faces +z with +y up and its left along +x
    /// (Mixamo rigs), and stands with its soles at the bindings.
    public func snowboardPose(_ poses: [JointPose], stance: SnowboardStance) -> [JointPose] {
        guard poses.count == skeletonNodes.count,
              let hips = joint(named: "Hips"),
              let lUp = joint(named: "LeftUpLeg"), let lLeg = joint(named: "LeftLeg"), let lFoot = joint(named: "LeftFoot"),
              let rUp = joint(named: "RightUpLeg"), let rLeg = joint(named: "RightLeg"), let rFoot = joint(named: "RightFoot")
        else { return poses }
        var poses = poses
        func at(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
        func turn(_ angle: Float, _ x: Float, _ y: Float, _ z: Float) -> simd_quatf { simd_quatf(angle: angle, axis: SIMD3(x, y, z)) }
        var g = modelSpace(poses)
        // Model units per metre, from the legs (a grown-up's are about 0.85 m).
        let leg = simd_distance(at(g[lUp]), at(g[lLeg])) + simd_distance(at(g[lLeg]), at(g[lFoot]))
        guard leg > 1e-4 else { return poses }
        let unit = leg / 0.85
        // Its soles, a little under the ankles (upstream: 9% of a leg).
        let soles = min(at(g[lFoot]).y, at(g[rFoot]).y) - 0.09 * leg
        func inModel(_ p: SIMD3<Float>) -> SIMD3<Float> { SIMD3(-p.x * unit, soles + p.z * unit, p.y * unit) }
        let restFeet = (left: g[lFoot], right: g[rFoot])
        // The end that trails is on the rider's left (+x) riding nose first.
        let back: Float = stance.noseLeads ? 1 : -1
        let grab = min(max(stance.grab, 0), 1), tuck = min(max(stance.tuck, 0), 1)
        let crouch = min(max(stance.crouch, 0), 1.5)
        let steer = min(max(stance.steer, -1), 1)
        // Backwards is a turn about the rider's right-to-left line.
        let lean = turn(-stance.lean, 1, 0, 0)
        // Leaning over the toes, the hips push forwards rather than sit back.
        let overToes = min(max(-(stance.lean + stance.bank) / 0.9, 0), 1)

        // The hips: down and back with the crouch, as upstream, over towards the hand that
        // grabs, and leaning about the bindings.
        var place = SIMD3<Float>(back * (0.02 + 0.26 * grab) * unit,
                                 leg * (0.98 - 0.27 * crouch),
                                 -leg * (0.08 + 0.16 * crouch) * (1 - 0.6 * overToes))
        place = lean.act(place)
        place.y += soles
        var moved = simd_float4x4(lean * turn(0.1 + 0.15 * crouch, 1, 0, 0)) * g[hips]
        moved.columns.3 = SIMD4(place, 1)
        let parent = skeletonParents[hips]
        poses[hips] = Self.decompose(parent < 0 ? moved : g[parent].inverse * moved)

        // The back: bent forwards with the crouch, most of the way back upright from the lean, and
        // turned towards where the board goes and into the turn. To grab, bent over sideways
        // to the back of the board.
        let toFront = -back * (0.35 * (1 - grab)) - 0.4 * steer
        let bend = turn((0.12 + 0.24 * crouch) * (1 - 0.5 * overToes) + 0.15 * grab + 0.25 * tuck, 1, 0, 0)
        let upright = turn(0.65 * stance.lean + 0.45 * stance.bank, 1, 0, 0)
        let sideways = turn(-back * 1.3 * grab, 0, 0, 1)
        let whole = simd_normalize(sideways * upright * turn(toFront, 0, 1, 0) * bend)
        let spine = ["Spine", "Spine1", "Spine2"].compactMap { joint(named: $0) }
        let still = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        for j in spine {
            g = modelSpace(poses)
            rotate(&poses, joint: j, by: simd_slerp(still, whole, 1 / Float(spine.count)), in: g)
        }

        // Feet in the bindings, toes turned out a little, knees over them.
        for (up, legJ, foot, rest, point, side) in [(lUp, lLeg, lFoot, restFeet.left, stance.leftFoot, Float(1)),
                                                    (rUp, rLeg, rFoot, restFeet.right, stance.rightFoot, Float(-1))] {
            twoBone(&poses, upper: up, lower: legJ, end: foot, target: inModel(point),
                    pole: simd_normalize(SIMD3(side * 0.3, 0, 1)))
            g = modelSpace(poses)
            let now = simd_quatf(Self.rotationPart(g[foot]))
            let want = turn(0.25 * side, 0, 1, 0) * simd_quatf(Self.rotationPart(rest))
            rotate(&poses, joint: foot, by: simd_normalize(want * now.inverse), in: g)
        }

        // Arms: out along the board for balance, the front one leading the turn; pulled in for
        // a flip; and the back hand to the board to grab it, the front arm thrown up.
        let chest = simd_slerp(still, simd_normalize(lean * whole), 0.6)
        for (side, sign) in [(Side.left, Float(1)), (.right, Float(-1))] {
            let prefix = side == .left ? "Left" : "Right"
            guard let shoulder = jointPosition(prefix + "Arm", poses) else { continue }
            let isBack = sign == back
            let out = SIMD3<Float>(sign * 0.42, -0.2 - 0.05 * crouch, isBack ? 0.06 : 0.16)
            let pulledIn = SIMD3<Float>(sign * 0.12, -0.32, 0.28)
            var wrist = shoulder + chest.act(out + (pulledIn - out) * tuck) * unit
            if grab > 0 {
                let held: SIMD3<Float>
                if isBack {
                    // The wrist a hand's length short of the board.
                    let board = inModel(stance.grabPoint)
                    held = board + simd_normalize(shoulder - board) * 0.07 * unit
                } else {
                    held = shoulder + SIMD3(sign * 0.38, 0.32, 0.05) * unit
                }
                wrist += (held - wrist) * grab
            }
            poses = reach(poses, side: side, wrist: wrist)
        }

        // Looking where the board is going, over the front shoulder, eyes level. In a grab,
        // half way down to the hand.
        let look = turn(-back * 1.25 * (1 - 0.5 * grab), 0, 1, 0)
        for (name, share) in [("Neck", Float(0.5)), ("Head", Float(1))] {
            guard let j = joint(named: name) else { continue }
            g = modelSpace(poses)
            // From how the chest has it to upright and facing that way.
            let carried = simd_normalize(lean * whole)
            let level = simd_normalize(look * carried.inverse)
            let sofar = name == "Head" ? simd_slerp(still, level, 0.45) : still
            let step = simd_normalize(simd_slerp(still, level, share * 0.9) * sofar.inverse)
            rotate(&poses, joint: j, by: step, in: g)
        }
        return poses
    }
}

extension SnowboardStance {
    /// The stance for a board with `script`'s bindings.
    public init(script: VehicleScript, size: BoardSize) {
        func inSeat(_ p: SIMD3<Double>?) -> SIMD3<Float>? { p.map { SIMD3<Float>(script.inSeat(0, $0)) } }
        // The board's middle, from the rider's place on it.
        let middle = SIMD3<Float>(script.inSeat(0, .zero))
        self.init(leftFoot: inSeat(script.footPoints.left), rightFoot: inSeat(script.footPoints.right),
                  grabPoint: SIMD3(middle.x - Float(size.halfLength) * 0.8, middle.y, -0.03))
    }

    /// How someone else rides a board, from what their client sends of it.
    public init(script: VehicleScript, size: BoardSize, othersMotion motion: ObjectPhysicsTransform?) {
        self.init(script: script, size: size)
        let rider = SnowboardMotion.rider(on: motion, script: script)
        crouch = Float(rider.crouch)
        lean = Float(rider.lean) * Self.leanShown
        bank = Float(rider.bank)
        noseLeads = rider.noseLeads
    }

    /// The rider is drawn leaning this much of upstream's lean past the board, which at full
    /// steering lays them almost flat on the snow.
    static let leanShown: Float = 0.6

    /// How we ride `board` now.
    public init(script: VehicleScript, size: BoardSize, motion board: SnowboardMotion) {
        self.init(script: script, size: size)
        noseLeads = board.leading > 0
        if !noseLeads { grabPoint.x = -grabPoint.x }
        crouch = Float(board.crouch)
        lean = Float(board.riderLean) * Self.leanShown
        bank = Float(board.bank)
        steer = Float(board.steering)
        grab = Float(board.grab)
        tuck = Float(max(board.backflip?.tuck ?? 0, 0.6 * (board.spin?.tuck ?? 0)))
    }
}
