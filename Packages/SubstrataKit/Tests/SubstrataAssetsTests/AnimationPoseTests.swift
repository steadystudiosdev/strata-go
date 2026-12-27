import Foundation
import Testing
import simd
import SubstrataTestFixtures
@testable import SubstrataAssets

/// Playback checked against glare-core's maths (Tools/GoldenFixtures/dump_pose.cpp), which
/// poses each animation at a few times the way OpenGLEngine.cpp does.
@Suite("Animation playback")
struct AnimationPoseTests {
    struct ExpectedPose: Decodable {
        var animation: Int
        var time: Float
        var nodes: [[Float]]
    }

    static func load(_ fixture: String) throws -> (AnimationData, [ExpectedPose]) {
        let data: AnimationData
        if fixture.hasPrefix("Fox") {
            data = try #require(try BatchedMesh.decode(try GoldenFixtures.mesh(fixture)).decodeAnimation())
        } else {
            data = try AnimationData.decodeSubanim(try GoldenFixtures.animation(fixture, extension: "subanim"))
        }
        let poses = try JSONDecoder().decode([ExpectedPose].self, from: Data(try GoldenFixtures.animation(fixture + ".pose", extension: "json")))
        return (data, poses)
    }

    @Test("Poses match glare-core", arguments: ["Walking", "Fox_glb_3500729461392160556"])
    func posesMatch(fixture: String) throws {
        let (data, poses) = try Self.load(fixture)
        #expect(!poses.isEmpty)
        for pose in poses {
            let local = data.sample(animation: pose.animation, time: pose.time)
            let world = data.objectTransforms(local)
            #expect(world.count == pose.nodes.count)
            var worst: Float = 0
            for (m, expected) in zip(world, pose.nodes) {
                let got = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
                for (g, e) in zip(got, expected) {
                    // Relative to the size of the value, since the Fox is in centimetres.
                    worst = max(worst, abs(g - e) / max(1, abs(e)))
                }
            }
            #expect(worst < 1e-4, "animation \(pose.animation) at \(pose.time) s is off by \(worst)")
        }
    }

    @Test func floatModWrapsLikeUpstream() {
        #expect(AnimationData.floatMod(5.5, 2) == 1.5)
        #expect(AnimationData.floatMod(-0.5, 2) == 1.5)
        #expect(AnimationData.floatMod(-2, 2) == 0)
    }

    @Test func keyframeSearch() {
        var k = AnimationData.KeyframeTimes(times: [0, 1, 3])
        k.equallySpaced = false
        #expect(AnimationData.locate(k, time: 2, animationLength: 3) == KeyframeLocation(i0: 1, i1: 2, fraction: 0.5))
        #expect(AnimationData.locate(k, time: -1, animationLength: 3) == .first)
        #expect(AnimationData.locate(k, time: 3, animationLength: 3) == KeyframeLocation(i0: 2, i1: 2, fraction: 0))
    }

    @Test func blendingHalfwayBetweenTwoAnimations() throws {
        let (fox, _) = try Self.load("Fox_glb_3500729461392160556")
        let a = fox.sample(animation: 0, time: 0.5)
        let b = fox.sample(animation: 1, time: 0.5)
        let mid = fox.sample(animation: 0, time: 0.5, next: 1, transition: 0.5)
        for i in mid.indices {
            let expected = (a[i].translation + b[i].translation) / 2
            #expect(simd_distance(mid[i].translation, expected) < 1e-3)
        }
        // Fully blended is the second animation (rotations may come out negated, which is the same rotation).
        let end = fox.objectTransforms(fox.sample(animation: 0, time: 0.5, next: 1, transition: 1))
        let bWorld = fox.objectTransforms(b)
        for (m, e) in zip(end, bWorld) {
            #expect(simd_distance(m.columns.3, e.columns.3) < 1e-2)
        }
    }
}
