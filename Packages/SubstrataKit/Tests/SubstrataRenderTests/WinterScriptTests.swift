import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataRender

@Suite("Winter scripts")
struct WinterScriptTests {
    @Test func readsAFixedTranslation() throws {
        // The example in upstream's ChunkGenThread.cpp.
        let script = try #require(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : vec3(0.28, 0.2, 1.65)"))
        #expect(script.fixedTranslation == SIMD3(0.28, 0.2, 1.65))
        #expect(script.rotation == nil)
    }

    @Test func doesArithmetic() throws {
        let script = try #require(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : vec3(1 + 2 * 3, -(4.0f - 1), 6 / 4) * 2.0"))
        #expect(script.fixedTranslation == SIMD3(14, -6, 3))
    }

    @Test func aScriptThatUsesTimeIsNotFixed() throws {
        // The examples in upstream's about_scripting page.
        let turn = try #require(WinterScript("def evalRotation(float time, WinterEnv env) vec3 : vec3(-0.6, 0.0, 0.0) * time"))
        #expect(turn.fixedRotation == nil)
        #expect(turn.rotation?.vector(time: 2) == SIMD3(-1.2, 0, 0))
        let move = try #require(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : vec3(sin(time * 1.5) * 0.8, 0, 0)"))
        #expect(move.fixedTranslation == nil)
        let x = try #require(move.translation?.vector(time: 1)).x
        #expect(abs(x - sin(1.5) * 0.8) < 1e-6)
    }

    @Test func readsBothFunctions() throws {
        let script = try #require(WinterScript("""
            def evalRotation(float time, WinterEnv env) vec3 : vec3(0, 0, 1.5)
            def evalTranslation(float time, WinterEnv env) vec3 : vec3(0, 0, 2)
            """))
        #expect(script.fixedTranslation == SIMD3(0, 0, 2))
        let q = try #require(script.fixedRotation)
        #expect(abs(q.angle - 1.5) < 1e-5)
        #expect(simd_distance(q.axis, SIMD3(0, 0, 1)) < 1e-5)
    }

    @Test func otherScriptsAreLeftAlone() {
        #expect(WinterScript("") == nil)
        #expect(WinterScript("--lua\nfunction onUserTouchedObject(av, ob) end") == nil)
        #expect(WinterScript("<?xml version=\"1.0\"?><script><dynamic_texture_update/></script>") == nil)
        // Bodies this reader does not understand are ignored, not half applied.
        #expect(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : if time < 1 then vec3(0,0,0) else vec3(1,1,1)") == nil)
        #expect(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : vec3(1, 2)")?.fixedTranslation == nil)
    }

    @Test func placementAddsTheTranslationAndReplacesTheRotation() {
        var ob = WorldObject(uid: UID(1))
        ob.position = SIMD3(10, 20, 30)
        ob.axis = SIMD3(0, 0, 1)
        ob.angle = 1
        ob.scale = SIMD3(1, 1, 1)
        let plain = SceneSpace.placement(of: ob, origin: .zero)
        ob.script = "def evalTranslation(float time, WinterEnv env) vec3 : vec3(1, 2, 3)"
        let moved = SceneSpace.placement(of: ob, origin: .zero)
        #expect(moved.translation == SceneSpace.toScene(SIMD3<Float>(11, 22, 33)))
        #expect(moved.rotation == plain.rotation)

        ob.script = "def evalRotation(float time, WinterEnv env) vec3 : vec3(0, 0, 0)"
        let unturned = SceneSpace.placement(of: ob, origin: .zero)
        #expect(unturned.translation == plain.translation)
        #expect(unturned.rotation == SceneSpace.zUpToYUp)

        // A script that moves with time leaves the object where its own data puts it.
        ob.script = "def evalRotation(float time, WinterEnv env) vec3 : vec3(0, 0, time)"
        #expect(SceneSpace.placement(of: ob, origin: .zero).rotation == plain.rotation)
    }

    @Test func scriptsThatUseTimeFollowTheClock() throws {
        var ob = WorldObject(uid: UID(1))
        ob.position = SIMD3(10, 20, 30)
        ob.script = "def evalTranslation(float time, WinterEnv env) vec3 : vec3(0, 0, time * 2)"
        #expect(SceneSpace.placement(of: ob, origin: .zero, scriptTime: 3).translation == SceneSpace.toScene(SIMD3<Float>(10, 20, 36)))

        // A script seen in the main world: a slow spin about the vertical.
        ob.script = "def evalRotation(float time, WinterEnv env) vec3 : vec3(0.0, 0.0, 1.0) * time * 0.3"
        let script = try #require(WinterScript(ob.script))
        #expect(script.changesWithTime)
        let q = try #require(script.rotation(at: 2))
        #expect(abs(q.angle - 0.6) < 1e-5)
        #expect(simd_distance(q.axis, SIMD3(0, 0, 1)) < 1e-5)
        #expect(script.rotation(at: nil) == nil)
        #expect(SceneSpace.placement(of: ob, origin: .zero, scriptTime: 2).rotation == SceneSpace.zUpToYUp * q)

        let fixed = try #require(WinterScript("def evalTranslation(float time, WinterEnv env) vec3 : vec3(3.5, 4, 9)"))
        #expect(!fixed.changesWithTime)
        #expect(fixed.translation(at: nil) == SIMD3(3.5, 4, 9))
    }

    @Test func theScriptClockWrapsEveryHour() {
        #expect(WinterScript.scriptTime(globalTime: 1_732_867_200.125) == Float(1_732_867_200.125.truncatingRemainder(dividingBy: 3600)))
        #expect(WinterScript.scriptTime(globalTime: 3601.5) == 1.5)
        #expect(WinterScript.scriptTime(globalTime: 0) == 0)
    }
}
