import Testing
import SubstrataProtocol
@testable import SubstrataWorld

@Suite("World state")
struct WorldStateTests {
    private func object(_ uid: UInt64, at p: SIMD3<Double> = .zero) -> WorldObject {
        var ob = WorldObject(uid: UID(uid))
        ob.position = p
        return ob
    }

    private func parcel(_ id: UInt32, x: Double = 0) -> Parcel {
        var p = Parcel(id: ParcelID(id))
        p.vertices = [SIMD2(x, 0), SIMD2(x + 10, 0), SIMD2(x + 10, 10), SIMD2(x, 10)]
        return p
    }

    @Test func theContentRevisionMovesOnlyWhenObjectsChange() {
        var world = WorldState()
        let start = world.contentRevision
        world.apply(.objectInitialSend(object(1, at: SIMD3(1, 2, 3))))
        let afterObject = world.contentRevision
        #expect(afterObject != start)
        // Parcels aren't something the 3D view's object pass looks at.
        world.apply(.parcelCreated(parcel(1)))
        #expect(world.contentRevision == afterObject)
        world.apply(.objectDestroyed(UID(1)))
        #expect(world.contentRevision != afterObject)
    }

    @Test func initialSendAddsButDoesNotReplace() {
        var world = WorldState()
        let result1 = world.apply(.objectInitialSend(object(1, at: SIMD3(1, 2, 3))))
        #expect(result1 == .objects)
        // Sent again after the object moved: the moved copy stays.
        world.apply(.objectTransformUpdate(ObjectTransformUpdate(uid: UID(1), position: SIMD3(5, 5, 5), axis: SIMD3(0, 0, 1), angle: 0, scale: SIMD3(repeating: 1))))
        let result2 = world.apply(.objectInitialSend(object(1, at: SIMD3(1, 2, 3))))
        #expect(result2 == [])
        #expect(world.objects[UID(1)]?.position == SIMD3(5, 5, 5))
    }

    @Test func fullUpdateOnlyReplacesKnownObjects() {
        var world = WorldState()
        let result3 = world.apply(.objectFullUpdate(object(1)))
        #expect(result3 == [])
        #expect(world.objects.isEmpty)
        world.apply(.objectCreated(object(1)))
        var changed = object(1)
        changed.modelURL = "new.bmesh"
        let result4 = world.apply(.objectFullUpdate(changed))
        #expect(result4 == .objects)
        #expect(world.objects[UID(1)]?.modelURL == "new.bmesh")
    }

    @Test func destroyRemoves() {
        var world = WorldState()
        world.apply(.objectCreated(object(1)))
        let result5 = world.apply(.objectDestroyed(UID(1)))
        #expect(result5 == .objects)
        let result6 = world.apply(.objectDestroyed(UID(1)))
        #expect(result6 == [])
        #expect(world.objects.isEmpty)
    }

    @Test func ownTransformUpdatesAreIgnored() {
        var world = WorldState(ownAvatarUID: UID(9))
        world.apply(.objectCreated(object(1)))
        let mine = ObjectTransformUpdate(uid: UID(1), position: SIMD3(5, 5, 5), axis: SIMD3(0, 0, 1), angle: 0, scale: SIMD3(repeating: 1), senderAvatarUID: 9)
        let result7 = world.apply(.objectTransformUpdate(mine))
        #expect(result7 == [])
        var theirs = mine
        theirs.senderAvatarUID = 10
        let result8 = world.apply(.objectTransformUpdate(theirs))
        #expect(result8 == .objects)
        #expect(world.objects[UID(1)]?.position == SIMD3(5, 5, 5))
    }

