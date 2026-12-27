import simd

/// Playing animations made for one skeleton on another: a port of glare-core
/// graphics/AnimationData.cpp `loadAndRetargetAnim` and `appendAnimationData`.
///
/// Substrata's shared movement animations (Idle, Walking, Running and so on) were made for the
/// Ready Player Me skeleton, which uses Mixamo bone names without the "mixamorig:" prefix. An
/// avatar is set up as the desktop client does it (gui_client/GUIClient.cpp): retarget Idle
/// onto the avatar's own skeleton, which takes over Idle's nodes and keeps the avatar's bone
/// lengths through each node's `retargetAdjustment`, then append the other animations, which
/// share Idle's bone names.
extension AnimationData {
    /// Replaces this skeleton's nodes with `other`'s, and its animations with `other`'s, keeping
    /// this skeleton's proportions and skin (upstream `loadAndRetargetAnim`). Nodes of this
    /// skeleton with no counterpart in `other`, such as hair, are added as new nodes.
    public mutating func retarget(_ other: AnimationData) throws {
        fixAPose()

        let oldNodes = nodes
        let oldJointNodes = jointNodes
        let oldSortedNodes = sortedNodes
        let oldVRMBones = vrmHumanBones

        nodes = other.nodes
        sortedNodes = other.sortedNodes
        jointNodes = other.jointNodes
        keyframeTimes = other.keyframeTimes
        outputData = other.outputData
        animations = other.animations
        vrmHumanBones = other.vrmHumanBones

        var newIndexByName: [String: Int] = [:]
        for (i, node) in nodes.enumerated() where newIndexByName[node.name] == nil { newIndexByName[node.name] = i }
        var oldIndexByName: [String: Int] = [:]
        for (i, node) in oldNodes.enumerated() where oldIndexByName[node.name] == nil { oldIndexByName[node.name] = i }

        // Which old node each new node stands for, and back.
        var oldToNew: [Int: Int] = [:]
        var newToOld: [Int: Int] = [:]
        for (i, newNode) in nodes.enumerated() {
            let name = newNode.name.hasPrefix("mixamorig:") ? String(newNode.name.dropFirst("mixamorig:".count)) : newNode.name
            var oldIndex: Int?
            if let oldVRMBones, let vrmName = Self.rpmToVRMBoneName[name], let bone = oldVRMBones[vrmName] {
                guard bone >= 0, bone < oldNodes.count else { throw DecodeError.invalid("VRM node_index is out of bounds.") }
                oldIndex = bone
            }
            if oldIndex == nil { oldIndex = oldIndexByName[name] }
            if oldIndex == nil { oldIndex = oldIndexByName["mixamorig:" + newNode.name] }
            if let oldIndex {
                newToOld[i] = oldIndex
                oldToNew[oldIndex] = i
            }
        }
        for (i, oldNode) in oldNodes.enumerated() where oldToNew[i] == nil {
            if let rpmName = Self.vrmToRPMNames[oldNode.name], let newIndex = newIndexByName[rpmName] {
                oldToNew[i] = newIndex
                newToOld[newIndex] = i
            }
        }

        // Old nodes still unmatched become new nodes, under their parent's new node. Several
        // passes, as a child can come before its parent (Tail_2, Tail_1, Tail).
        let initialNewNodeCount = nodes.count
        var pass = 0
        while true {
            var madeChange = false
            for (i, oldNode) in oldNodes.enumerated() where oldToNew[i] == nil {
                guard let newParent = oldToNew[oldNode.parentIndex] else { continue }
                let newIndex = nodes.count
                var node = oldNode
                node.parentIndex = newParent
                // The node's translation, given in its old parent's space, moved to its new
                // parent's: old parent to model, then model to new parent (rotations only).
                if newParent >= initialNewNodeCount {
                    node.retargetAdjustment = matrix_identity_float4x4
                } else {
                    let oldParentToModel = Self.withTranslation(Self.affineInverse(oldNodes[oldNode.parentIndex].inverseBindMatrix), SIMD4(0, 0, 0, 1))
                    let newParentToChild = Self.withTranslation(nodes[newParent].inverseBindMatrix, SIMD4(0, 0, 0, 1))
                    node.retargetAdjustment = newParentToChild * oldParentToModel
                }
                nodes.append(node)
                sortedNodes.append(newIndex)
                for a in animations.indices { animations[a].channels.append(Channels()) }
                oldToNew[i] = newIndex
                newToOld[newIndex] = i
                madeChange = true
            }
            if !madeChange { break }
            if pass > 100 { throw DecodeError.invalid("Apparent infinite loop while creating node mappings") }
            pass += 1
        }

        let oldToObject = Self.restTransforms(oldNodes, sorted: oldSortedNodes)
        let newToObject = Self.restTransforms(nodes, sorted: sortedNodes)

        // Bone lengths: an extra translation per node, so that the animation's translations,
        // which suit the other skeleton, give this skeleton's bone lengths.
        for i in nodes.indices {
            guard let oldIndex = newToOld[i] else { continue }
            let oldNode = oldNodes[oldIndex]
            let newNode = nodes[i]
            var adjustment = matrix_identity_float4x4
            if oldNode.parentIndex != -1, newNode.parentIndex != -1 {
                if i < initialNewNodeCount {
                    let newParent = nodes[newNode.parentIndex]
                    // Translations are directions here (w = 0), as upstream stores them.
                    var newTranslationModel: SIMD4<Float> = newToObject[newNode.parentIndex] * newNode.translation

                    // As upstream's std::map operator[], a lookup that misses adds a 0.
                    let mappedOldParent: Int
                    if let m = oldToNew[oldNode.parentIndex] { mappedOldParent = m } else { oldToNew[oldNode.parentIndex] = 0; mappedOldParent = 0 }
                    // The old parent is the new grandparent: e.g. a VRM chest standing for both
                    // Spine1 and Spine2. Upstream handles Spine2 only.
                    if mappedOldParent != newNode.parentIndex, newParent.name == "Spine2", newParent.parentIndex >= 0 {
                        let grandparentToWorld = Self.affineInverse(nodes[newParent.parentIndex].inverseBindMatrix)
                        let parentTranslationModel: SIMD4<Float> = grandparentToWorld * newParent.translation
                        newTranslationModel = newTranslationModel + parentTranslationModel
                    }

                    let oldTranslationModel: SIMD4<Float> = oldToObject[oldNode.parentIndex] * oldNode.translation
                    let retargetModel: SIMD4<Float> = oldTranslationModel - newTranslationModel
                    let retargetParent: SIMD4<Float> = newParent.inverseBindMatrix * retargetModel
                    adjustment = Self.translationMatrix(retargetParent)
                } else {
                    adjustment = newNode.retargetAdjustment
                }
            }
            nodes[i].retargetAdjustment = adjustment
        }

        // The skin's joints, now new nodes. Each inverse bind matrix takes a vertex of this
        // avatar's mesh into a space at the old bone's position with the new bone's orientation,
        // after turning the mesh into its posed (T-pose) form.
        jointNodes = oldJointNodes
        for j in jointNodes.indices {
            let oldJoint = jointNodes[j]
            guard let newJoint = oldToNew[oldJoint] else {
                jointNodes[j] = 0
                continue
            }
            jointNodes[j] = newJoint
            let oldNode = oldNodes[oldJoint]
            let oldNodePosition: SIMD4<Float> = Self.affineInverse(oldNode.inverseBindMatrix).columns.3

            let bindMatrix = Self.withTranslation(Self.affineInverse(nodes[newJoint].inverseBindMatrix), oldNodePosition)
            let desiredInverseBind = Self.affineInverse(bindMatrix)

            let meshToPoseRotation = Self.withTranslation(oldToObject[oldJoint] * oldNode.inverseBindMatrix, SIMD4(0, 0, 0, 1))
            let meshToBoneOrigin = Self.translationMatrix(-oldNodePosition)
            let boneOriginToMesh = Self.translationMatrix(oldNodePosition)
            nodes[newJoint].inverseBindMatrix = desiredInverseBind * (boneOriginToMesh * meshToPoseRotation * meshToBoneOrigin)
        }

        try checkValid()
    }

