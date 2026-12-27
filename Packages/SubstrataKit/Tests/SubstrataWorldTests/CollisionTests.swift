import Foundation
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

/// Walking into, onto and under objects, as upstream's character capsule does.
@Suite("Collisions")
struct CollisionTests {
    /// A box's twelve triangles, as a mesh would hold them.
    static func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> (positions: [SIMD3<Float>], indices: [UInt32]) {
        let p = (0 ..< 8).map { i in
            SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)
        }
        let faces: [[UInt32]] = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return (p, faces.flatMap { [$0[0], $0[1], $0[2], $0[0], $0[2], $0[3]] })
    }

    static func world(_ boxes: [(SIMD3<Float>, SIMD3<Float>)]) -> CollisionWorld {
        let w = CollisionWorld()
        for (i, b) in boxes.enumerated() {
            let mesh = box(b.0, b.1)
            w.set(UID(UInt64(i + 1)), positions: mesh.positions, indices: mesh.indices, placement: .init(position: .zero))
        }
        return w
    }

    static func run(_ p: inout PlayerMotion, _ world: CollisionWorld, seconds: Double, move: SIMD2<Double> = .zero,
                    jumpAt: Int? = nil, highest: inout Double) {
        let around = PlayerMotion.Surroundings(groundHeight: { _, _ in 0 }, objects: world)
        for frame in 0 ..< Int(seconds * 60) {
            if frame == jumpAt { p.jump() }
            p.step(dt: 1.0 / 60, move: move, run: false, surroundings: around)
            highest = max(highest, p.feet.z)
        }
    }

    static func run(_ p: inout PlayerMotion, _ world: CollisionWorld, seconds: Double, move: SIMD2<Double> = .zero) {
        var ignored = 0.0
        run(&p, world, seconds: seconds, move: move, highest: &ignored)
    }

    static func standing(at x: Double, _ y: Double = 0, z: Double = 0, heading: Double = 0) -> PlayerMotion {
        PlayerMotion(position: SIMD3(x, y, z + PlayerMotion.eyeHeight), heading: heading)
    }

    /// A platform moving along x, as a monorail carriage on its path, carries whoever stands
    /// on it, and they don't slide off.
    @Test func movingPlatformsCarryUs() {
        let w = CollisionWorld()
        let deck = Self.box(SIMD3(-3, -1, 0), SIMD3(3, 1, 1))
        let uid = UID(7)
        var at = SIMD3<Double>(0, 0, 0)
        w.set(uid, positions: deck.positions, indices: deck.indices, placement: .init(position: at))
        var p = Self.standing(at: 0, z: 1)
        let around = PlayerMotion.Surroundings(groundHeight: { _, _ in 0 }, objects: w)
        p.step(dt: 1.0 / 60, move: .zero, run: false, surroundings: around)
        #expect(p.standingOn == uid)
        // Two seconds at 2 m/s, each frame carrying us, as the 3D view does, then stepping.
        for _ in 0 ..< 120 {
            let from = at
            at.x += 2.0 / 60
            w.move(uid, to: .init(position: at))
            if p.standingOn == uid { p.carry({ $0 + (at - from) }, turn: 0) }
            p.step(dt: 1.0 / 60, move: .zero, run: false, surroundings: around)
        }
        #expect(abs(p.position.x - 4) < 0.01)
        #expect(abs(p.feet.z - 1) < 0.01)
        #expect(p.standingOn == uid)
        // Off it, on the terrain, nothing carries us.
        var q = Self.standing(at: 10)
        q.step(dt: 1.0 / 60, move: .zero, run: false, surroundings: around)
        #expect(q.standingOn == nil)
    }

    @Test func wallsStopUs() {
        let w = Self.world([(SIMD3(2, -10, 0), SIMD3(2.2, 10, 3))])
        var p = Self.standing(at: 0)
        Self.run(&p, w, seconds: 2, move: SIMD2(1, 0))
        #expect(p.position.x < 2 - PlayerMotion.radius + 0.01)
        #expect(p.position.x > 2 - PlayerMotion.radius - 0.05)
        #expect(p.onGround)
    }

    @Test func runningDoesNotGoThroughThinWalls() {
        let w = Self.world([(SIMD3(2, -10, 0), SIMD3(2.02, 10, 3))])
        var p = Self.standing(at: 0)
        let around = PlayerMotion.Surroundings(groundHeight: { _, _ in 0 }, objects: w)
        for _ in 0 ..< 60 { p.step(dt: 1.0 / 30, move: SIMD2(1, 0), run: true, surroundings: around) }
        #expect(p.position.x < 2)
    }

    @Test func slidesAlongWalls() {
        let w = Self.world([(SIMD3(2, -10, 0), SIMD3(2.2, 10, 3))])
        var p = Self.standing(at: 1.5)
        // Forwards and to the left: into the wall and along it.
        Self.run(&p, w, seconds: 1, move: SIMD2(1, -1))
        #expect(p.position.x < 2 - PlayerMotion.radius + 0.01)
        #expect(p.position.y > 1.5)
    }

    @Test func walksUpStairs() {
        // Five steps 0.2 m high and 0.3 m deep, from x = 1.
        let steps = (0 ..< 5).map { i -> (SIMD3<Float>, SIMD3<Float>) in
            (SIMD3(1 + 0.3 * Float(i), -2, 0), SIMD3(4, 2, 0.2 * Float(i + 1)))
        }
        var p = Self.standing(at: 0)
        // 1.2 s at 3 m/s, which ends on the top step (it ends at x = 4).
        Self.run(&p, Self.world(steps), seconds: 1.2, move: SIMD2(1, 0))
        #expect(p.position.x > 3 && p.position.x < 4)
        #expect(abs(p.feet.z - 1) < 1e-6)
        #expect(p.onGround)
    }

    @Test func stepsTooHighStopUs() {
        var p = Self.standing(at: 0)
        Self.run(&p, Self.world([(SIMD3(1, -2, 0), SIMD3(3, 2, 0.6))]), seconds: 2, move: SIMD2(1, 0))
        #expect(p.position.x < 1)
        #expect(p.feet.z < 1e-6)
    }

    @Test func walksOffALedgeAndFalls() {
        let w = Self.world([(SIMD3(-2, -2, 0), SIMD3(2, 2, 3))])
        var p = Self.standing(at: 0, z: 3)
        Self.run(&p, w, seconds: 0.1)
        #expect(p.onGround)
        #expect(abs(p.feet.z - 3) < 1e-6)
        Self.run(&p, w, seconds: 3, move: SIMD2(1, 0))
        #expect(p.position.x > 2)
        #expect(p.feet.z < 1e-6)
        #expect(p.onGround)
    }

    @Test func walksUpAGentleRamp() {
        // A 20° ramp rising along x, as two triangles.
        let w = CollisionWorld()
        let rise = Float(tan(20 * Double.pi / 180)) * 10
        w.set(UID(1), positions: [SIMD3(0, -3, 0), SIMD3(10, -3, rise), SIMD3(10, 3, rise), SIMD3(0, 3, 0)],
              indices: [0, 1, 2, 0, 2, 3], placement: .init(position: .zero))
        var p = Self.standing(at: -1)
        Self.run(&p, w, seconds: 3, move: SIMD2(1, 0))
        #expect(p.position.x > 6)
        // Standing on the slope a little uphill of the centre, as a capsule's round end does.
        #expect(abs(p.feet.z - p.position.x * Double(rise) / 10) < 0.1)
        #expect(p.onGround)
    }

    @Test func bumpsItsHeadOnCeilings() {
        let w = Self.world([(SIMD3(-3, -3, 2.2), SIMD3(3, 3, 2.5))])
        var p = Self.standing(at: 0)
        var highest = 0.0
        Self.run(&p, w, seconds: 2, jumpAt: 5, highest: &highest)
        #expect(highest <= 2.2 - PlayerMotion.height + 1e-6)
        #expect(highest > 0.2)
        #expect(p.onGround)
    }

    @Test func placesMeshesAsUpstream() {
        let w = CollisionWorld()
        // Scaled by 2, then a quarter turn about z, then moved to x = 10.
        w.set(UID(1), positions: [SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(1, 0, 1)], indices: [0, 1, 2],
              placement: .init(position: SIMD3(10, 0, 0), axis: SIMD3(0, 0, 1), angle: .pi / 2, scale: SIMD3(repeating: 2)))
        let t = w.triangles(from: SIMD3(-100, -100, -100), to: SIMD3(100, 100, 100))
        #expect(t.count == 1)
        let a = t[0].a
        #expect(abs(a.x - 10) < 1e-6 && abs(a.y - 2) < 1e-6 && abs(a.z) < 1e-6)
        #expect(abs(t[0].c.z - 2) < 1e-6)
        // Far away, nothing.
        #expect(w.triangles(from: SIMD3(50, 50, 50), to: SIMD3(60, 60, 60)).isEmpty)
    }

    @Test func findsTrianglesThroughTheGridAndLetsThemGo() {
        let w = Self.world([(SIMD3(0, 0, 0), SIMD3(1, 1, 1)), (SIMD3(500, 0, 0), SIMD3(501, 1, 1))])
        #expect(w.triangles(from: SIMD3(-1, -1, -1), to: SIMD3(2, 2, 2)).count == 12)
        #expect(w.builtCount == 1)
        // A huge floor goes in the list of big triangles and is still found.
        let floor = Self.box(SIMD3(-1000, -1000, -1), SIMD3(1000, 1000, 0))
        w.set(UID(9), positions: floor.positions, indices: floor.indices, placement: .init(position: .zero))
        #expect(w.triangles(from: SIMD3(300, 300, -0.5), to: SIMD3(301, 301, 0.5)).count >= 2)
        w.forget(farFrom: SIMD3(500, 0, 0))
        #expect(w.builtCount == 1) // Only the floor, which reaches here.
        w.remove(UID(9))
        #expect(w.objectCount == 2)
    }

    @Test func remembersWhatWeTouched() {
        // A wall (UID 1) ahead, and a platform (UID 2) we start on.
        let w = Self.world([(SIMD3(2, -10, 0), SIMD3(2.2, 10, 3)), (SIMD3(-5, -5, -1), SIMD3(5, 5, 0.1))])
        var p = Self.standing(at: 0, z: 0.1)
        Self.run(&p, w, seconds: 0.2)
        #expect(p.touched == [UID(2)])
        Self.run(&p, w, seconds: 2, move: SIMD2(1, 0))
        #expect(p.touched == [UID(1), UID(2)])
    }

    @Test func tapsFindTheNearestObjectSolidOrNot() {
        let w = CollisionWorld()
        let near = Self.box(SIMD3(5, -1, 0), SIMD3(6, 1, 2))
        let far = Self.box(SIMD3(10, -1, 0), SIMD3(11, 1, 2))
        w.set(UID(1), positions: far.positions, indices: far.indices, placement: .init(position: .zero))
        w.set(UID(2), positions: near.positions, indices: near.indices, placement: .init(position: .zero), solid: false)
        let hit = w.raycast(from: SIMD3(0, 0, 1), direction: SIMD3(2, 0, 0))
        #expect(hit?.uid == UID(2))
        #expect(abs((hit?.distance ?? 0) - 5) < 1e-9)
        #expect(w.raycast(from: SIMD3(0, 0, 1), direction: SIMD3(0, 1, 0)).map { $0.uid } == nil)
        #expect(w.raycast(from: SIMD3(0, 0, 1), direction: SIMD3(1, 0, 0), maxDistance: 4).map { $0.uid } == nil)
        // Not solid: not walked into.
        #expect(w.triangles(from: SIMD3(4, -2, -1), to: SIMD3(7, 2, 3)).isEmpty)
        var p = Self.standing(at: 0)
        Self.run(&p, w, seconds: 2.5, move: SIMD2(1, 0))
        #expect(p.position.x > 7 && p.position.x < 10)
    }

    @Test func solidListFollowsChanges() {
        let w = Self.world([(SIMD3(0, 0, 0), SIMD3(1, 1, 1)), (SIMD3(2, 0, 0), SIMD3(3, 1, 1)), (SIMD3(4, 0, 0), SIMD3(5, 1, 1))])
        let all = (SIMD3<Double>(-1, -1, -1), SIMD3<Double>(6, 2, 2))
        #expect(w.triangles(from: all.0, to: all.1).count == 36)
        w.remove(UID(1))
        #expect(Set(w.triangles(from: all.0, to: all.1).compactMap(\.owner)) == [UID(2), UID(3)])
        w.setSolid(UID(3), false)
        #expect(Set(w.triangles(from: all.0, to: all.1).compactMap(\.owner)) == [UID(2)])
        w.setSolid(UID(3), true)
        w.move(UID(2), to: .init(position: SIMD3(100, 0, 0)))
        #expect(Set(w.triangles(from: all.0, to: all.1).compactMap(\.owner)) == [UID(3)])
        #expect(w.triangles(from: SIMD3(101, -1, -1), to: SIMD3(104, 2, 2)).count == 12)
        // Asked again and again over several cells, each triangle comes once.
        for _ in 0 ..< 3 { #expect(w.triangles(from: SIMD3(-10, -10, -10), to: SIMD3(10, 10, 10)).count == 12) }
    }

    @Test func aRegionAnswersAsTheWorldDoes() {
        let w = Self.world([(SIMD3(0, 0, 0), SIMD3(1, 1, 1)), (SIMD3(3, 0, 0), SIMD3(4, 1, 1))])
        let region = CollisionRegion(w, from: SIMD3(-2, -2, -2), to: SIMD3(6, 3, 3))
        let inside = (SIMD3<Double>(-0.5, -0.5, -0.5), SIMD3<Double>(0.5, 0.5, 0.5))
        #expect(region.triangles(from: inside.0, to: inside.1).count == w.triangles(from: inside.0, to: inside.1).count)
        // Reaching outside it, it asks the world.
        #expect(region.triangles(from: SIMD3(-5, -5, -5), to: SIMD3(10, 10, 10)).count == 24)
    }

    @Test func aVehicleNeverLooksAtItself() {
        let w = Self.world([(SIMD3(0, 0, 0), SIMD3(1, 1, 1)), (SIMD3(0, 0, -1), SIMD3(3, 3, 0))])
        let near = (SIMD3<Double>(-1, -1, -2), SIMD3<Double>(2, 2, 2))
        #expect(Set(w.triangles(from: near.0, to: near.1, excluding: UID(1)).compactMap(\.owner)) == [UID(2)])
        // Its triangles aren't even made.
        #expect(w.builtCount == 1)
        let region = CollisionRegion(w, from: near.0, to: near.1, excluding: UID(1))
        #expect(Set(region.triangles.compactMap(\.owner)) == [UID(2)])
        #expect(w.builtCount == 1)
    }

    @Test func floorsBelowARegionComeFromTheWorld() {
        // A deck 9 m down, under a shallow region; then a step 1 m down inside it.
        let w = Self.world([(SIMD3(-5, -5, -10), SIMD3(5, 5, -9))])
        let region = CollisionRegion(w, from: SIMD3(-3, -3, -4), to: SIMD3(3, 3, 3))
        let deep = SnowboardMotion.floor(at: SIMD2(0, 0), below: 0, ground: nil, objects: region, ignoring: UID(99))
        #expect(abs((deep ?? 0) + 9) < 1e-9)
        let step = Self.box(SIMD3(-1, -1, -2), SIMD3(1, 1, -1))
        w.set(UID(2), positions: step.positions, indices: step.indices, placement: .init(position: .zero))
        let near = CollisionRegion(w, from: SIMD3(-3, -3, -4), to: SIMD3(3, 3, 3))
        let top = SnowboardMotion.floor(at: SIMD2(0, 0), below: 0, ground: nil, objects: near, ignoring: UID(99))
        #expect(abs((top ?? 0) + 1) < 1e-9)
        // The region's fine grid finds what the world finds.
        let box = (SIMD3<Double>(-0.7, -0.2, -3), SIMD3<Double>(0.4, 0.9, 0))
        #expect(near.triangles(from: box.0, to: box.1).count == w.triangles(from: box.0, to: box.1).count)
    }
}