    @Test func parcels() {
        var world = WorldState()
        let result9 = world.apply(.parcelList([parcel(1), parcel(2, x: 20)]))
        #expect(result9 == .parcels)
        #expect(world.parcels.count == 2)
        let result10 = world.apply(.parcelFullUpdate(parcel(3)))
        #expect(result10 == [])
        var renamed = parcel(1)
        renamed.title = "Home"
        world.apply(.parcelFullUpdate(renamed))
        #expect(world.parcel(at: SIMD2(5, 5))?.title == "Home")
        #expect(world.parcel(at: SIMD2(15, 5)) == nil)
        world.apply(.parcelDestroyed(ParcelID(2)))
        #expect(world.parcels.keys.sorted { $0.value < $1.value } == [ParcelID(1)])
        #expect(world.parcelBounds?.min == SIMD2(0, 0))
        #expect(world.parcelBounds?.max == SIMD2(10, 10))
    }

    @Test func keepsTheLatestChunkForEachSquare() {
        var world = WorldState()
        let first = LODChunk(coords: SIMD3(1, 2, 0), meshURL: "chunk_128_1_2_1.bmesh")
        #expect(world.apply(.lodChunk(first)) == .lodChunks)
        #expect(world.apply(.lodChunk(first)) == [])
        var rebuilt = first
        rebuilt.meshURL = "chunk_128_1_2_2.bmesh"
        #expect(world.apply(.lodChunk(rebuilt)) == .lodChunks)
        world.apply(.lodChunk(LODChunk(coords: SIMD3(-1, 0, 0))))
        #expect(world.lodChunks.count == 2)
        #expect(world.lodChunks[SIMD3(1, 2, 0)]?.meshURL == "chunk_128_1_2_2.bmesh")
    }

    @Test func otherMessagesChangeNothing() {
        var world = WorldState()
        let result11 = world.apply(.pong)
        #expect(result11 == [])
        #expect(world.parcelBounds == nil)
    }
}

@Suite("Object query planner")
struct ObjectQueryPlannerTests {
    @Test func startAsksForTheWholeBoxOfCells() {
        var planner = ObjectQueryPlanner(loadDistance: 300)
        // Camera at (10, 10, 2): cells from floor(-290/200) = -2 to floor(310/200) = 1 on x and y,
        // and -2 to 1 on z (floor(-298/200) = -2, floor(302/200) = 1).
        let message = planner.start(at: SIMD3(10, 10, 2))
        #expect(message == .queryObjectsInAABB(cameraPosition: SIMD3(10, 10, 2), lower: SIMD3(repeating: -400), upper: SIMD3(repeating: 400)))
        #expect(planner.queriedCellCount == 4 * 4 * 4)
    }

