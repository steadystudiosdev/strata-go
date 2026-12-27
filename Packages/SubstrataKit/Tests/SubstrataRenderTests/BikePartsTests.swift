import Foundation
import simd
import Testing
import SubstrataAssets
@testable import SubstrataRender

/// The motorbike's moving parts, posed as upstream `BikePhysics::update` does. No bike model
/// ships with the app, so these rename bones of the default avatar to the bike's.
@Suite("Bike parts")
struct BikePartsTests {
    /// xbot with its bones `renames` (Mixamo name to bike part name).
    static func model(_ renames: [String: String]) throws -> AvatarModel {
        var model = try AvatarModel(meshBytes: try AvatarModel.defaultMeshBytes(), animations: [])
        for (from, to) in renames {
            let joint = try #require(model.joint(named: from))
            model.animation?.nodes[model.skeletonNodes[joint]].name = to
        }
        return model
    }

    /// A turn's size, whichever of its two quaternions decompose gave.
    static func angle(_ q: simd_quatf) -> Float { 2 * acos(min(1, abs(q.real))) }

    @Test func aModelWithoutBikeBonesHasNoParts() throws {
        #expect(BikeParts(model: try Self.model([:])) == nil)
    }

    @Test func atRestNothingMoves() throws {
        let model = try Self.model(["Hips": "Wheel-back", "Spine": "Steering bone"])
        let parts = try #require(BikeParts(model: model))
        let poses = parts.poses(BikeParts.State(frontSuspension: 0.29, backSuspension: 0.225))
        let rest = model.restPoses
        // The back arm's rest length is 0.225 and the front's 0.29: no part moves there but
        // the lower pistons, which upstream rests at 0.23 (none here).
        for i in poses.indices {
            #expect(simd_distance(poses[i].translation, rest[i].translation) < 1e-4)
            #expect(abs(abs(simd_dot(poses[i].rotation.vector, rest[i].rotation.vector)) - 1) < 1e-4)
        }
    }

    @Test func wheelsRollAndBarsTurn() throws {
        let model = try Self.model(["Hips": "Wheel-back", "Spine": "Steering bone"])
        let parts = try #require(BikeParts(model: model))
        let rest = model.restPoses
        let poses = parts.poses(BikeParts.State(steerAngle: 0.3, backSpin: 1.0, frontSuspension: 0.29, backSuspension: 0.225))
        let wheel = try #require(model.joint(named: "Wheel-back")), bars = try #require(model.joint(named: "Steering bone"))
        // Each turns about its own axis, after its rest pose, by the angle asked.
        let turned = simd_mul(rest[wheel].rotation.inverse, poses[wheel].rotation)
        #expect(abs(Self.angle(turned) - 1.0) < 1e-3)
        #expect(abs(abs(turned.axis.x) - 1) < 1e-3)
        let steered = simd_mul(rest[bars].rotation.inverse, poses[bars].rotation)
        #expect(abs(Self.angle(steered) - 0.3) < 1e-3)
        #expect(abs(abs(steered.axis.y) - 1) < 1e-3)
        // The rest of the skeleton stays put.
        for i in poses.indices where i != wheel && i != bars {
            #expect(simd_distance(poses[i].translation, rest[i].translation) < 1e-4)
        }
    }

    @Test func gripsTurnWithTheBars() throws {
        let model = try Self.model(["Spine": "Steering bone"])
        let parts = try #require(BikeParts(model: model))
        let still = try #require(parts.steeringTurn(BikeParts.State()))
        #expect(simd_distance(still.columns.0, SIMD4(1, 0, 0, 0)) < 1e-4)
        #expect(simd_distance(still.columns.3, SIMD4(0, 0, 0, 1)) < 1e-4)
        // Turned, a grip moves; the bars' own pivot doesn't.
        let turn = try #require(parts.steeringTurn(BikeParts.State(steerAngle: 0.4)))
        let bars = try #require(model.jointPosition("Steering bone", model.restPoses))
        let pivot = turn * SIMD4(bars, 1)
        #expect(simd_distance(SIMD3(pivot.x, pivot.y, pivot.z), bars) < 1e-3)
        let grip = turn * SIMD4(bars + SIMD3(0.3, 0, 0), 1)
        #expect(simd_distance(SIMD3(grip.x, grip.y, grip.z), bars + SIMD3(0.3, 0, 0)) > 0.01)
    }

    @Test func theFrontWheelSlidesUpItsForks() throws {
        let model = try Self.model(["Hips": "Wheel-Front"])
        let parts = try #require(BikeParts(model: model))
        let wheel = try #require(model.joint(named: "Wheel-Front"))
        let rest = model.restPoses[wheel]
        let squashed = parts.poses(BikeParts.State(frontSuspension: 0.19))[wheel]
        // 0.1 m shorter, at the model's scale, along the forks (in the joint's own frame).
        let moved = squashed.translation - rest.translation
        let expected = rest.matrix * SIMD4(simd_normalize(SIMD3<Float>(0, 2.37, 1.87)) * (0.1 / 0.18), 0)
        #expect(simd_distance(moved, SIMD3(expected.x, expected.y, expected.z)) < 1e-3)
    }
}

/// The engine's three recordings fade from one to the next as the revs rise, as upstream.
@Suite("Bike sound")
struct BikeSoundTests {
    @Test func idlingIsMostlyTheLowRecording() {
        let mix = BikeSound.engine(rpm: 1000)
        #expect(mix.gains.x > 0.9)
        #expect(mix.gains.z == 0)
        // 1000 rpm fires at 16.7 Hz; the low recording was made at 21.5 Hz.
        #expect(abs(mix.rates.x - 16.667 / 21.5) < 1e-3)
    }

    @Test func highRevsAreMostlyTheHighRecording() {
        let mix = BikeSound.engine(rpm: 9000)
        #expect(mix.gains.z > mix.gains.y)
        #expect(mix.gains.z > mix.gains.x)
        #expect(abs(mix.rates.z - 150 / 122) < 1e-3)
    }

    @Test func loudnessStaysEvenAcrossTheRevs() {
        // Intensities add to about one, so the sound has no hole or bump as it revs.
        for rpm in stride(from: 1000.0, through: 10_000, by: 500) {
            let g = BikeSound.engine(rpm: rpm).gains
            let total = simd_reduce_add(g * g)
            #expect(total > 0.95 && total < 1.06, "rpm \(rpm): \(total)")
        }
    }
}
