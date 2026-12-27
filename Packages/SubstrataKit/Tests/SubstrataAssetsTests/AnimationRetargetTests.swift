import Foundation
import Testing
import simd
import SubstrataTestFixtures
@testable import SubstrataAssets

/// Retargeting checked against glare-core's own `loadAndRetargetAnim` and `appendAnimationData`
/// (Tools/GoldenFixtures/dump_retarget.cpp): the shared animations set up on an avatar the way
/// the desktop client does it, then posed.
@Suite("Animation retargeting")
struct AnimationRetargetTests {
    struct Expected: Decodable {
        struct Node: Decodable {
            var name: String
            var parent: Int
            var translation: [Float]
            var rotation: [Float]
            var scale: [Float]
            var inverse_bind_matrix: [Float]
            var retarget_adjustment: [Float]
        }
        struct Pose: Decodable {
            var time: Float
            var joints: [[Float]]
        }
        struct Animation: Decodable {
            var name: String
            var length: Float
            var channels: [[Int32]]
            var poses: [Pose]
        }
        var nodes: [Node]
        var sorted_nodes: [Int]
        var joint_nodes: [Int]
        var animations: [Animation]
    }

    static func subanim(_ name: String) throws -> AnimationData {
        try AnimationData.decodeSubanim(try GoldenFixtures.animation(name, extension: "subanim"))
    }

    static func floats(_ m: simd_float4x4) -> [Float] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    /// The largest difference, relative to the size of each expected value.
    static func worst(_ got: [Float], _ expected: [Float]) -> Float {
        var w: Float = 0
        for (g, e) in zip(got, expected) { w = max(w, abs(g - e) / max(1, abs(e))) }
        return w
    }

    @Test("Matches glare-core", arguments: [
        ("xbot", ["Idle", "Walking", "Floating"]),
        ("Fox_glb_3500729461392160556", ["Idle"]),
    ])
    func matchesUpstream(avatar: String, animationNames: [String]) throws {
        let expected = try JSONDecoder().decode(Expected.self, from: Data(try GoldenFixtures.animation(avatar + ".retarget", extension: "json")))
        var data = try #require(try BatchedMesh.decode(try GoldenFixtures.mesh(avatar)).decodeAnimation())
        let anims = try animationNames.map(Self.subanim)
        try data.retarget(anims[0])
        for anim in anims.dropFirst() { data.append(anim) }

        #expect(data.nodes.map(\.name) == expected.nodes.map(\.name))
        #expect(data.nodes.map(\.parentIndex) == expected.nodes.map(\.parent))
        #expect(data.sortedNodes == expected.sorted_nodes)
        #expect(data.jointNodes == expected.joint_nodes)
        guard data.nodes.count == expected.nodes.count else { return }

        var worstNode: Float = 0
        for (node, e) in zip(data.nodes, expected.nodes) {
            let t = node.translation, s = node.scale, r = node.rotation.vector
            worstNode = max(worstNode, Self.worst([t.x, t.y, t.z, t.w], e.translation))
            worstNode = max(worstNode, Self.worst([r.x, r.y, r.z, r.w], e.rotation))
            worstNode = max(worstNode, Self.worst([s.x, s.y, s.z, s.w], e.scale))
            worstNode = max(worstNode, Self.worst(Self.floats(node.retargetAdjustment), e.retarget_adjustment))
            worstNode = max(worstNode, Self.worst(Self.floats(node.inverseBindMatrix), e.inverse_bind_matrix))
        }
        #expect(worstNode < 1e-4, "nodes are off by \(worstNode)")

        // Channels: upstream keeps each appended animation's keyframes with it; here they're
        // appended to the shared lists, so accessors are offset by what came before.
        #expect(data.animations.map(\.name) == expected.animations.map(\.name))
        var timesOffset: Int32 = 0, outputOffset: Int32 = 0
        for (a, e) in zip(data.animations.indices, expected.animations) {
            let animation = data.animations[a]
            #expect(animation.length == e.length)
            let got = animation.channels.map { c -> [Int32] in
                func back(_ v: Int32, _ by: Int32) -> Int32 { v == -1 ? -1 : v - by }
                return [back(c.translationInput, timesOffset), back(c.translationOutput, outputOffset),
                        back(c.rotationInput, timesOffset), back(c.rotationOutput, outputOffset),
                        back(c.scaleInput, timesOffset), back(c.scaleOutput, outputOffset)]
            }
            #expect(got == e.channels, "channels of \(e.name)")
            timesOffset += Int32(anims[a].keyframeTimes.count)
            outputOffset += Int32(anims[a].outputData.count)

            for pose in e.poses {
                let joints = data.jointMatrices(data.objectTransforms(data.sample(animation: a, time: pose.time)))
                #expect(joints.count == pose.joints.count)
                var worst: Float = 0
                for (m, expectedJoint) in zip(joints, pose.joints) { worst = max(worst, Self.worst(Self.floats(m), expectedJoint)) }
                #expect(worst < 1e-3, "\(e.name) at \(pose.time) s is off by \(worst)")
            }
        }
    }

    @Test func appendedAnimationsKeepTheirOwnKeyframes() throws {
        var data = try #require(try BatchedMesh.decode(try GoldenFixtures.mesh("xbot")).decodeAnimation())
        let idle = try Self.subanim("Idle"), walking = try Self.subanim("Walking")
        try data.retarget(idle)
        data.append(walking)
        #expect(data.keyframeTimes.count == idle.keyframeTimes.count + walking.keyframeTimes.count)
        #expect(data.outputData.count == idle.outputData.count + walking.outputData.count)
        #expect(data.animations[1].usedInputAccessors.allSatisfy { $0 >= idle.keyframeTimes.count })
        #expect(data.animations.allSatisfy { $0.channels.count == data.animations[0].channels.count })
    }

    @Test func affineInverse() {
        let m = simd_float4x4(columns: (SIMD4(0, 2, 0, 0), SIMD4(-2, 0, 0, 0), SIMD4(0, 0, 2, 0), SIMD4(1, 2, 3, 1)))
        let product = m * AnimationData.affineInverse(m)
        for (g, e) in zip(AnimationRetargetTests.floats(product), AnimationRetargetTests.floats(matrix_identity_float4x4)) {
            #expect(abs(g - e) < 1e-6)
        }
    }
}