    @Test func aLongLoadDistanceAsksForTheNearColumnsFirst() {
        var planner = ObjectQueryPlanner(loadDistance: 5000)
        // Cubes -25...25 each way; columns of 3 are -9...8. Near (500 m) is cubes -2...3,
        // columns -1...1, so cubes -3...5: -600 to 1200 m.
        let first = planner.start(at: SIMD3(100, 100, 2))
        #expect(first == .queryObjectsInAABB(cameraPosition: SIMD3(100, 100, 2),
                                             lower: SIMD3(-600, -600, -5000), upper: SIMD3(1200, 1200, 5200)))
        #expect(planner.queriedCellCount == 51 * 51 * 51)
        #expect(planner.pendingColumnCount == 18 * 18 - 9)
        // Nothing in range is asked for again by moving.
        #expect(planner.move(to: SIMD3(150, 100, 2)) == nil)

        // The rest come nearest to wherever the camera is now: here, far to the east.
        let there = SIMD3<Double>(4000, 100, 2)
        let next = planner.next(2, near: there)
        #expect(next.count == 2)
        guard case let .queryObjectsInAABB(_, lower, upper)? = next.first else {
            Issue.record("expected a box")
            return
        }
        // The column holding x = 4000: cubes 18...20, 3600 to 4200 m, and y cubes 0...2.
        #expect(lower == SIMD3(3600, 0, -5000) && upper == SIMD3(4200, 600, 5200))
        #expect(planner.pendingColumnCount == 18 * 18 - 11)

        // Every column is handed out once, and none overlaps the first box.
        var boxes = next
        while planner.pendingColumnCount > 0 { boxes += planner.next(50, near: there) }
        #expect(boxes.count == 18 * 18 - 9)
        var area: Float = 0
        for case let .queryObjectsInAABB(_, lower, upper) in boxes {
            area += (upper.x - lower.x) * (upper.y - lower.y)
            let inside = lower.x < 1200 && upper.x > -600 && lower.y < 1200 && upper.y > -600
            #expect(!inside)
        }
        #expect(area == 10200 * 10200 - 1800 * 1800)
        #expect(planner.next(5, near: there).isEmpty)
    }

    /// The app's own distance: the first box is no bigger across the ground than when it loaded
    /// only 500 m, and the parks all over the middle 2 km follow.
    @Test func theFirstQueryStaysSmallAndTheRestReachesEveryPark() {
        var planner = ObjectQueryPlanner(loadDistance: 1500)
        let spawn = SIMD3<Double>(0, 0, 2)
        guard case let .queryObjectsInAABB(_, lower, upper) = planner.start(at: spawn) else {
            Issue.record("expected a box")
            return
        }
        #expect(lower.x == -600 && lower.y == -600 && upper.x == 600 && upper.y == 600)
        var boxes: [(SIMD3<Float>, SIMD3<Float>)] = [(lower, upper)]
        while planner.pendingColumnCount > 0 {
            for case let .queryObjectsInAABB(_, lo, hi) in planner.next(2, near: spawn) { boxes.append((lo, hi)) }
        }
        for x in stride(from: Float(-1000), through: 1000, by: 100) {
            for y in stride(from: Float(-1000), through: 1000, by: 100) {
                let asked = boxes.contains { $0.0.x <= x && x < $0.1.x && $0.0.y <= y && y < $0.1.y }
                #expect(asked, "nothing asked for at \(x), \(y)")
            }
        }
    }

    @Test func smallMovesAskForNothing() {
        var planner = ObjectQueryPlanner(loadDistance: 300)
        _ = planner.start(at: SIMD3(10, 10, 2))
        let result12 = planner.move(to: SIMD3(10.5, 10, 2))
        #expect(result12 == nil)
        let result13 = planner.move(to: SIMD3(50, 10, 2))
        #expect(result13 == nil) // Same cells in range.
    }

    @Test func movingAsksForNewCellsOnceNearestFirst() {
        var planner = ObjectQueryPlanner(loadDistance: 300)
        _ = planner.start(at: SIMD3(10, 10, 2))
        // Moving to x = 150: range on x becomes floor(-150/200) = -1 to floor(450/200) = 2, so column x = 2 is new.
        guard case let .queryObjects(camera, cells)? = planner.move(to: SIMD3(150, 10, 2)) else {
            Issue.record("expected a query")
            return
        }
        #expect(camera == SIMD3(150, 10, 2))
        #expect(cells.count == 16)
        #expect(cells.allSatisfy { $0.x == 2 })
        #expect(cells.first == SIMD3(2, 0, 0))
        // Going back and forth asks for nothing more.
        let result14 = planner.move(to: SIMD3(10, 10, 2))
        #expect(result14 == nil)
        let result15 = planner.move(to: SIMD3(150, 10, 2))
        #expect(result15 == nil)
    }

    @Test func cellContainingNegativePointsRoundsDown() {
        let planner = ObjectQueryPlanner(loadDistance: 100)
        #expect(planner.cell(containing: SIMD3(-0.5, 199.9, 200)) == SIMD3(-1, 0, 1))
    }
}

