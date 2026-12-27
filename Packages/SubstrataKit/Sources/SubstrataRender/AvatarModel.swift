import Foundation
import simd
import SubstrataAssets
import SubstrataProtocol

/// An avatar's model, ready to draw and animate: its mesh, which joints move each vertex, and
/// its skeleton with Substrata's shared movement animations retargeted onto it, as the desktop
/// client sets up an avatar (gui_client/GUIClient.cpp `loadPresentAvatarModel`).
///
/// This part is plain Swift so it tests anywhere; `SkinnedAvatar` turns it into RealityKit.
public struct AvatarModel: Sendable {
    public var mesh: MeshData
    /// The skeleton and its animations, retargeted. Nil for a model with no skeleton, which
    /// is drawn without animation.
    public var animation: AnimationData?
    /// The skeleton's joints, parents first: each is a node of `animation`.
    public var skeletonNodes: [Int] = []
    /// For each of `skeletonNodes`, its parent's position in that list (-1 for a root).
    public var skeletonParents: [Int] = []
    /// Per vertex: four skeleton positions (into `skeletonNodes`) and their weights.
    public var influenceJoints: [SIMD4<UInt16>] = []
    public var influenceWeights: [SIMD4<Float>] = []

    public var isSkinned: Bool { animation != nil && !influenceJoints.isEmpty }

    /// Upstream's default avatar, for anyone who hasn't chosen one (`DEFAULT_AVATAR_MODEL_URL`,
    /// shipped with the desktop client rather than served).
    public static let defaultModelURL = "xbot.bmesh"

    /// The movement animations every avatar gets, Idle first (upstream `movement_anim_names`).
    public static let movementAnimationNames = [
        "Idle", "Walking", "Walking Backward", "Running", "Running Backward",
        "Floating", "Flying", "Left Turn", "Right Turn",
    ]

    public enum LoadError: Error, Equatable {
        case missingResource(String)
    }

    /// The bundled movement animations, in `movementAnimationNames` order.
    public static func bundledAnimations() throws -> [AnimationData] {
        try movementAnimationNames.map { name in
            let file = name.replacingOccurrences(of: " ", with: "_")
            guard let url = Bundle.module.url(forResource: file, withExtension: "subanim", subdirectory: "Avatars") else {
                throw LoadError.missingResource(file + ".subanim")
            }
            return try AnimationData.decodeSubanim([UInt8](try Data(contentsOf: url)))
        }
    }