    /// Adds `other`'s animations, matching its nodes to these by name (upstream
    /// `appendAnimationData`). Nodes it doesn't name stay at rest in those animations.
    public mutating func append(_ other: AnimationData) {
        let timesOffset = Int32(keyframeTimes.count), outputOffset = Int32(outputData.count)
        keyframeTimes += other.keyframeTimes
        outputData += other.outputData

        var otherIndexByName: [String: Int] = [:]
        for (i, node) in other.nodes.enumerated() where otherIndexByName[node.name] == nil { otherIndexByName[node.name] = i }
        let channelCount = animations.first?.channels.count ?? nodes.count

        for var animation in other.animations {
            var channels = [Channels](repeating: Channels(), count: channelCount)
            for i in channels.indices where i < nodes.count {
                guard let o = otherIndexByName[nodes[i].name], o < animation.channels.count else { continue }
                var c = animation.channels[o]
                func offset(_ v: inout Int32, _ by: Int32) { if v != -1 { v += by } }
                offset(&c.translationInput, timesOffset)
                offset(&c.rotationInput, timesOffset)
                offset(&c.scaleInput, timesOffset)
                offset(&c.translationOutput, outputOffset)
                offset(&c.rotationOutput, outputOffset)
                offset(&c.scaleOutput, outputOffset)
                channels[i] = c
            }
            animation.channels = channels
            animation.usedInputAccessors = animation.usedInputAccessors.map { $0 + Int(timesOffset) }
            animations.append(animation)
        }
    }

