import Foundation
import simd
import Testing
import SubstrataAssets
import SubstrataProtocol
@testable import SubstrataRender
#if canImport(RealityKit)
import RealityKit
#endif

/// The default avatar (xbot) with the bundled movement animations, set up for drawing.
@Suite("Avatar models")
struct AvatarModelTests {
    static func xbot() throws -> AvatarModel {
        try AvatarModel(meshBytes: try AvatarModel.defaultMeshBytes(), animations: try AvatarModel.bundledAnimations())
    }

    @Test func bundledAnimationsLoadIdleFirst() throws {
        let animations = try AvatarModel.bundledAnimations()
        #expect(animations.count == AvatarModel.movementAnimationNames.count)
        #expect(animations.first?.animations.first?.name == "Idle")
    }

    #if canImport(RealityKit)
    @Test func aModelsBytesCountItsVerticesSkinAndAnimations() throws {
        let model = try Self.xbot()
        let vertices = model.mesh.vertexCount
        // At least positions, normals and the skin's joints and weights for every vertex.
        #expect(AvatarRenderer.bytes(of: model) >= vertices * (16 + 16 + 8 + 16) + model.mesh.indices.count * 4)
        var bare = model
        bare.animation = nil
        #expect(AvatarRenderer.bytes(of: bare) < AvatarRenderer.bytes(of: model))
    }
    #endif

