import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataRender

@Suite("Avatars")
struct AvatarRendererTests {
    @Test func motionEasesTowardsTheTarget() {
        var m = AvatarMotion(position: .zero, heading: 0)
        m.setTarget(position: SIMD3(1, 0, 0), heading: 1)
        m.step(1.0 / 60)
        #expect(m.position.x > 0 && m.position.x < 0.5)
        for _ in 0..<60 { m.step(1.0 / 60) }
        #expect(abs(m.position.x - 1) < 1e-3)
        #expect(abs(m.heading - 1) < 1e-3)
    }

    @Test func motionTurnsTheShortWayRound() {
        var m = AvatarMotion(position: .zero, heading: 3)
        m.setTarget(position: .zero, heading: -3)
        m.step(1.0 / 60)
        // From 3 to -3 is 0.28 rad through π, not 6 rad back through 0.
        #expect(m.heading > 3)
        #expect(abs(AvatarMotion.angleBetween(3, -3) - (2 * .pi - 6)) < 1e-5)
    }

    @Test func farMovesJump() {
        var m = AvatarMotion(position: .zero, heading: 0)
        m.setTarget(position: SIMD3(500, 0, 0), heading: 2)
        #expect(m.position == SIMD3(500, 0, 0))
        #expect(m.heading == 2)
    }

    @Test func nameColoursAreSteadyAndInRange() {
        #expect(NameColour.rgb(for: "steady") == NameColour.rgb(for: "steady"))
        #expect(NameColour.rgb(for: "steady") != NameColour.rgb(for: "alice"))
        for name in ["", "a", "Zoë", "Anonymous"] {
            let c = NameColour.rgb(for: name)
            #expect(c.min() >= 0 && c.max() <= 1)
        }
    }

    #if canImport(RealityKit)
    @Test func farAvatarsStayFarUntilWellInside() {
        #expect(!AvatarRenderer.isFar(distance: 100, was: false))
        #expect(!AvatarRenderer.isFar(distance: 140, was: false))
        #expect(AvatarRenderer.isFar(distance: 160, was: false))
        // Between the two distances it stays as it was, so it doesn't flip at the edge.
        #expect(AvatarRenderer.isFar(distance: 140, was: true))
        #expect(!AvatarRenderer.isFar(distance: 110, was: true))
    }

    @MainActor
    @Test func aRendererWithNobodyHoldsNothing() {
        let renderer = AvatarRenderer(origin: .zero)
        renderer.own = UID(7)
        renderer.update([UID(1): Avatar(uid: UID(1), name: "alice", position: SIMD3(0, 0, 2))])
        renderer.animate(deltaTime: 2, viewer: SIMD3(1000, 0, 0))
        renderer.update([:])
        renderer.removeAll()
        #expect(renderer.memoryUse.textures == 0)
        #expect(renderer.memoryUse.textureBytes == 0)
        #expect(renderer.count == 0)
    }

    @MainActor
    @Test func figuresStandOnTheirFeetAndLeave() throws {
        let renderer = AvatarRenderer(origin: SIMD3(100, 200, 0))
        // Eyes at z 1.67 + 5: feet at z 5. Substrata (x, y, z) is scene (x, z, -y).
        renderer.update([UID(1): Avatar(uid: UID(1), name: "alice", position: SIMD3(110, 230, 5 + AvatarRenderer.eyeHeight))])
        #expect(renderer.count == 1)
        let p = try #require(renderer.scenePosition(of: UID(1)))
        #expect(simd_distance(p, SIMD3(10, 5, -30)) < 1e-4)

        renderer.update([:])
        #expect(renderer.count == 0)
        #expect(renderer.root.children.isEmpty)
    }
    #endif
}