    // MARK: - A-pose

    /// Ready Player Me avatars can come in an A-pose, arms down, rather than the T-pose the
    /// animations expect. If the right shoulder is well above the elbow, turn the arms and legs
    /// to a T-pose (upstream's rotations, read from an RPM armature in Blender).
    private mutating func fixAPose() {
        let head = restPositionInModel("Head")
        guard head != SIMD4(0, 0, 0, 1) else { return }
        let hipsToHead: SIMD4<Float> = head - restPositionInModel("Hips")
        let c = Self.greatestAbsComponent(hipsToHead)
        var up = SIMD4<Float>(repeating: 0)
        let component = hipsToHead[c]
        up[c] = Float(signOf: component, magnitudeOf: component == 0 ? 0 : 1)
        let elbowUp = simd_dot(restPositionInModel("RightForeArm"), up)
        let shoulderUp = simd_dot(restPositionInModel("RightArm"), up)
        guard shoulderUp > elbowUp + 0.2 else { return }
        for i in nodes.indices {
            if let fix = Self.aPoseToTPose[nodes[i].name] {
                nodes[i].rotation = nodes[i].rotation * fix
            }
        }
    }

    /// Where a node sits in model space at rest, ignoring retargeting (upstream
    /// `getNodePositionModelSpace(name, false)`); (0, 0, 0, 1) if there's no such node.
    public func restPositionInModel(_ name: String) -> SIMD4<Float> {
        guard let start = sortedNodes.first(where: { nodes[$0].name == name }) else { return SIMD4(0, 0, 0, 1) }
        var point = SIMD4<Float>(0, 0, 0, 1)
        var i = start
        while true {
            point = Self.rest(nodes[i]).matrix * point
            let parent = nodes[i].parentIndex
            if parent == -1 { return point }
            i = parent
        }
    }

