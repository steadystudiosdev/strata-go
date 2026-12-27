import Foundation
import simd
import Testing
@testable import SubstrataProtocol
@testable import SubstrataRender
@testable import SubstrataWorld

/// The snowboard rider's pose on the default avatar, and the snow the board throws up.
@Suite("Snowboard rider")
struct SnowboardStanceTests {
    static func model() throws -> AvatarModel {
        try AvatarModel(meshBytes: try AvatarModel.defaultMeshBytes(), animations: try AvatarModel.bundledAnimations())
    }

    static func stance() throws -> SnowboardStance {
        let ob = SummonedVehicle.snowboard.newObject(eyes: .zero, heading: 0)
        let script = try #require(VehicleScript(script: ob.script))
        return SnowboardStance(script: script, size: try #require(BoardSize(ob, script: script)))
    }

    @Test func readsTheBindings() throws {
        let stance = try Self.stance()
        // Left foot by the tail, right by the nose, both towards the heels.
        #expect(simd_distance(stance.leftFoot, SIMD3(-0.28, -0.13, 0.02)) < 0.002)
        #expect(simd_distance(stance.rightFoot, SIMD3(0.33, -0.13, 0.02)) < 0.002)
        #expect(stance.grabPoint.x < -0.7)
    }

    /// However low the rider crouches or leans, the feet stay in the bindings.
    @Test func feetStayStrappedIn() throws {
        let model = try Self.model()
        let idle = model.jointPoses(animation: 0, time: 0.5)
        var stance = try Self.stance()
        let standing = model.snowboardPose(idle, stance: stance)
        let left = try #require(model.jointPosition("LeftFoot", standing)), right = try #require(model.jointPosition("RightFoot", standing))
        #expect(abs(simd_distance(left, right) - 0.61) < 0.1)
        for (crouch, lean, grab) in [(Float(1), Float(0), Float(0)), (1.2, 0.27, 0), (1.2, -0.27, 0), (1.5, 0, 0), (1.5, 0, 1)] {
            stance.crouch = crouch
            stance.lean = lean
            stance.grab = grab
            let poses = model.snowboardPose(idle, stance: stance)
            #expect(simd_distance(try #require(model.jointPosition("LeftFoot", poses)), left) < 0.02)
            #expect(simd_distance(try #require(model.jointPosition("RightFoot", poses)), right) < 0.02)
            #expect(try #require(model.jointPosition("Hips", poses)).y < model.jointPosition("Hips", standing)!.y - 0.05)
        }
    }

    @Test func backHandReachesTheBoard() throws {
        let model = try Self.model()
        let idle = model.jointPoses(animation: 0, time: 0.5)
        for noseLeads in [true, false] {
            var stance = try Self.stance()
            stance.noseLeads = noseLeads
            if !noseLeads { stance.grabPoint.x *= -1 }
            stance.crouch = 1.5
            stance.grab = 1
            let poses = model.snowboardPose(idle, stance: stance)
            let hand = try #require(model.jointPosition(noseLeads ? "LeftHand" : "RightHand", poses))
            let other = try #require(model.jointPosition(noseLeads ? "RightHand" : "LeftHand", poses))
            // The wrist a hand's length from the board, near its end; the other arm up.
            #expect(abs(hand.x + stance.grabPoint.x) < 0.12)
            #expect(hand.y < 0.28)
            #expect(other.y > 1.1)
        }
    }

    @Test func leansBackOnTheHeelsAndForwardOnTheToes() throws {
        let model = try Self.model()
        let idle = model.jointPoses(animation: 0, time: 0.5)
        func hips(_ lean: Float) throws -> Float {
            var stance = try Self.stance()
            stance.crouch = 1
            stance.lean = lean
            stance.bank = lean
            return try #require(model.jointPosition("Hips", model.snowboardPose(idle, stance: stance))).z
        }
        #expect(try hips(0.3) < hips(0) - 0.1)
        #expect(try hips(-0.3) > hips(0) + 0.1)
    }

    @Test func snowFliesFallsAndFades() {
        var spray = SnowSpray()
        let origin = SIMD3<Double>(1000, 2000, 0)
        let throwing = SnowboardMotion.Spray(centre: origin + SIMD3(1, 2, 0), halfLine: SIMD3(0.5, 0, 0), velocity: SIMD3(0, 5, 2), spread: 0.5, rate: 1)
        for _ in 0 ..< 120 { spray.step(1 / 60, sprays: [throwing], origin: origin) }
        #expect(spray.flakes.count > 300)
        #expect(spray.flakes.count <= SnowSpray.most)
        let middle = spray.flakes.map(\.position).reduce(SIMD3<Float>.zero, +) / Float(spray.flakes.count)
        #expect(middle.y > 2.5 && abs(middle.x - 1) < 0.2)
        #expect(spray.flakes.contains { $0.velocity.z < 0 })
        for _ in 0 ..< 90 { spray.step(1 / 60, sprays: [], origin: origin) }
        #expect(spray.flakes.isEmpty)

        var landing = throwing
        landing.rate = 0
        landing.burst = 1
        spray.step(1 / 60, sprays: [landing], origin: origin)
        #expect(spray.flakes.count == Int(SnowSpray.perLanding))
    }
}
