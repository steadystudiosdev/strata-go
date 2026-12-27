import Testing
@testable import SubstrataRender

@Suite("Adaptive render scale")
struct AdaptiveRenderScaleTests {
    /// Runs `seconds` of frames at `fps`, and returns how many times the scale changed.
    @discardableResult
    static func run(_ scale: inout AdaptiveRenderScale, seconds: Double, fps: Double, hot: Bool) -> Int {
        var changes = 0
        for _ in 0..<Int(seconds * fps) where scale.frame(1 / fps, hot: hot) { changes += 1 }
        return changes
    }

    @Test func aCoolPhoneStaysAtFullResolutionHoweverSlow() {
        var scale = AdaptiveRenderScale()
        let changes1 = Self.run(&scale, seconds: 60, fps: 30, hot: false)
        #expect(changes1 == 0)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
    }

    @Test func aHotPhoneThatHoldsItsFrameRateStaysAtFullResolution() {
        var scale = AdaptiveRenderScale()
        let changes2 = Self.run(&scale, seconds: 60, fps: 60, hot: true)
        #expect(changes2 == 0)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
    }

    @Test func aHotSlowPhoneGoesDownOneStepAtATimeAndNoFurtherThanNeeded() {
        var scale = AdaptiveRenderScale()
        // Slow at full resolution: one step after the first window.
        Self.run(&scale, seconds: AdaptiveRenderScale.window + 0.5, fps: 44, hot: true)
        #expect(scale.scale == 0.75)
        // Fast enough now: it stays there.
        let changes3 = Self.run(&scale, seconds: 60, fps: 60, hot: true)
        #expect(changes3 == 0)
        #expect(scale.scale == 0.75)
        // Slow again later: 75% is the last step, so it goes no further.
        let changes4 = Self.run(&scale, seconds: 60, fps: 40, hot: true)
        #expect(changes4 == 0)
        #expect(scale.scale == 0.75)
    }

    @Test func aChangeWaitsForTheLastOneToSettle() {
        var scale = AdaptiveRenderScale(cheapLightFirst: true)
        Self.run(&scale, seconds: AdaptiveRenderScale.window + 0.2, fps: 40, hot: true)
        #expect(scale.step == 1)
        // One more slow window straight after: too soon.
        Self.run(&scale, seconds: AdaptiveRenderScale.window + 0.2, fps: 40, hot: true)
        #expect(scale.step == 1)
        Self.run(&scale, seconds: AdaptiveRenderScale.settle, fps: 40, hot: true)
        #expect(scale.step == 2)
        #expect(scale.cheapLight)
        #expect(scale.scale == 0.75)
    }

    @Test func itComesBackUpAStepAtATimeOnceThePhoneHasCooled() {
        var scale = AdaptiveRenderScale()
        Self.run(&scale, seconds: 30, fps: 40, hot: true)
        #expect(scale.scale == 0.75)
        // Cool, but not for long enough yet.
        Self.run(&scale, seconds: AdaptiveRenderScale.coolFor - 2, fps: 60, hot: false)
        #expect(scale.scale == 0.75)
        Self.run(&scale, seconds: 3, fps: 60, hot: false)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
        // Hot again in between starts the wait over.
        Self.run(&scale, seconds: 30, fps: 40, hot: true)
        Self.run(&scale, seconds: AdaptiveRenderScale.coolFor - 2, fps: 60, hot: false)
        Self.run(&scale, seconds: 1, fps: 60, hot: true)
        Self.run(&scale, seconds: AdaptiveRenderScale.coolFor - 2, fps: 60, hot: false)
        #expect(scale.scale == 0.75)
    }

    @Test func aPauseIsNotASlowFrame() {
        var scale = AdaptiveRenderScale()
        Self.run(&scale, seconds: 2, fps: 60, hot: true)
        let changedByPause = scale.frame(5, hot: true)
        #expect(!changedByPause)
        let changes5 = Self.run(&scale, seconds: 20, fps: 60, hot: true)
        #expect(changes5 == 0)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
    }

    @Test func theCheaperLightComesBeforeTheResolutionAndGoesLast() {
        var scale = AdaptiveRenderScale(cheapLightFirst: true)
        #expect(!scale.cheapLight)
        // Hot and slow: the light first, at full resolution.
        let first = Self.run(&scale, seconds: 4, fps: 40, hot: true)
        #expect(first == 1)
        #expect(scale.cheapLight)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
        // Still slow: then the resolution, a step at a time.
        let second = Self.run(&scale, seconds: 7, fps: 40, hot: true)
        #expect(second == 1)
        #expect(scale.cheapLight)
        #expect(scale.scale == 0.75)
        // 75% is as far as it goes.
        let more = Self.run(&scale, seconds: 30, fps: 40, hot: true)
        #expect(more == 0)
        #expect(scale.scale == 0.75)
        // Cool again: the resolution comes back first, the light last.
        let back = Self.run(&scale, seconds: 21, fps: 60, hot: false)
        #expect(back == 1)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
        #expect(scale.cheapLight)
        let all = Self.run(&scale, seconds: 60, fps: 60, hot: false)
        #expect(all == 1)
        #expect(scale.scale == AdaptiveRenderScale.steps[0])
        #expect(!scale.cheapLight)
    }

    @Test func withoutResolutionStepsOnlyTheLightChanges() {
        var scale = AdaptiveRenderScale(cheapLightFirst: true, resolutionSteps: false)
        let changes = Self.run(&scale, seconds: 60, fps: 40, hot: true)
        #expect(changes == 1)
        #expect(scale.cheapLight)
        #expect(scale.scale == 1)
    }
}