    /// Where a node sits in model space at rest, with each node's retarget adjustment applied
    /// to it below its parent (upstream `getNodePositionModelSpace(name, true)`, used to stand a
    /// retargeted avatar on the ground); (0, 0, 0, 1) if there's no such node.
    public func retargetedRestPositionInModel(_ name: String) -> SIMD4<Float> {
        guard let start = sortedNodes.first(where: { nodes[$0].name == name }) else { return SIMD4(0, 0, 0, 1) }
        var point = SIMD4<Float>(0, 0, 0, 1)
        var i = start
        while true {
            point = Self.rest(nodes[i]).matrix * point
            let parent = nodes[i].parentIndex
            if parent == -1 { return point }
            point = nodes[i].retargetAdjustment * point
            i = parent
        }
    }

    private static func greatestAbsComponent(_ v: SIMD4<Float>) -> Int {
        if abs(v.x) > abs(v.y) {
            return abs(v.x) > abs(v.z) ? 0 : 2
        }
        return abs(v.y) > abs(v.z) ? 1 : 2
    }

    private static let aPoseToTPose: [String: simd_quatf] = [
        "LeftShoulder": simd_quatf(ix: -0.098683, iy: -0.000554, iz: 0.008488, r: 0.995083),
        "LeftArm": simd_quatf(ix: -0.407336, iy: -0.014443, iz: 0.046998, r: 0.911954),
        "LeftForeArm": simd_quatf(ix: 0.054907, iy: 0, iz: -0.219231, r: 0.974127),
        "LeftHand": simd_quatf(ix: -0.033638, iy: 0.065736, iz: -0.033287, r: 0.996714),
        "LeftUpLeg": simd_quatf(ix: 0.011419, iy: 0.000023, iz: -0.031525, r: 0.999438),
        "RightShoulder": simd_quatf(ix: -0.098677, iy: 0.000554, iz: -0.008487, r: 0.995083),
        "RightArm": simd_quatf(ix: -0.407333, iy: 0.014444, iz: -0.046999, r: 0.911955),
        "RightForeArm": simd_quatf(ix: 0.054904, iy: 0, iz: 0.219231, r: 0.974127),
        "RightHand": simd_quatf(ix: -0.033641, iy: -0.065742, iz: 0.033288, r: 0.996714),
        "RightUpLeg": simd_quatf(ix: 0.011416, iy: -0.000016, iz: 0.03153, r: 0.999438),
    ]

    // MARK: - Matrices

    /// Each node's rest transform to model space, without retargeting.
    private static func restTransforms(_ nodes: [Node], sorted: [Int]) -> [simd_float4x4] {
        var result = [simd_float4x4](repeating: matrix_identity_float4x4, count: nodes.count)
        for i in sorted {
            let trs = rest(nodes[i]).matrix
            let parent = nodes[i].parentIndex
            result[i] = parent == -1 ? trs : result[parent] * trs
        }
        return result
    }

    /// Upstream `Matrix4f::getInverseForAffine3Matrix`: assumes a bottom row of (0, 0, 0, 1).
    static func affineInverse(_ m: simd_float4x4) -> simd_float4x4 {
        let upper = simd_float3x3(
            SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
            SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
            SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        )
        let inv = upper.inverse
        let t = SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
        let it: SIMD3<Float> = -(inv * t)
        return simd_float4x4(columns: (
            SIMD4(inv.columns.0, 0),
            SIMD4(inv.columns.1, 0),
            SIMD4(inv.columns.2, 0),
            SIMD4(it, 1)
        ))
    }

    /// The matrix with its last column replaced.
    static func withTranslation(_ m: simd_float4x4, _ column: SIMD4<Float>) -> simd_float4x4 {
        var r = m
        r.columns.3 = column
        return r
    }

    /// Upstream `Matrix4f::translationMatrix`: moves by v's x, y and z.
    static func translationMatrix(_ v: SIMD4<Float>) -> simd_float4x4 {
        withTranslation(matrix_identity_float4x4, SIMD4(v.x, v.y, v.z, 1))
    }

    // MARK: - Bone names

