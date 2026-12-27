import Foundation
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

/// `sub://` links read as upstream's URLParser reads them.
@Suite("Substrata links")
struct SubURLTests {
    @Test func readsPlaces() throws {
        let url = try #require(SubURL("sub://substrata.info/?x=1.5&y=-2&z=3.25&heading=180"))
        #expect(url.host == "substrata.info")
        #expect(url.world == "")
        #expect(url.position == SIMD3(1.5, -2, 3.25))
        #expect(url.heading == 180 && url.headingGiven)
        #expect(url.parcel == nil)
    }

    @Test func readsWorldsAndLeavesOutWhatIsMissing() throws {
        let url = try #require(SubURL("sub://substrata.info/some%20one?x=10"))
        #expect(url.world == "some one")
        // A coordinate left out is 0; none at all means the spawn point.
        #expect(url.position == SIMD3(10, 0, 0))
        #expect(url.heading == 90 && !url.headingGiven)
        #expect(SubURL("sub://substrata.info")?.position == nil)
        #expect(SubURL("sub://substrata.info/bob")?.world == "bob")
        #expect(SubURL("sub://substrata.info?world=alice")?.world == "alice")
        // The scheme may be left off.
        #expect(SubURL("substrata.info/bob")?.host == "substrata.info")
    }

    @Test func readsParcels() {
        #expect(SubURL("sub://substrata.info/parcel/10")?.parcel == 10)
        #expect(SubURL("sub://substrata.info/parcel/10")?.world == "")
        #expect(SubURL("sub://substrata.info/?parcel=7")?.parcel == 7)
    }

    @Test func refusesOtherSchemesAndBadNumbers() {
        #expect(SubURL("https://substrata.info") == nil)
        #expect(SubURL("sub://substrata.info/?x=abc") == nil)
        #expect(SubURL("sub://substrata.info/parcel/x") == nil)
    }

    @Test func refusesHostsThatAreNotPlainNames() {
        #expect(SubURL("sub://evil.example@substrata.info/") == nil)
        #expect(SubURL("sub://substrata.info:7600/") == nil)
        #expect(SubURL("sub://substrata.info#x/") == nil)
        #expect(SubURL("sub://sub strata.info/") == nil)
        #expect(SubURL("sub://substrata-2.example.com/")?.host == "substrata-2.example.com")
        #expect(SubURL("sub:///?x=1")?.host == "")
    }

    @Test func tidiesAndChecksTypedServerHosts() {
        #expect(SubURL.serverHost("substrata.info") == "substrata.info")
        #expect(SubURL.serverHost("  Substrata.Info/ ") == "substrata.info")
        #expect(SubURL.serverHost("sub://my-server.example.com") == "my-server.example.com")
        #expect(SubURL.serverHost("https://substrata.info/") == "substrata.info")
        #expect(SubURL.serverHost("192.168.1.20") == "192.168.1.20")
        #expect(SubURL.serverHost("localhost") == "localhost")
        #expect(SubURL.serverHost("") == nil)
        #expect(SubURL.serverHost("substrata") == nil)
        #expect(SubURL.serverHost("substrata.info:7600") == nil)
        #expect(SubURL.serverHost("bob@substrata.info") == nil)
        #expect(SubURL.serverHost("substrata.info/alice") == nil)
        #expect(SubURL.serverHost("sub strata.info") == nil)
        #expect(SubURL.serverHost("a..b") == nil)
        #expect(SubURL.serverHost("-bad.example.com") == nil)
        #expect(SubURL.serverHost("bad-.example.com") == nil)
        #expect(SubURL.serverHost("ünicode.example") == nil)
        #expect(SubURL.serverHost(String(repeating: "a", count: 64) + ".com") == nil)
    }

    @Test func refusesNumbersThatAreNotFinite() {
        #expect(SubURL("sub://substrata.info/?x=nan") == nil)
        #expect(SubURL("sub://substrata.info/?x=1&y=inf") == nil)
        #expect(SubURL("sub://substrata.info/?x=1&heading=-infinity") == nil)
    }

    @Test func visitsParcelsAsUpstream() {
        var parcel = Parcel(id: ParcelID(1))
        parcel.vertices = [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 20), SIMD2(0, 20)]
        parcel.zBounds = SIMD2(-1, 1)
        parcel.spawnPoint = SIMD3(1_000_000_000, 1_000_000_000, 1_000_000_000)
        #expect(SubURL.visitPosition(of: parcel) == SIMD3(5, 10, 2))
        parcel.spawnPoint = SIMD3(3, 4, 5)
        #expect(SubURL.visitPosition(of: parcel) == SIMD3(3, 4, 5))
    }
}
