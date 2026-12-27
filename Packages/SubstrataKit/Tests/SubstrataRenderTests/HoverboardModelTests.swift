import Foundation
import simd
import Testing
import SubstrataAssets
import SubstrataProtocol
@testable import SubstrataWorld
@testable import SubstrataRender

/// The app's own hoverboard model (Tools/Hoverboard/make_hoverboard.py).
@Suite("Hoverboard model")
struct HoverboardModelTests {
    @Test func isNamedFromItsBytes() throws {
        let bytes = try #require(SummonedVehicle.hoverboardModelFile)
        #expect(ResourceNaming.url(name: "hoverboard.bmesh", extension: "bmesh", bytes: bytes) == SummonedVehicle.hoverboardModelURL)
    }

    @Test func decodesWithOneBatchPerMaterial() throws {
        let mesh = try BatchedMesh.decode(try #require(SummonedVehicle.hoverboardModelFile))
        #expect(mesh.batches.map(\.materialIndex) == [0, 1, 2, 3])
        #expect(SummonedVehicle.hoverboard.materials.count == 4)
        // The glow (material 2) glows.
        #expect(SummonedVehicle.hoverboard.materials[2].emissionLuminousFluxOrLuminance > 0)
        #expect(mesh.vertexCount > 100)
        #expect(mesh.normals() != nil)
        let bounds = SummonedVehicle.hoverboardBounds
        #expect(simd_distance(mesh.aabbMin, bounds.min) < 1e-4)
        #expect(simd_distance(mesh.aabbMax, bounds.max) < 1e-4)
        // The deck's top faces up (model +y): its middle row, away from the rim.
        let positions = mesh.positions()
        let normals = try #require(mesh.normals())
        let middle = positions.indices.filter { abs(positions[$0].x) < 0.3 && abs(positions[$0].z) < 1e-4 && positions[$0].y > 0.01 }
        #expect(!middle.isEmpty)
        for i in middle { #expect(normals[i].y > 0.9) }
    }
}

/// The hoverboard rider's kick-push, step by step as a skater pushes.
@Suite("Board stance")
struct BoardStanceTests {
    @Test func kickTurnsPushesAndComesBackSideOn() {
        let start = BoardStance.kick(0, groundBelow: 0.22)
        #expect(start.turn == 0)
        #expect(start.back.up == 0)
        // Mid-push: turned to the nose, the back foot on the ground beside the board.
        let push = BoardStance.kick(0.4, groundBelow: 0.22)
        #expect(push.turn > 0.9)
        #expect(push.contact > 0.9)
        #expect(abs(push.back.up + 0.22) < 1e-5)
        #expect(push.back.out > 0.15)
        // Back on the tail, rising side on with the arms out.
        let rise = BoardStance.kick(0.85, groundBelow: 0.22)
        #expect(rise.back.up == 0 && rise.back.out == 0)
        #expect(rise.arms > 0.5)
        #expect(rise.turn < 0.5)
        // Each push ends where the next begins.
        let end = BoardStance.kick(0.9999, groundBelow: 0.22)
        #expect(abs(end.back.along - start.back.along) < 1e-3)
    }

    /// The back foot moves smoothly: no jumps between frames, round the end of one push into
    /// the next too.
    @Test func kickIsSmooth() {
        var last = BoardStance.kick(0, groundBelow: 0.22)
        for i in 1 ... 400 {
            let k = BoardStance.kick(Double(i) / 200, groundBelow: 0.22)
            let step = simd_length(SIMD3(k.back.along - last.back.along, k.back.out - last.back.out, k.back.up - last.back.up))
            #expect(step < 0.04)
            last = k
        }
    }
}
