import XCTest
@testable import SubstrataClient

/// `-SubstrataRenderScale`: automatic unless benchmarking or told otherwise.
final class RenderScaleTests: XCTestCase {
    func testLaunchSetting() {
        XCTAssertEqual(RenderScale.chooseMode(argument: nil, benchmarking: false), .automatic)
        XCTAssertEqual(RenderScale.chooseMode(argument: nil, benchmarking: true), .off)
        XCTAssertEqual(RenderScale.chooseMode(argument: "auto", benchmarking: true), .automatic)
        XCTAssertEqual(RenderScale.chooseMode(argument: "0.75", benchmarking: false), .fixed(0.75))
        XCTAssertEqual(RenderScale.chooseMode(argument: "0.1", benchmarking: true), .fixed(0.25))
        XCTAssertEqual(RenderScale.chooseMode(argument: "1", benchmarking: false), .off)
        XCTAssertEqual(RenderScale.chooseMode(argument: "nonsense", benchmarking: false), .off)
    }

    /// `-SubstrataBakedLight`: automatic unless benchmarking or told otherwise.
    func testBakedLightLaunchSetting() {
        XCTAssertEqual(BakedLightMode.choose(argument: nil, benchmarking: false), .automatic)
        XCTAssertEqual(BakedLightMode.choose(argument: nil, benchmarking: true), .off)
        XCTAssertEqual(BakedLightMode.choose(argument: "auto", benchmarking: true), .automatic)
        XCTAssertEqual(BakedLightMode.choose(argument: "YES", benchmarking: true), .always)
        XCTAssertEqual(BakedLightMode.choose(argument: "NO", benchmarking: false), .off)
    }

    /// `-SubstrataSnow`: the world's settings decide unless told otherwise.
    func testSnowLaunchSetting() {
        XCTAssertEqual(PrecipitationMode.choose(argument: nil), .world)
        XCTAssertEqual(PrecipitationMode.choose(argument: "always"), .always)
        XCTAssertEqual(PrecipitationMode.choose(argument: "YES"), .always)
        XCTAssertEqual(PrecipitationMode.choose(argument: "off"), .off)
        XCTAssertEqual(PrecipitationMode.choose(argument: "nonsense"), .world)
    }
}