    /// The bundled default avatar mesh (xbot).
    public static func defaultMeshBytes() throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: "xbot", withExtension: "bmesh", subdirectory: "Avatars") else {
            throw LoadError.missingResource("xbot.bmesh")
        }
        return [UInt8](try Data(contentsOf: url))
    }

    /// Decodes a `.bmesh` avatar and sets up its animations: `animations` (Idle first) are
    /// retargeted onto its skeleton. A model whose skeleton or skin can't be used is still
    /// drawn, standing still.
    public init(meshBytes: [UInt8], animations: [AnimationData]) throws {
        let batched = try BatchedMesh.decode(meshBytes)
        mesh = try MeshData(batched)
        guard var data = try? batched.decodeAnimation(), !data.jointNodes.isEmpty,
              let joints = try? batched.joints(jointCount: data.jointNodes.count),
              let weights = batched.weights(),
              joints.count == mesh.vertexCount, weights.count == mesh.vertexCount else { return }
        if let first = animations.first {
            do {
                try data.retarget(first)
                for other in animations.dropFirst() { data.append(other) }
            } catch {
                return
            }
        }
        var position = [Int](repeating: -1, count: data.nodes.count)
        for (i, node) in data.sortedNodes.enumerated() { position[node] = i }
        skeletonNodes = data.sortedNodes
        skeletonParents = data.sortedNodes.map { node in
            let parent = data.nodes[node].parentIndex
            return parent == -1 ? -1 : position[parent]
        }
        // A vertex's joint n is node jointNodes[n], which sits at position[...] in the skeleton.
        let slotToSkeleton = data.jointNodes.map { UInt16(position[$0]) }
        influenceJoints = joints.map { j in
            SIMD4(slotToSkeleton[Int(j.x)], slotToSkeleton[Int(j.y)], slotToSkeleton[Int(j.z)], slotToSkeleton[Int(j.w)])
        }
        influenceWeights = weights
        animation = data
    }

    /// The inverse bind matrix of each skeleton joint: the skin's own for nodes that are skin
    /// joints, identity for the rest (no vertex follows them).
    public var skeletonInverseBindMatrices: [simd_float4x4] {
        guard let animation else { return [] }
        let skinNodes = Set(animation.jointNodes)
        return skeletonNodes.map { skinNodes.contains($0) ? animation.nodes[$0].inverseBindMatrix : matrix_identity_float4x4 }
    }

    /// A joint's transform relative to its parent joint, split into parts as RealityKit wants.
    public struct JointPose: Sendable, Equatable {
        public var scale: SIMD3<Float>
        public var rotation: simd_quatf
        public var translation: SIMD3<Float>

        public var matrix: simd_float4x4 {
            NodeTransform(translation: translation, rotation: rotation, scale: scale).matrix
        }
    }

    /// Each skeleton joint's pose relative to its parent at `time` seconds into `animation`
    /// (blended towards `next` by `transition`): the node's retarget adjustment, then its
    /// animated transform, as upstream's `node_hierarchical_to_object`.
    public func jointPoses(animation index: Int, time: Float, next: Int? = nil, transition: Float = 0) -> [JointPose] {
        guard let animation else { return [] }
        let local = animation.sample(animation: index, time: time, next: next, transition: transition)
        return skeletonNodes.map { node in
            Self.pose(adjustment: animation.nodes[node].retargetAdjustment, local[node], isRoot: animation.nodes[node].parentIndex == -1)
        }
    }

    /// Where the hips are in model space with the skeleton posed as `poses`, if it has hips:
    /// riders are placed so their hips are on the seat, as upstream.
    public func hipsPosition(_ poses: [JointPose]) -> SIMD3<Float>? {
        guard let animation, poses.count == skeletonNodes.count,
              let hips = skeletonNodes.firstIndex(where: {
                  let name = animation.nodes[$0].name
                  return name == "Hips" || name.hasSuffix(":Hips") || name.lowercased() == "hips"
              }) else { return nil }
        var m = matrix_identity_float4x4
        var i = hips
        while i >= 0 {
            m = poses[i].matrix * m
            i = skeletonParents[i]
        }
        return SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    /// Which arm.
    public enum Side: Sendable { case left, right }

    /// The skeleton position of a bone named as in Mixamo rigs ("LeftArm"), with or without a
    /// "mixamorig:" style prefix, as upstream `getNodeIndex`.
    func joint(named name: String) -> Int? {
        guard let animation else { return nil }
        return skeletonNodes.firstIndex {
            let n = animation.nodes[$0].name
            return n == name || n.hasSuffix(":" + name)
        }
    }

    /// Each joint's transform to model space, posed as `poses`.
    func modelSpace(_ poses: [JointPose]) -> [simd_float4x4] {
        var m = [simd_float4x4](repeating: matrix_identity_float4x4, count: poses.count)
        for i in poses.indices {
            let p = skeletonParents[i]
            m[i] = p < 0 ? poses[i].matrix : m[p] * poses[i].matrix
        }
        return m
    }

    /// Where a joint is in model space, posed as `poses`.
    public func jointPosition(_ name: String, _ poses: [JointPose]) -> SIMD3<Float>? {
        guard poses.count == skeletonNodes.count, let j = joint(named: name) else { return nil }
        let c = modelSpace(poses)[j].columns.3
        return SIMD3(c.x, c.y, c.z)
    }

    /// `poses` with one arm reaching its wrist to `wrist` (model space), as upstream's
    /// grabbing inverse kinematics: the elbow bends until shoulder to wrist is the right
    /// length (law of cosines), then the upper arm swings about the shoulder to point there.
    /// Out of reach, the arm points straight at it.
    public func reach(_ poses: [JointPose], side: Side, wrist target: SIMD3<Float>) -> [JointPose] {
        let prefix = side == .left ? "Left" : "Right"
        guard poses.count == skeletonNodes.count, target.x.isFinite, target.y.isFinite, target.z.isFinite,
              let arm = joint(named: prefix + "Arm"), let fore = joint(named: prefix + "ForeArm"),
              let hand = joint(named: prefix + "Hand") else { return poses }
        var poses = poses
        func at(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z) }
        var g = modelSpace(poses)
        let shoulder = at(g[arm]), elbow = at(g[fore]), wristNow = at(g[hand])
        let a = simd_distance(shoulder, elbow), b = simd_distance(elbow, wristNow)
        guard a > 1e-4, b > 1e-4 else { return poses }
        let c = min(max(simd_distance(shoulder, target), abs(a - b) + 1e-3), a + b - 1e-3)
        let gamma = acos(min(max((a * a + b * b - c * c) / (2 * a * b), -1), 1))
        let toShoulder = simd_normalize(shoulder - elbow), toWrist = simd_normalize(wristNow - elbow)
        let bend = acos(min(max(simd_dot(toShoulder, toWrist), -1), 1))
        var hinge = simd_cross(toShoulder, toWrist)
        if simd_length(hinge) < 1e-4 {
            // A straight arm: bend it about a level axis across it.
            hinge = simd_cross(toWrist, SIMD3(0, 1, 0))
            if simd_length(hinge) < 1e-4 { hinge = SIMD3(1, 0, 0) }
        }
        rotate(&poses, joint: fore, by: simd_quatf(angle: gamma - bend, axis: simd_normalize(hinge)), in: g)
        g = modelSpace(poses)
        let from = at(g[hand]) - shoulder, to = target - shoulder
        if simd_length(from) > 1e-4, simd_length(to) > 1e-4 {
            rotate(&poses, joint: arm, by: simd_quatf(from: simd_normalize(from), to: simd_normalize(to)), in: g)
        }
        return poses
    }

    /// Turns joint `j` (and so everything below it) by `r`, a model space rotation about the
    /// joint itself. `g` is the joints' model space transforms before.
    func rotate(_ poses: inout [JointPose], joint j: Int, by r: simd_quatf, in g: [simd_float4x4]) {
        var turned = simd_float4x4(r) * g[j]
        turned.columns.3 = g[j].columns.3
        let p = skeletonParents[j]
        let local = p < 0 ? turned : g[p].inverse * turned
        poses[j] = Self.decompose(local)
    }

    /// The pose at rest.
    public var restPoses: [JointPose] {
        guard let animation else { return [] }
        return skeletonNodes.map { node in
            Self.pose(adjustment: animation.nodes[node].retargetAdjustment, AnimationData.rest(animation.nodes[node]),
                      isRoot: animation.nodes[node].parentIndex == -1)
        }
    }

    static func pose(adjustment a: simd_float4x4, _ t: NodeTransform, isRoot: Bool) -> JointPose {
        // Upstream applies no adjustment to a root.
        if isRoot { return JointPose(scale: t.scale, rotation: t.rotation, translation: t.translation) }
        let upper = SIMD3<Float>(a.columns.0.x, a.columns.1.y, a.columns.2.z)
        let off = SIMD3<Float>(a.columns.0.y + a.columns.0.z, a.columns.1.x + a.columns.1.z, a.columns.2.x + a.columns.2.y)
        if upper == SIMD3(1, 1, 1) && off == .zero {
            // A translation (or nothing), as for every bone retargeting matched.
            let shift = SIMD3<Float>(a.columns.3.x, a.columns.3.y, a.columns.3.z)
            return JointPose(scale: t.scale, rotation: t.rotation, translation: t.translation + shift)
        }
        return decompose(a * t.matrix)
    }

    /// Scale, rotation and translation of an affine matrix with no shear.
    static func decompose(_ m: simd_float4x4) -> JointPose {
        let c0 = SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let c1 = SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let c2 = SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        var scale = SIMD3<Float>(simd_length(c0), simd_length(c1), simd_length(c2))
        if simd_dot(simd_cross(c0, c1), c2) < 0 { scale.x = -scale.x }
        let safe = SIMD3<Float>(scale.x == 0 ? 1 : scale.x, scale.y == 0 ? 1 : scale.y, scale.z == 0 ? 1 : scale.z)
        let rotation = simd_quatf(simd_float3x3(c0 / safe.x, c1 / safe.y, c2 / safe.z))
        return JointPose(scale: scale, rotation: simd_normalize(rotation), translation: SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z))
    }

    // MARK: - Placement

    /// Upstream's `pre_ob_to_world_matrix` for the default avatar: y-up to z-up, eyes at the
    /// avatar's position.
    public static let defaultPreObjectToWorld: simd_float4x4 = {
        let toZUp = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, 0, 1)))
        var down = matrix_identity_float4x4
        down.columns.3 = SIMD4(0, 0, -Float(eyeHeight), 1)
        return down * toZUp
    }()

    /// The avatar's eye height above its feet, as `AvatarRenderer.eyeHeight`.
    static let eyeHeight = 1.67

    /// The settings' matrix, or the default one when it's missing or not finite.
    public static func preObjectToWorld(_ settings: AvatarSettings) -> simd_float4x4 {
        let f = settings.preObjectToWorldMatrix
        guard f.count == 16, f.allSatisfy(\.isFinite), settings.modelURL != "" else { return defaultPreObjectToWorld }
        return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]),
                                       SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }

    /// From the model's own space to an avatar entity standing at the avatar's feet, facing
    /// its heading (scene space, y up). Upstream draws an avatar with
    /// `rotateThenTranslateMatrix(pos, rotation) * rotationAroundZAxis(π/2) * pre_ob_to_world_matrix`,
    /// with `pos` at the eyes.
    public static func modelToFeet(_ pre: simd_float4x4) -> simd_float4x4 {
        var up = matrix_identity_float4x4
        up.columns.3 = SIMD4(0, 0, Float(eyeHeight), 1)
        let quarterTurn = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(0, 0, 1)))
        // Substrata (x, y, z) is the scene's (x, z, -y).
        let toScene = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0, 1)))
        return toScene * up * quarterTurn * pre
    }

    /// The default avatar's two materials (upstream `Avatar::defaultMat0Col` and friends).
    public static var defaultMaterials: [WorldMaterial] {
        var body = WorldMaterial()
        body.colour = SIMD3(0.5, 0.6, 0.7)
        body.metallicFraction = ScalarValue(0.5)
        body.roughness = ScalarValue(0.3)
        var joints = WorldMaterial()
        joints.colour = SIMD3(repeating: 0.8)
        joints.metallicFraction = ScalarValue(0)
        return [body, joints]
    }
}
