import Foundation
import Testing
import simd
import SubstrataTestFixtures
@testable import SubstrataAssets

/// What upstream glare-core `AnimationData::readFromStream` decoded (Tools/GoldenFixtures/dump_anim.cpp).
/// Floats are hex bit patterns, so comparisons are exact.
struct ExpectedAnimation: Decodable {
    struct Node: Decodable {
        var name: String
        var parent: Int
        var translation: [String]
        var rotation: [String]
        var scale: [String]
        var inverseBind: [String]
    }
    struct Times: Decodable {
        var count: Int
        var fnv: String
        var equallySpaced: Bool
        var spacing: String?
        var recipSpacing: String?
    }
    struct Output: Decodable {
        var count: Int
        var fnv: String
        var first: [String]?
    }
    struct Anim: Decodable {
        var name: String
        var length: String
        var usedInputs: [Int]
        var channels: [[Int32]]
    }
    var nodes: [Node]
    var sortedNodes: [Int]
    var jointNodes: [Int]
    var keyframeTimes: [Times]
    var outputData: [Output]
    var animations: [Anim]
    var vrm: Bool
}

private func hex(_ f: Float) -> String { String(format: "%08x", f.bitPattern) }
private func hex(_ v: SIMD4<Float>) -> [String] { [hex(v.x), hex(v.y), hex(v.z), hex(v.w)] }

/// FNV-1a over the bytes of the floats, as dump_anim.cpp computes it.
private func fnv(_ floats: [Float]) -> String {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for f in floats {
        var b = f.bitPattern
        for _ in 0..<4 {
            h ^= UInt64(b & 0xFF)
            h = h &* 0x100_0000_01b3
            b >>= 8
        }
    }
    return String(format: "%016llx", h)
}

@Suite("AnimationData")
struct AnimationDataTests {
    static func check(_ data: AnimationData, against e: ExpectedAnimation) {
        #expect(data.nodes.count == e.nodes.count)
        for (n, en) in zip(data.nodes, e.nodes) {
            #expect(n.name == en.name)
            #expect(n.parentIndex == en.parent)
            #expect(hex(n.translation) == en.translation)
            #expect(hex(n.rotation.vector) == en.rotation)
            #expect(hex(n.scale) == en.scale)
            let m = n.inverseBindMatrix
            #expect([m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap(hex) == en.inverseBind)
        }
        #expect(data.sortedNodes == e.sortedNodes)
        #expect(data.jointNodes == e.jointNodes)

        #expect(data.keyframeTimes.count == e.keyframeTimes.count)
        for (k, ek) in zip(data.keyframeTimes, e.keyframeTimes) {
            #expect(k.times.count == ek.count)
            #expect(fnv(k.times) == ek.fnv)
            #expect(k.equallySpaced == ek.equallySpaced)
            if ek.equallySpaced {
                #expect(hex(k.spacing) == ek.spacing)
                #expect(hex(k.recipSpacing) == ek.recipSpacing)
            }
        }

        #expect(data.outputData.count == e.outputData.count)
        for (o, eo) in zip(data.outputData, e.outputData) {
            #expect(o.count == eo.count)
            #expect(fnv(o.flatMap { [$0.x, $0.y, $0.z, $0.w] }) == eo.fnv)
            if let first = eo.first { #expect(hex(o[0]) == first) }
        }

        #expect(data.animations.count == e.animations.count)
        for (a, ea) in zip(data.animations, e.animations) {
            #expect(a.name == ea.name)
            #expect(hex(a.length) == ea.length)
            #expect(a.usedInputAccessors == ea.usedInputs)
            #expect(a.channels.map { [$0.translationInput, $0.translationOutput, $0.rotationInput, $0.rotationOutput, $0.scaleInput, $0.scaleOutput] } == ea.channels)
        }
        #expect((data.vrmHumanBones != nil) == e.vrm)
    }

    static func expected(_ name: String) throws -> ExpectedAnimation {
        try JSONDecoder().decode(ExpectedAnimation.self, from: Data(try GoldenFixtures.animation(name, extension: "json")))
    }

    @Test("Shared animations decode exactly as upstream", arguments: ["Idle", "Walking", "Floating", "Waving_1"])
    func subanim(name: String) throws {
        let data = try AnimationData.decodeSubanim(try GoldenFixtures.animation(name, extension: "subanim"))
        Self.check(data, against: try Self.expected(name))
        #expect(data.animations.count == 1)
    }

    @Test("Avatar meshes' skeletons decode exactly as upstream", arguments: ["xbot", "Fox_glb_3500729461392160556"])
    func meshSkeleton(name: String) throws {
        let mesh = try BatchedMesh.decode(try GoldenFixtures.mesh(name))
        let data = try #require(try mesh.decodeAnimation())
        Self.check(data, against: try Self.expected(name))
    }

    @Test func idleIsTheNamedMixamoRig() throws {
        let idle = try AnimationData.decodeSubanim(try GoldenFixtures.animation("Idle", extension: "subanim"))
        #expect(idle.animationIndex(named: "Idle") == 0)
        #expect(idle.nodeIndex(named: "Hips") != nil)
        #expect(idle.animations[0].length > 1)
    }

    @Test func rejectsFilesWithoutTheMagic() {
        #expect(throws: AnimationData.DecodeError.self) { _ = try AnimationData.decodeSubanim([0, 1, 2, 3, 4, 0, 0, 0]) }
    }

    @Test func quatFilterMatchesMeshoptimizer() {
        // One quaternion encoded by meshopt_encodeFilterQuat for (0, 0, 0, 1): w is the largest
        // component (index 3), stored with x, y, z = 0 and the scale bits in the 4th short.
        var data: [Int16] = [0, 0, 0, Int16(0x7ffc | 3)]
        AnimationData.decodeFilterQuat(&data, count: 1)
        #expect(data == [0, 0, 0, 32767])
    }
}