    @Test func xbotIsSkinnedWithEveryAnimation() throws {
        let model = try Self.xbot()
        #expect(model.isSkinned)
        let data = try #require(model.animation)
        #expect(data.animations.map(\.name) == ["Idle", "Walking", "Walking Backward", "Running", "Running Backward", "Floating", "Flying", "Left Turn", "Right Turn"])
        #expect(model.influenceJoints.count == model.mesh.vertexCount)
        #expect(model.influenceWeights.count == model.mesh.vertexCount)
        // Parents come before children, as RealityKit wants.
        for (i, parent) in model.skeletonParents.enumerated() { #expect(parent < i) }
        let joints = model.skeletonNodes.count
        #expect(model.influenceJoints.allSatisfy { Int($0.max()) < joints })
        for w in model.influenceWeights { #expect(abs(w.sum() - 1) < 1e-2) }
    }

    /// Arm IK puts the wrist where asked when it's in reach, and points the arm at it when
    /// it isn't, leaving the rest of the body as it was.
    @Test(arguments: [AvatarModel.Side.left, .right])
    func armsReachForHolds(side: AvatarModel.Side) throws {
        let model = try Self.xbot()
        let poses = model.jointPoses(animation: 0, time: 0.5)
        let prefix = side == .left ? "Left" : "Right"
        let shoulder = try #require(model.jointPosition(prefix + "Arm", poses))
        let elbow = try #require(model.jointPosition(prefix + "ForeArm", poses))
        let wrist = try #require(model.jointPosition(prefix + "Hand", poses))
        let reach = simd_distance(shoulder, elbow) + simd_distance(elbow, wrist)
        // In front of the shoulder and a little down, at 70% of the arm's length (model is
        // y up, facing +z).
        let target = shoulder + simd_normalize(SIMD3<Float>(0, -0.4, 1)) * reach * 0.7
        let held = model.reach(poses, side: side, wrist: target)
        let got = try #require(model.jointPosition(prefix + "Hand", held))
        #expect(simd_distance(got, target) < reach * 0.01)
        // Bones keep their length, and the shoulder stays put.
        #expect(abs(simd_distance(try #require(model.jointPosition(prefix + "ForeArm", held)), got) - simd_distance(elbow, wrist)) < reach * 0.01)
        #expect(simd_distance(try #require(model.jointPosition(prefix + "Arm", held)), shoulder) < 1e-3 * reach)
        // The other arm and the head don't move.
        let other = side == .left ? "RightHand" : "LeftHand"
        #expect(simd_distance(try #require(model.jointPosition(other, held)), try #require(model.jointPosition(other, poses))) < 1e-3 * reach)
        #expect(simd_distance(try #require(model.jointPosition("Head", held)), try #require(model.jointPosition("Head", poses))) < 1e-3 * reach)

        // Too far: the arm points straight at it.
        let far = shoulder + SIMD3<Float>(0, 0, 1) * reach * 3
        let stretched = model.reach(poses, side: side, wrist: far)
        let hand = try #require(model.jointPosition(prefix + "Hand", stretched))
        #expect(simd_dot(simd_normalize(hand - shoulder), SIMD3(0, 0, 1)) > 0.999)
        #expect(simd_distance(hand, shoulder) > reach * 0.99)
    }

    /// The poses handed to RealityKit, chained parent to child, give the same joint matrices
    /// as the upstream-checked playback (`AnimationData.objectTransforms`).
    @Test(arguments: [(0, Float(0.4)), (1, Float(0.7)), (3, Float(0.2))])
    func jointPosesMatchPlayback(animation: Int, time: Float) throws {
        let model = try Self.xbot()
        let data = try #require(model.animation)
        let expected = data.objectTransforms(data.sample(animation: animation, time: time))
        let poses = model.jointPoses(animation: animation, time: time)
        var world = [simd_float4x4](repeating: matrix_identity_float4x4, count: poses.count)
        for (i, pose) in poses.enumerated() {
            let parent = model.skeletonParents[i]
            world[i] = parent == -1 ? pose.matrix : world[parent] * pose.matrix
        }
        var worst: Float = 0
        for (i, node) in model.skeletonNodes.enumerated() {
            let a = world[i], b = expected[node]
            for c in 0..<4 { worst = max(worst, simd_length(a[c] - b[c])) }
        }
        #expect(worst < 1e-4)
    }

    @Test func decomposeRebuildsAMatrix() {
        let m = simd_float4x4(simd_quatf(angle: 0.7, axis: simd_normalize(SIMD3(1, 2, 3)))) * simd_float4x4(diagonal: SIMD4(2, 3, 4, 1))
        var moved = m
        moved.columns.3 = SIMD4(1, -2, 3, 1)
        let back = AvatarModel.decompose(moved).matrix
        for c in 0..<4 { #expect(simd_length(back[c] - moved[c]) < 1e-5) }
    }

    /// The default avatar stands with its feet on the ground and faces along its heading
    /// (heading 0 is Substrata's +x, the scene's +x).
    @Test func defaultAvatarStandsOnItsFeetFacingForwards() throws {
        let model = try Self.xbot()
        let toFeet = AvatarModel.modelToFeet(AvatarModel.preObjectToWorld(AvatarSettings()))
        let ys = model.mesh.positions.map { (toFeet * SIMD4($0, 1)).y }
        #expect(abs(ys.min()! - 0) < 0.02)
        #expect(ys.max()! > 1.7 && ys.max()! < 2.0)
        // glTF models face +z.
        let forwards = toFeet * SIMD4<Float>(0, 0, 1, 0)
        #expect(simd_distance(SIMD3(forwards.x, forwards.y, forwards.z), SIMD3(1, 0, 0)) < 1e-5)
    }

    @Test func settingsMatrixIsUsedForChosenModels() {
        var settings = AvatarSettings(modelURL: "someone_vrm_1.bmesh")
        settings.preObjectToWorldMatrix = [2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2, 0, 0, 0, 0, 1]
        #expect(AvatarModel.preObjectToWorld(settings) == simd_float4x4(diagonal: SIMD4(2, 2, 2, 1)))
        settings.preObjectToWorldMatrix = [.nan] + Array(repeating: 0, count: 15)
        #expect(AvatarModel.preObjectToWorld(settings) == AvatarModel.defaultPreObjectToWorld)
    }

    #if canImport(RealityKit)
    @MainActor
    @Test func realityKitTakesTheSkinnedMesh() throws {
        let model = try Self.xbot()
        let names = SkinnedAvatar.jointNames(model)
        #expect(Set(names).count == names.count)
        let mesh = try SkinnedAvatar.meshResource(model)
        let entity = ModelEntity(mesh: mesh, materials: [SimpleMaterial()])
        #expect(entity.jointNames.count == names.count)
        entity.jointTransforms = model.jointPoses(animation: 1, time: 0.3).map(SkinnedAvatar.transform)
        #expect(entity.jointTransforms.count == names.count)
    }
    #endif
}
