import Foundation
import simd
import Testing
@testable import SubstrataProtocol
@testable import SubstrataWorld

/// Summoning vehicles as desktop does: upstream's bundled scripts and materials, placed in
/// front of us, and the one we summoned before brought back rather than made again.
@Suite("Summoned vehicles")
struct SummonedVehicleTests {
    @Test(arguments: SummonedVehicle.allCases)
    func eachHasItsScriptAndMaterials(_ vehicle: SummonedVehicle) throws {
        let script = try #require(VehicleScript(script: vehicle.script))
        let expected: VehicleScript.Kind = switch vehicle {
        case .car: .car
        case .bike: .bike
        case .hoverCar: .hoverCar
        case .boat, .jetSki: .boat
        case .snowboard, .hoverboard: .snowboard
        }
        #expect(script.kind == expected)
        #expect(!vehicle.materials.isEmpty)
        let ob = vehicle.newObject(eyes: SIMD3(10, 20, 31.67), heading: 0)
        // Collidable, dynamic and summoned, which the server needs to let anyone make it.
        #expect(ob.flags & 1 != 0 && ob.isDynamic && ob.flags & (1 << 4) != 0)
        #expect(ob.modelURL == vehicle.modelURL)
        #expect(ob.script == vehicle.script)
        #expect(ob.uid == UID(0))
        #expect(ob.maxModelLODLevel == 2)
        // In front of us (looking along +x), on the ground.
        #expect(ob.position.x > 11.5 && abs(ob.position.y - 20) < 1e-9)
        #expect(ob.position.z > 29.9 && ob.position.z < 31.1)
    }

    @Test func readsUpstreamsMaterials() throws {
        let m = try #require(SummonedVehicle.jetSki.materials.first)
        #expect(m.colour == SIMD3(1, 1, 1))
        #expect(m.colourTextureURL == "jetski_low_lambert1_BaseColor_png_1351070408415712052.png")
        #expect(m.emission == SIMD3(repeating: 0.85))
        #expect(m.roughness == ScalarValue(1, textureURL: "metallic_roughness_png_14447245024160102495.png"))
        #expect(m.metallicFraction == ScalarValue(1))
        #expect(m.textureMatrix == SIMD4(1, 0, 0, 1))
        #expect(m.flags == 2)
    }

    /// Placed side on, as upstream: the model turned upright by its script, then to our
    /// heading, so it points along +y when we look along +x.
    @Test func facesAsUpstreamPlacesIt() throws {
        let car = SummonedVehicle.car
        let t = car.transform(eyes: .zero, heading: 0)
        let q = simd_quatd(angle: Double(t.angle), axis: SIMD3<Double>(t.axis))
        let script = try #require(VehicleScript(script: car.script))
        let forwards = q.act(script.modelToYForwards.inverse.act(SIMD3(0, 1, 0)))
        #expect(simd_distance(forwards, SIMD3(0, 1, 0)) < 1e-5)
        let up = q.act(script.modelToYForwards.inverse.act(SIMD3(0, 0, 1)))
        #expect(simd_distance(up, SIMD3(0, 0, 1)) < 1e-5)
    }

    @Test func findsTheOneWeSummonedBefore() {
        let me = UserID(5)
        var car = SummonedVehicle.car.newObject(eyes: .zero, heading: 0)
        car.creatorID = me
        #expect(SummonedVehicle.car.isSummoned(car, by: me))
        #expect(!SummonedVehicle.car.isSummoned(car, by: UserID(6)))
        #expect(!SummonedVehicle.bike.isSummoned(car, by: me))
        // A boat and a jet ski share a script type: told apart by model.
        var jetSki = SummonedVehicle.jetSki.newObject(eyes: .zero, heading: 0)
        jetSki.creatorID = me
        #expect(SummonedVehicle.jetSki.isSummoned(jetSki, by: me))
        #expect(!SummonedVehicle.boat.isSummoned(jetSki, by: me))
    }

    /// A summon jumps the vehicle there and forgets how it was moving; our own summon coming
    /// back from the server changes nothing.
    @Test func summonsMoveTheVehicle() {
        var world = WorldState()
        world.ownAvatarUID = UID(1)
        var ob = WorldObject(uid: UID(9))
        ob.flags = 1 << 3
        world.apply(.objectCreated(ob))
        world.apply(.objectPhysicsTransformUpdate(ObjectPhysicsTransform(
            uid: UID(9), position: SIMD3(5, 5, 0), rotation: SIMD4(0, 0, 0, 1), senderAvatarUID: 2, clientTime: 1)))
        #expect(world.objectMotion[UID(9)] != nil)
        let ours = world.apply(.summonObject(UID(9), position: SIMD3(1, 2, 3), axis: SIMD3(0, 0, 1), angle: 1, senderAvatarUID: 1))
        #expect(ours == [])
        let theirs = world.apply(.summonObject(UID(9), position: SIMD3(1, 2, 3), axis: SIMD3(0, 0, 1), angle: 1, senderAvatarUID: 2))
        #expect(theirs.contains(.objects))
        #expect(world.objects[UID(9)]?.position == SIMD3(1, 2, 3))
        #expect(world.objectMotion[UID(9)] == nil)
    }
}