@Suite("Parcel access")
struct ParcelAccessTests {
    @Test func ownersAdminsWritersAndEveryoneElse() {
        var p = Parcel(id: ParcelID(1))
        p.ownerID = UserID(7)
        p.adminIDs = [UserID(8)]
        p.writerIDs = [UserID(9)]
        #expect(p.access(for: UserID(7)) == .owner)
        #expect(p.access(for: UserID(8)) == .build)
        #expect(p.access(for: UserID(9)) == .build)
        #expect(p.access(for: UserID(10)) == .visitor)
        #expect(p.access(for: .invalid) == .visitor)

        p.allWriteable = true
        #expect(p.access(for: UserID(10)) == .build)
        #expect(p.access(for: .invalid) == .visitor)
    }

    // MARK: Avatars

    @Test func avatarsArriveMoveAndLeave() {
        var world = WorldState(ownAvatarUID: UID(1))
        #expect(world.apply(.avatarIsHere(Avatar(uid: UID(2), name: "bob"))) == .avatars)
        #expect(world.apply(.avatarCreated(Avatar(uid: UID(3), name: "Alice", position: SIMD3(100, 0, 0)))) == .avatars)
        #expect(world.apply(.avatarCreated(Avatar(uid: UID(1), name: "me"))) == .avatars)
        // Sent again: the copy we have stays.
        #expect(world.apply(.avatarCreated(Avatar(uid: UID(2), name: "stale"))) == [])
        #expect(world.avatars[UID(2)]?.name == "bob")

        #expect(world.otherAvatars().map(\.name) == ["Alice", "bob"])

        let move = AvatarTransformUpdate(avatarUID: UID(2), position: SIMD3(200, 0, 0), rotation: SIMD3(0, 0, 1), animStateAndInputFlags: 3)
        #expect(world.apply(.avatarTransformUpdate(move)) == .avatarTransforms)
        #expect(world.avatars[UID(2)]?.position == SIMD3(200, 0, 0))
        #expect(world.avatarAnimStates[UID(2)] == 3)
        #expect(world.otherAvatars(nearestTo: .zero).map(\.name) == ["Alice", "bob"])

        var renamed = Avatar(uid: UID(2), name: "Bob")
        renamed.position = SIMD3(200, 0, 0)
        #expect(world.apply(.avatarFullUpdate(renamed)) == .avatars)
        #expect(world.avatars[UID(2)]?.name == "Bob")
        // A full update for someone we don't know is ignored, as upstream does.
        #expect(world.apply(.avatarFullUpdate(Avatar(uid: UID(9)))) == [])

        #expect(world.apply(.avatarDestroyed(UID(2))) == .avatars)
        #expect(world.avatars[UID(2)] == nil)
        #expect(world.avatarAnimStates[UID(2)] == nil)
        #expect(world.apply(.avatarDestroyed(UID(2))) == [])
    }

    @Test func transformForUnknownAvatarIsIgnored() {
        var world = WorldState()
        let move = AvatarTransformUpdate(avatarUID: UID(5), position: .zero, rotation: .zero, animStateAndInputFlags: 0)
        #expect(world.apply(.avatarTransformUpdate(move)) == [])
        #expect(world.avatars.isEmpty)
    }

    @Test func gesturesFollowPerformAndStop() {
        var world = WorldState()
        let wave = AvatarGesture(name: "Waving 1", flags: AvatarGesture.loop, startGlobalTime: 10)
        // Not for an avatar we know.
        #expect(world.apply(.avatarPerformGesture(UID(2), wave)) == [])
        world.apply(.avatarIsHere(Avatar(uid: UID(2), name: "bob")))
        #expect(world.apply(.avatarPerformGesture(UID(2), wave)) == .avatars)
        #expect(world.avatarGestures[UID(2)] == wave)
        // The same again changes nothing (the server echoes our own).
        #expect(world.apply(.avatarPerformGesture(UID(2), wave)) == [])
        #expect(world.apply(.avatarStopGesture(UID(2))) == .avatars)
        #expect(world.avatarGestures.isEmpty)
        world.apply(.avatarPerformGesture(UID(2), wave))
        world.apply(.avatarDestroyed(UID(2)))
        #expect(world.avatarGestures.isEmpty)
    }
}
