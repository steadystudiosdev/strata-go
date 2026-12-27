import Foundation
import Testing
@testable import SubstrataRender

/// Choosing the movement animation, as upstream AvatarGraphics::setOverallTransform does.
@Suite("Avatar animation choice")
struct AvatarAnimatorTests {
    static let names = AvatarModel.movementAnimationNames

    /// Moves at `velocity` m/s for a second at 60 fps, facing heading 0 (+x).
    static func run(_ a: inout AvatarAnimator, velocity: SIMD3<Double>, animState: UInt32 = 0, from start: SIMD3<Double> = .zero) -> SIMD3<Double> {
        var p = start
        for _ in 0..<60 {
            p += velocity / 60
            a.update(position: p, heading: 0, animState: animState, deltaTime: 1.0 / 60)
        }
        return p
    }

    static func playing(_ a: AvatarAnimator) -> String { gestureNames[a.next ?? a.current] }

    @Test func startsIdle() {
        let a = AvatarAnimator(animationNames: Self.names)
        #expect(Self.playing(a) == "Idle")
        #expect(a.transition == 0)
    }

    @Test func walksRunsAndBacksUp() {
        var a = AvatarAnimator(animationNames: Self.names)
        var p = Self.run(&a, velocity: SIMD3(1.5, 0, 0))
        #expect(Self.playing(a) == "Walking")
        p = Self.run(&a, velocity: SIMD3(8, 0, 0), from: p)
        #expect(Self.playing(a) == "Running")
        p = Self.run(&a, velocity: SIMD3(-1.5, 0, 0), from: p)
        #expect(Self.playing(a) == "Walking Backward")
        p = Self.run(&a, velocity: .zero, from: p)
        #expect(Self.playing(a) == "Idle")
    }

    @Test func standsWhenNotTryingToMove() {
        var a = AvatarAnimator(animationNames: Self.names)
        _ = Self.run(&a, velocity: SIMD3(1.5, 0, 0), animState: AvatarAnimator.moveImpulseZero)
        #expect(Self.playing(a) == "Idle")
    }

    @Test func floatsAndFlies() {
        var a = AvatarAnimator(animationNames: Self.names)
        var p = Self.run(&a, velocity: SIMD3(0, 0, 2), animState: AvatarAnimator.inAir)
        #expect(Self.playing(a) == "Floating")
        p = Self.run(&a, velocity: SIMD3(15, 0, 0), animState: AvatarAnimator.inAir | AvatarAnimator.flying, from: p)
        #expect(Self.playing(a) == "Flying")
    }

    @Test func blendsOverTheTransition() {
        var a = AvatarAnimator(animationNames: Self.names)
        var p = SIMD3<Double>.zero
        p.x += 1.5 / 60
        a.update(position: .zero, heading: 0, animState: 0, deltaTime: 1.0 / 60)
        a.update(position: p, heading: 0, animState: 0, deltaTime: 1.0 / 60)
        #expect(a.next == Self.names.firstIndex(of: "Walking"))
        #expect(a.transition < 0.5)
        _ = Self.run(&a, velocity: SIMD3(1.5, 0, 0), from: p)
        #expect(a.next == nil)
        #expect(a.current == Self.names.firstIndex(of: "Walking"))
    }

    @Test func modelsWithoutMovementAnimationsStayPut() {
        var a = AvatarAnimator(animationNames: ["Survey"])
        _ = Self.run(&a, velocity: SIMD3(1.5, 0, 0))
        #expect(a.current == 0)
        #expect(a.next == nil)
    }

    // MARK: Gestures

    static let gestureNames = names + ["Waving 2"]

    @Test func gestureBlendsInPlaysThenReturnsToIdle() {
        var a = AvatarAnimator(animationNames: Self.gestureNames)
        var p = Self.run(&a, velocity: .zero)
        let wave = Self.gestureNames.count - 1
        a.performGesture(wave, length: 3, loops: false)
        #expect(a.next == wave)
        #expect(abs(a.animationTime) < 1e-9) // Plays from its start.
        p = Self.run(&a, velocity: .zero, from: p)
        #expect(a.current == wave && a.next == nil)
        #expect(a.isPerformingGesture)
        p = Self.run(&a, velocity: .zero, from: p) // 2 s in
        p = Self.run(&a, velocity: .zero, from: p) // 3 s
        p = Self.run(&a, velocity: .zero, from: p) // blended back
        #expect(Self.playing(a) == "Idle")
        #expect(!a.isPerformingGesture)
    }

    @Test func loopingGestureStopsWhenAsked() {
        var a = AvatarAnimator(animationNames: Self.gestureNames)
        let wave = Self.gestureNames.count - 1
        a.performGesture(wave, length: 1, loops: true, elapsed: 2.5)
        #expect(abs(a.animationTime - 2.5) < 1e-9) // In step with everyone else.
        var p = Self.run(&a, velocity: .zero)
        for _ in 0..<5 { p = Self.run(&a, velocity: .zero, from: p) }
        #expect(Self.playing(a) == "Waving 2")
        a.stopGesture()
        #expect(Self.playing(a) == "Idle")
        p = Self.run(&a, velocity: .zero, from: p)
        #expect(a.current == AvatarAnimator.Animations(names: Self.gestureNames).idle)
    }

    @Test func walkingTakesOverFromAGesture() {
        var a = AvatarAnimator(animationNames: Self.gestureNames)
        a.performGesture(Self.gestureNames.count - 1, length: 1, loops: true)
        var p = Self.run(&a, velocity: .zero)
        p = Self.run(&a, velocity: SIMD3(1.5, 0, 0), from: p)
        #expect(Self.playing(a) == "Walking")
    }
}
