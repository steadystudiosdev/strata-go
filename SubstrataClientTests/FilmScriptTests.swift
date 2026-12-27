import XCTest
import SubstrataWorld
@testable import SubstrataClient

/// `-SubstrataFilm`: the shots played for a promo video.
final class FilmScriptTests: XCTestCase {
    func testReadsSteps() throws {
        let script = try FilmScript("""
        # Venice, from the water
        go sub://substrata.info/joblank?x=171.3&y=-124.1&z=38.4&heading=221.9
        fly on; cruise 6; clip 15-joblank
        stick 1; look 8 -2 1.5; wait 8; cut
        ride hoverboard; jump 0.7; backflip; grab 0.8
        aim 90; aim 90 -10; view first; gas on; emote Dancing 2; emote stop
        """)
        let link = try XCTUnwrap(SubURL("sub://substrata.info/joblank?x=171.3&y=-124.1&z=38.4&heading=221.9"))
        XCTAssertEqual(script.steps, [
            .go(link), .fly(true), .cruise(6), .clip("15-joblank"),
            .stick(forwards: 1, right: 0, ease: 0.5), .look(turn: 8, tilt: -2, ease: 1.5), .wait(8), .cut,
            .ride(.hoverboard), .jump(charge: 0.7), .trick(.backflip), .grab(0.8),
            .aim(heading: 90, tilt: nil), .aim(heading: 90, tilt: -10), .firstPerson(true), .gas(true),
            .emote("Dancing 2"), .emote(nil),
        ])
    }

    func testSaysWhatItCannotRead() {
        for bad in ["dance", "wait", "wait soon", "wait nan", "fly maybe", "ride horse", "aim 90 up", "go http://example.com"] {
            XCTAssertThrowsError(try FilmScript("wait 1; \(bad)")) { error in
                XCTAssertEqual(error as? FilmScript.Problem, FilmScript.Problem(step: bad))
            }
        }
    }

    func testReadsTheLaunchArgument() {
        XCTAssertEqual(FilmScript.argument(in: ["app", "-SubstrataFilm", "stick 1; wait 2"]), "stick 1; wait 2")
        XCTAssertNil(FilmScript.argument(in: ["app", "-SubstrataFilm"]))
        XCTAssertNil(FilmScript.argument(in: ["app"]))
    }

    func testEasesTowardsTheTarget() {
        var x = Eased(0)
        x.go(to: 1, over: 1)
        x.step(0.1)
        XCTAssertTrue(x.value > 0 && x.value < 0.5)
        for _ in 0..<60 { x.step(0.1) }
        XCTAssertEqual(x.value, 1)
        x.go(to: 0, over: 0)
        XCTAssertEqual(x.value, 0)
    }
}
