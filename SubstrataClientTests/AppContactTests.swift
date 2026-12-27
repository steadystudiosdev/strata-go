import XCTest
@testable import SubstrataClient

final class AppContactTests: XCTestCase {
    func testAnEmptyAddressIsNone() {
        XCTAssertNil(AppContact.address(in: nil))
        XCTAssertNil(AppContact.address(in: ["ReportAddress": ""]))
        XCTAssertEqual(AppContact.address(in: ["ReportAddress": "help@example.com"]), "help@example.com")
    }

    /// The build fills the setting in, whether or not there is a `Local.xcconfig`.
    func testTheSettingReachesTheApp() throws {
        let value = try XCTUnwrap(Bundle.main.infoDictionary?["ReportAddress"] as? String)
        XCTAssertFalse(value.contains("$("))
    }
}
