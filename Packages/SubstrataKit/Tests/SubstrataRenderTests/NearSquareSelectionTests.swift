#if canImport(RealityKit)
import Testing
import SubstrataProtocol
@testable import SubstrataRender

/// A square whose chunk has gone for being near has all its objects drawn, not only those
/// within the draw distance: otherwise its far side is left empty.
@Suite("Near square selection")
struct NearSquareSelectionTests {
    static func object(_ uid: UInt64, at p: SIMD3<Double>) -> WorldObject {
        var ob = WorldObject(uid: UID(uid))
        ob.position = p
        ob.boundsMin = .zero
        ob.boundsMax = SIMD3(repeating: 1)
        return ob
    }

    @Test func farSideOfANearSquareIsTaken() {
        // Focus at the origin. Square (1, 0) spans x 128...256; its centre is 192 m away.
        let inRange = Self.object(1, at: SIMD3(150, 10, 0))
        let farSide = Self.object(2, at: SIMD3(250, 10, 0))
        let elsewhere = Self.object(3, at: SIMD3(10, 250, 0)) // square (0, 1), not near
        let objects = [inRange.uid: inRange, farSide.uid: farSide, elsewhere.uid: elsewhere]
        let without = WorldRenderer.candidates(objects, focus: .zero, range: 200, hidden: [], covered: [])
        #expect(Set(without.map(\.uid)) == [inRange.uid])
        let with = WorldRenderer.candidates(objects, focus: .zero, range: 200, hidden: [], covered: [], near: [SIMD3(1, 0, 0)])
        #expect(Set(with.map(\.uid)) == [inRange.uid, farSide.uid])
    }

    @Test func flyingHighStillTakesTheSquareBelow() {
        let below = Self.object(1, at: SIMD3(60, 60, 0))
        let focus = SIMD3<Double>(64, 64, 250) // 250 m up, over square (0, 0)
        let objects = [below.uid: below]
        #expect(WorldRenderer.candidates(objects, focus: focus, range: 200, hidden: [], covered: []).isEmpty)
        #expect(WorldRenderer.candidates(objects, focus: focus, range: 200, hidden: [], covered: [], near: [SIMD3(0, 0, 0)]).count == 1)
    }

    @Test func overTheCapBigFarBuildingsBeatTinyNearerThings() {
        let chair = WorldRenderer.Candidate(uid: UID(1), distance: 60, size: 0.5)
        let building = WorldRenderer.Candidate(uid: UID(2), distance: 180, size: 25)
        let cup = WorldRenderer.Candidate(uid: UID(3), distance: 10, size: 0.1)
        let kept = WorldRenderer.nearest([chair, building, cup], 2)
        #expect(Set(kept.map(\.uid)) == [cup.uid, building.uid])
        // Under the cap nothing is dropped.
        #expect(WorldRenderer.nearest([chair, building, cup], 3).count == 3)
    }

