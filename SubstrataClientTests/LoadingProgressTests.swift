import XCTest
@testable import SubstrataClient

final class LoadingProgressTests: XCTestCase {
    private func progress(connected: Bool = true, received: Bool = true, objects: Int = 100, shown: Int = 50,
                          loading: Int = 0, quietFor: Double = 10, elapsed: Double = 5) -> LoadingProgress {
        LoadingProgress(connected: connected, objectsReceived: received, objects: objects, shown: shown,
                        loading: loading, quietFor: quietFor, elapsed: elapsed)
    }

    func testStepsInOrder() {
        XCTAssertEqual(progress(connected: false).step, .connecting)
        XCTAssertEqual(progress(received: false, objects: 30).step, .receiving(objects: 30))
        XCTAssertEqual(progress(shown: 40, loading: 10).step, .loading(done: 40, left: 10))
        XCTAssertEqual(progress().step, .ready)
    }

    func testWaitsForLoadingToSettle() {
        XCTAssertFalse(progress(loading: 0, quietFor: 0.5).isReady)
        XCTAssertTrue(progress(loading: 0, quietFor: LoadingProgress.settleTime).isReady)
    }

    func testGivesUpAfterAWhile() {
        XCTAssertTrue(progress(received: false, loading: 20, quietFor: 0, elapsed: LoadingProgress.giveUpTime).isReady)
        XCTAssertFalse(progress(connected: false, elapsed: 100).isReady)
    }

    func testFractionGrows() {
        let fractions = [
            progress(connected: false),
            progress(received: false, objects: 0),
            progress(received: false, objects: 2000),
            progress(shown: 10, loading: 90),
            progress(shown: 90, loading: 10),
            progress(),
        ].map(\.fraction)
        XCTAssertEqual(fractions, fractions.sorted())
        XCTAssertEqual(fractions.last, 1)
        XCTAssertLessThan(progress(received: false, objects: 1_000_000).fraction, 0.31)
    }
}
