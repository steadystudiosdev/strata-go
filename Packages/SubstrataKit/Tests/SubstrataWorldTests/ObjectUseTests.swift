import Foundation
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

@Suite("Using objects")
struct ObjectUseTests {
    static func object(link: String = "", script: String = "", type: WorldObject.ObjectType = .generic) -> WorldObject {
        var ob = WorldObject(uid: UID(1))
        ob.targetURL = link
        ob.script = script
        ob.type = type
        return ob
    }

    @Test func linksOpenAsUpstream() {
        #expect(ObjectUse(Self.object(link: "https://substrata.info/about")) == .openLink(URL(string: "https://substrata.info/about")!))
        #expect(ObjectUse(Self.object(link: "example.com/page")) == .openLink(URL(string: "http://example.com/page")!))
        #expect(ObjectUse(Self.object(link: "sub://substrata.info/?x=1&y=2")) == .visit("sub://substrata.info/?x=1&y=2"))
        #expect(ObjectUse(Self.object(link: "file:///etc/passwd")) == .unsafeLink("file:///etc/passwd"))
        // Portals are walked through, so their link isn't opened.
        #expect(ObjectUse(Self.object(link: "sub://substrata.info", type: .portal)) == .nothing)
    }

    @Test func scriptsRunOnTheServer() {
        let script = "function onUserUsedObject(av : Avatar, ob : Object)\n  ob.colour = {1, 0, 0}\nend"
        #expect(ObjectUse(Self.object(script: script)) == .runScript)
        // A link wins, as upstream returns once it opens one.
        #expect(ObjectUse(Self.object(link: "https://a.b", script: script)) == .openLink(URL(string: "https://a.b")!))
        #expect(ObjectUse(Self.object()) == .nothing)
        #expect(ObjectUse.listens(Self.object(script: "function onUserTouchedObject(a, o) end"), for: "onUserTouchedObject"))
    }
}