    /// Ready Player Me bone names and the VRM human bone each stands for ("" for none).
    private static let rpmToVRMBones: [(String, String)] = [
        ("Hips", "hips"), ("Spine", "spine"), ("Spine1", "chest"), ("Spine2", "upperChest"),
        ("Neck", "neck"), ("Head", "head"), ("HeadTop_End", ""), ("LeftEye", "leftEye"), ("RightEye", "rightEye"),
        ("LeftShoulder", "leftShoulder"), ("LeftArm", "leftUpperArm"), ("LeftForeArm", "leftLowerArm"), ("LeftHand", "leftHand"),
        ("LeftHandThumb1", "leftThumbProximal"), ("LeftHandThumb2", "leftThumbIntermediate"), ("LeftHandThumb3", "leftThumbDistal"), ("LeftHandThumb4", ""),
        ("LeftHandIndex1", "leftIndexProximal"), ("LeftHandIndex2", "leftIndexIntermediate"), ("LeftHandIndex3", "leftIndexDistal"), ("LeftHandIndex4", ""),
        ("LeftHandMiddle1", "leftMiddleProximal"), ("LeftHandMiddle2", "leftMiddleIntermediate"), ("LeftHandMiddle3", "leftMiddleDistal"), ("LeftHandMiddle4", ""),
        ("LeftHandRing1", "leftRingProximal"), ("LeftHandRing2", "leftRingIntermediate"), ("LeftHandRing3", "leftRingDistal"), ("LeftHandRing4", ""),
        ("LeftHandPinky1", "leftLittleProximal"), ("LeftHandPinky2", "leftLittleIntermediate"), ("LeftHandPinky3", "leftLittleDistal"), ("LeftHandPinky4", ""),
        ("RightShoulder", "rightShoulder"), ("RightArm", "rightUpperArm"), ("RightForeArm", "rightLowerArm"), ("RightHand", "rightHand"),
        ("RightHandThumb1", "rightThumbProximal"), ("RightHandThumb2", "rightThumbIntermediate"), ("RightHandThumb3", "rightThumbDistal"), ("RightHandThumb4", ""),
        ("RightHandRing1", "rightRingProximal"), ("RightHandRing2", "rightRingIntermediate"), ("RightHandRing3", "rightRingDistal"), ("RightHandRing4", ""),
        ("RightHandMiddle1", "rightMiddleProximal"), ("RightHandMiddle2", "rightMiddleIntermediate"), ("RightHandMiddle3", "rightMiddleDistal"), ("RightHandMiddle4", ""),
        ("RightHandIndex1", "rightIndexProximal"), ("RightHandIndex2", "rightIndexIntermediate"), ("RightHandIndex3", "rightIndexDistal"), ("RightHandIndex4", ""),
        ("RightHandPinky1", "rightLittleProximal"), ("RightHandPinky2", "rightLittleIntermediate"), ("RightHandPinky3", "rightLittleDistal"), ("RightHandPinky4", ""),
        ("LeftUpLeg", "leftUpperLeg"), ("LeftLeg", "leftLowerLeg"), ("LeftFoot", "leftFoot"), ("LeftToeBase", "leftToes"), ("LeftToe_End", ""),
        ("RightUpLeg", "rightUpperLeg"), ("RightLeg", "rightLowerLeg"), ("RightFoot", "rightFoot"), ("RightToeBase", "rightToes"), ("RightToe_End", ""),
    ]

    private static let rpmToVRMBoneName: [String: String] = Dictionary(rpmToVRMBones, uniquingKeysWith: { _, last in last })

