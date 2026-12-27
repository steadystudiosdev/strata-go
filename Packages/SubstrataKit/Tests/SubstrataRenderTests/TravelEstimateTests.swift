import Testing
@testable import SubstrataRender

/// Downloads ahead of the way the camera is travelling go first: where it is heading.
@Suite("Travel estimate")
struct TravelEstimateTests {
    @Test func standingStillLooksNowhereElse() {
        var travel = TravelEstimate()
        let start = ContinuousClock().now
        let p = SIMD3<Double>(10, 20, 3)
        #expect(travel.ahead(of: p, at: start) == p)
        #expect(travel.ahead(of: p, at: start + .seconds(1)) == p)
    }

    @Test func movingLooksAheadAlongTheWay() {
        var travel = TravelEstimate()
        let start = ContinuousClock().now
        _ = travel.ahead(of: .zero, at: start)
        // 20 m/s east, sampled every 100 ms: the estimate settles on that speed.
        var ahead = SIMD3<Double>.zero
        for i in 1...20 {
            ahead = travel.ahead(of: SIMD3(Double(i) * 2, 0, 0), at: start + .milliseconds(100 * i))
        }
        // At 40 m, looking 2.5 s ahead at 20 m/s: about 90 m.
        #expect(abs(ahead.x - 90) < 1)
        #expect(ahead.y == 0)
    }

    @Test func farAheadIsCappedAndJumpsAreNotTravel() {
        var travel = TravelEstimate()
        let start = ContinuousClock().now
        _ = travel.ahead(of: .zero, at: start)
        // 300 m/s for a second (half of it after smoothing): 375 m ahead, capped at 250.
        let capped = travel.ahead(of: SIMD3(300, 0, 0), at: start + .seconds(1))
        #expect(abs(capped.x - 550) < 0.001)
        // A teleport of 5 km in a tenth of a second.
        var jumped = TravelEstimate()
        _ = jumped.ahead(of: .zero, at: start)
        let after = jumped.ahead(of: SIMD3(5000, 0, 0), at: start + .milliseconds(100))
        #expect(after == SIMD3(5000, 0, 0))
    }
}