    @Test func nearestSquaresGetTheirObjectsAndTheRestKeepTheirChunk() {
        // Focus in square (0, 0). Squares east at 1, 2 and 3 squares away.
        let focus = SIMD3<Double>(64, 64, 0)
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 600, SIMD3(1, 0, 0): 500, SIMD3(2, 0, 0): 300, SIMD3(3, 0, 0): 10]
        // 150 others first, then 600 + 500 fit in 1,500; 300 does not, and nothing past it is
        // taken, though 10 would fit.
        #expect(WorldRenderer.squaresOverBudget(counts, others: 150, maxObjects: 1500, focus: focus) == [SIMD3(2, 0, 0), SIMD3(3, 0, 0)])
        #expect(WorldRenderer.squaresOverBudget(counts, others: 0, maxObjects: 5000, focus: focus).isEmpty)
    }

    @Test func aSquareAlreadyDrawnInFullStaysSoNearTheEdgeOfTheBudget() {
        let focus = SIMD3<Double>(64, 64, 0)
        // Square (1, 0) is 128 m away and (0, 1) too; (1, 0) is drawn in full now.
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 800, SIMD3(1, 0, 0): 700, SIMD3(0, 1, 0): 700]
        // Without the hysteresis, (0, 1) comes first by its coordinates and fits; (1, 0) doesn't.
        #expect(WorldRenderer.squaresOverBudget(counts, others: 0, maxObjects: 1500, focus: focus) == [SIMD3(1, 0, 0)])
        // Already in full, (1, 0) goes first and stays.
        #expect(WorldRenderer.squaresOverBudget(counts, others: 0, maxObjects: 1500, focus: focus,
                                                full: [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]) == [SIMD3(0, 1, 0)])
        // At 750 it no longer fits the budget. Not in full yet, it keeps its chunk: its edge
        // is 64 m off, past the always-full reach.
        let bigger = counts.merging([SIMD3(1, 0, 0): 750]) { $1 }
        #expect(WorldRenderer.squaresOverBudget(bigger, others: 0, maxObjects: 1500, focus: focus).contains(SIMD3(1, 0, 0)))
        // Already in full, it stays until its edge is `alwaysFullHysteresis` further off still,
        // so a thousand objects aren't swapped for a chunk and back at the limit.
        #expect(!WorldRenderer.squaresOverBudget(bigger, others: 0, maxObjects: 1500, focus: focus,
                                                 full: [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]).contains(SIMD3(1, 0, 0)))
        let further = SIMD3<Double>(30, 64, 0)   // 98 m from (1, 0)'s edge
        #expect(WorldRenderer.squaresOverBudget(bigger, others: 0, maxObjects: 1500, focus: further,
                                                full: [SIMD3(0, 0, 0), SIMD3(1, 0, 0)]).contains(SIMD3(1, 0, 0)))
    }

    @Test func squaresWithinSixtyMetresAreInFullHoweverBusy() {
        // On the plaza, 40 m from the corner where four busy squares meet: all four in full.
        let focus = SIMD3<Double>(28, 28, 0)
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 1000, SIMD3(-1, 0, 0): 1000,
                                            SIMD3(0, -1, 0): 1000, SIMD3(-1, -1, 0): 1000]
        let budget = WorldRenderer.squareBudget(counts, others: 0, maxObjects: 1500, focus: focus)
        #expect(budget.over.isEmpty)
        #expect(budget.extra == 2500)
    }

    @Test func parksAreNeverStoodInForAndAreDrawnFurtherOut() {
        var park = Self.object(1, at: SIMD3(150, 10, 0))
        park.content = "biome: park"
        var farPark = Self.object(2, at: SIMD3(1400, 10, 0))
        farPark.content = "biome: park"
        let house = Self.object(3, at: SIMD3(150, 20, 0))
        let objects = [park.uid: park, farPark.uid: farPark, house.uid: house]
        // Square (1, 0) drawn as a chunk: the house goes, the park stays; the far park too.
        let chosen = WorldRenderer.candidates(objects, focus: .zero, range: 200, hidden: [], covered: [SIMD3(1, 0, 0)])
        #expect(Set(chosen.map(\.uid)) == [park.uid, farPark.uid])
    }

    @Test func theSquareUnderTheCameraIsAlwaysInFull() {
        let focus = SIMD3<Double>(64, 64, 0)
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 1400, SIMD3(1, 0, 0): 100]
        // 200 others leave 1,300: the home square doesn't fit, but is taken all the same.
        #expect(WorldRenderer.squaresOverBudget(counts, others: 200, maxObjects: 1500, focus: focus) == [SIMD3(1, 0, 0)])
    }

    @Test func aSquareRightBesideTheCameraIsAlwaysInFull() {
        // 8 m from square (1, 0); (0, 1) is 64 m off.
        let focus = SIMD3<Double>(120, 64, 0)
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 1000, SIMD3(1, 0, 0): 900, SIMD3(0, 1, 0): 50]
        let budget = WorldRenderer.squareBudget(counts, others: 0, maxObjects: 1500, focus: focus)
        // Both squares by the camera are taken, 400 past the budget, and the cap grows by that.
        #expect(budget.over == [SIMD3(0, 1, 0)])
        #expect(budget.extra == 400)
        #expect(WorldRenderer.edgeDistance(SIMD3(1, 0, 0), to: focus) == 8)
        #expect(WorldRenderer.edgeDistance(SIMD3(0, 0, 0), to: focus) == 0)
    }

    @Test func theSquaresBesideTheCameraTakeWhatTheyNeed() {
        // At a corner where four busy squares meet, all four are drawn in full, and the cap
        // grows by all they need: cutting objects from them, chunk gone, would leave holes.
        let counts: [SIMD3<Int32>: Int] = [SIMD3(0, 0, 0): 1000, SIMD3(-1, 0, 0): 1000,
                                            SIMD3(0, -1, 0): 1000, SIMD3(-1, -1, 0): 1000, SIMD3(1, 0, 0): 10]
        let budget = WorldRenderer.squareBudget(counts, others: 0, maxObjects: 1500, focus: SIMD3(1, 1, 0))
        #expect(budget.over == [SIMD3(1, 0, 0)])
        #expect(budget.extra == 2500)
    }

    @Test func aBusySquareDropsItsChunkBeforeItsLastFarObjectsLoad() {
        // Everything in: ready.
        #expect(WorldRenderer.squareIsReady(waiting: [], total: 1000))
        // Anything near the camera still loading: not ready, however few.
        #expect(!WorldRenderer.squareIsReady(waiting: [20], total: 1000))
        // 100 of 1,000 still loading, all past 60 m: ready; they show as they come.
        #expect(WorldRenderer.squareIsReady(waiting: Array(repeating: 90, count: 100), total: 1000))
        // But not while most of the square is still to come.
        #expect(!WorldRenderer.squareIsReady(waiting: Array(repeating: 90, count: 400), total: 1000))
    }

    @Test func aKeptSquareCountsItsObjectsButOffersNone() {
        let a = Self.object(1, at: SIMD3(150, 10, 0))
        let b = Self.object(2, at: SIMD3(250, 10, 0))
        let objects = [a.uid: a, b.uid: b]
        let square = SIMD3<Int32>(1, 0, 0)
        let choice = WorldRenderer.choose(objects, focus: .zero, range: 200, hidden: [], covered: [square], near: [square])
        #expect(choice.candidates.isEmpty)
        #expect(choice.squareCounts[square] == 2)
        #expect(choice.others == 0)
    }
}
#endif