    /// Node names in VRM and other rigs, and the Ready Player Me bone each matches. Upstream
    /// builds a std::map with insert, so for a repeated name the first entry wins.
    private static let vrmToRPMNames: [String: String] = {
        var pairs: [(String, String)] = [
            // vroidhub_avatarsample_A.vrm and testguy.vrm
            ("J_Bip_L_Index3_end", "LeftHandIndex4"), ("J_Bip_L_Little3_end", "LeftHandPinky4"),
            ("J_Bip_L_Middle3_end", "LeftHandMiddle4"), ("J_Bip_L_Ring3_end", "LeftHandRing4"),
            ("J_Bip_R_Index3_end", "RightHandIndex4"), ("J_Bip_R_Little3_end", "RightHandPinky4"),
            ("J_Bip_R_Middle3_end", "RightHandMiddle4"), ("J_Bip_R_Ring3_end", "RightHandRing4"),
            ("J_Bip_L_Little2", "LeftHandPinky2"), ("J_Bip_L_Thumb3_end", "LeftHandThumb4"), ("J_Bip_L_Thumb1", "LeftHandThumb1"),
            ("J_Bip_R_Little2", "RightHandPinky2"), ("J_Bip_R_Thumb3_end", "RightHandThumb4"), ("J_Bip_R_Thumb1", "RightHandThumb1"),
            // PolygonApe_97.vrm
            ("LittleFinger1_L", "LeftHandPinky1"), ("LittleFinger2_L", "LeftHandPinky2"), ("LittleFinger3_L", "LeftHandPinky3"), ("LittleFinger3_L_end", "LeftHandPinky4"),
            ("RingFinger1_L", "LeftHandRing1"), ("RingFinger2_L", "LeftHandRing2"), ("RingFinger3_L", "LeftHandRing3"), ("RingFinger3_L_end", "LeftHandRing4"),
            ("MiddleFinger1_L", "LeftHandMiddle1"), ("MiddleFinger2_L", "LeftHandMiddle2"), ("MiddleFinger3_L", "LeftHandMiddle3"), ("MiddleFinger3_L_end", "LeftHandMiddle4"),
            ("IndexFinger1_L", "LeftHandIndex1"), ("IndexFinger2_L", "LeftHandIndex2"), ("IndexFinger3_L", "LeftHandIndex3"), ("IndexFinger3_L_end", "LeftHandIndex4"),
            ("Thumb0_R", "LeftHandThumb1"), ("Thumb1_R", "LeftHandThumb2"), ("Thumb2_R", "LeftHandThumb3"), ("Thumb2_R_end", "LeftHandThumb4"),
            ("LittleFinger1_R", "RightHandPinky1"), ("LittleFinger2_R", "RightHandPinky2"), ("LittleFinger3_R", "RightHandPinky3"), ("LittleFinger3_R_end", "RightHandPinky4"),
            ("RingFinger1_R", "RightHandRing1"), ("RingFinger2_R", "RightHandRing2"), ("RingFinger3_R", "RightHandRing3"), ("RingFinger3_R_end", "RightHandRing4"),
            ("MiddleFinger1_R", "RightHandMiddle1"), ("MiddleFinger2_R", "RightHandMiddle2"), ("MiddleFinger3_R", "RightHandMiddle3"), ("MiddleFinger3_R_end", "RightHandMiddle4"),
            ("IndexFinger1_R", "RightHandIndex1"), ("IndexFinger2_R", "RightHandIndex2"), ("IndexFinger3_R", "RightHandIndex3"), ("IndexFinger3_R_end", "RightHandIndex4"),
            ("Thumb0_R", "RightHandThumb1"), ("Thumb1_R", "RightHandThumb2"), ("Thumb2_R", "RightHandThumb3"), ("Thumb2_R_end", "RightHandThumb4"),
            ("J_Bip_L_ToeBase_end", "LeftToe_End"), ("J_Bip_R_ToeBase_end", "RightToe_End"),
        ]
        // Mixamo finger names: Mixamorig_LeftHandPinky2 is LeftHandPinky2.
        for finger in ["Pinky", "Ring", "Middle", "Index", "Thumb"] {
            for joint in 1...4 {
                for side in ["Left", "Right"] {
                    let name = "\(side)Hand\(finger)\(joint)"
                    pairs.append(("Mixamorig_" + name, name))
                }
            }
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }()
}
