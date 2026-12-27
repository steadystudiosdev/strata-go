import Testing
@testable import SubstrataAssets

@Suite("Resource naming")
struct ResourceNamingTests {
    /// Reference xxHash64 values with seed 1, from the Python `xxhash` package.
    @Test func xxHash64MatchesTheReference() {
        #expect(ResourceNaming.xxHash64([], seed: 1) == 15_397_730_242_686_860_875)
        #expect(ResourceNaming.xxHash64(Array("a".utf8), seed: 1) == 16_051_599_287_423_682_246)
        #expect(ResourceNaming.xxHash64(Array("abc".utf8), seed: 1) == 13_738_734_796_240_226_568)
        let long = Array((0 ..< 3).flatMap { _ in (0 ... 255).map { UInt8($0) } }) + Array("xyz".utf8)
        #expect(ResourceNaming.xxHash64(long, seed: 1) == 438_799_039_247_144_379)
    }

    @Test func namesAsUpstream() {
        #expect(ResourceNaming.url(name: "My avatar.vrm", extension: "bmesh", hash: 42) == "My_avatar_vrm_42.bmesh")
        #expect(ResourceNaming.url(name: "é", extension: "png", hash: 1) == "___1.png")
        #expect(ResourceNaming.url(name: "a", extension: "png", bytes: Array("abc".utf8)) == "a_13738734796240226568.png")
    }
}
