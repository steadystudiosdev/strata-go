import Foundation

/// Chooses which movement animation an avatar plays, from how it moves and the animation
/// state its client sends, and blends from one to the next, as upstream
/// gui_client/AvatarGraphics.cpp `setOverallTransform` does for someone walking, running,
/// jumping or flying, and plays gestures while standing. Turning on the spot is not played yet.
public struct AvatarAnimator: Sendable, Equatable {
    /// Upstream `AvatarGraphics::ANIM_STATE_*` bits (the low byte of a transform update's flags).
    public static let inAir: UInt32 = 1
    public static let flying: UInt32 = 2
    public static let moveImpulseZero: UInt32 = 4

    /// Animation indices by name, or nil where the model lacks one.
    public struct Animations: Sendable, Equatable {
        public var idle: Int?
        public var walking: Int?
        public var walkingBackward: Int?
        public var running: Int?
        public var runningBackward: Int?
        public var floating: Int?
        public var flying: Int?

        public init(names: [String]) {
            func find(_ name: String) -> Int? { names.firstIndex(of: name) }
            idle = find("Idle")
            walking = find("Walking")
            walkingBackward = find("Walking Backward")
            running = find("Running")
            runningBackward = find("Running Backward")
            floating = find("Floating")
            flying = find("Flying")
        }
    }

    public let animations: Animations
    /// Seconds since this avatar appeared: the clock every animation plays to.
    public private(set) var time: Double = 0
    public private(set) var current: Int
    public private(set) var next: Int?
    private var transitionStart: Double = 0
    private var transitionEnd: Double = 0
    private var lastPosition: SIMD3<Double>?
    /// Added to `time` to get the time animations are sampled at. Starting a gesture sets it so
    /// the gesture plays from its start (upstream `use_time_offset`, which shifts every
    /// animation, as here).
    public private(set) var timeOffset: Double = 0
    /// The gesture animation playing, until `gestureEnd` (`time`).
    public private(set) var gesture: Int?
    private var gestureEnd: Double = 0

    /// Riding a vehicle: the gesture (sitting) or standing, however it moves.
    public var seated = false

    /// The time animations are sampled at.
    public var animationTime: Double { time + timeOffset }

    /// Whether a gesture is playing, and not yet blending back to standing.
    public var isPerformingGesture: Bool { gesture != nil && time < gestureEnd }

    public init(animationNames: [String]) {
        animations = Animations(names: animationNames)
        current = animations.idle ?? 0
    }

    /// How far the blend to `next` has got, 0...1 (upstream smooth-steps it).
    public var transition: Float {
        guard next != nil, transitionEnd > transitionStart else { return 0 }
        let x = min(max((time - transitionStart) / (transitionEnd - transitionStart), 0), 1)
        return Float(x * x * (3 - 2 * x))
    }

    /// Advances `deltaTime` seconds with the avatar now at `position` (eyes, Substrata, z up)
    /// facing `heading`, its client reporting `animState`.
    public mutating func update(position: SIMD3<Double>, heading: Float, animState: UInt32, deltaTime: Double) {
        guard deltaTime > 0 else { return }
        time += deltaTime
        let dpos = position - (lastPosition ?? position)
        lastPosition = position
        let velocity = dpos / deltaTime
        let speed = (velocity * velocity).sum().squareRoot()

        if let n = next, time >= transitionEnd {
            current = n
            next = nil
        }

        let onGround = animState & Self.inAir == 0
        var xySpeed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
        // Not trying to move, on the ground and not flying: stand, even on a moving platform.
        if onGround, animState & Self.moveImpulseZero != 0, animState & Self.flying == 0 { xySpeed = 0 }

        let forwards = SIMD3<Double>(Double(cos(heading)), Double(sin(heading)), 0)
        var choice: Int?
        var duration = 0.3
        if seated {
            choice = gesture ?? animations.idle
        } else if onGround {
            let length = (dpos * dpos).sum().squareRoot()
            let movingForwards = length == 0 || (forwards * dpos).sum() / length > -0.1
            if xySpeed > 6 {
                choice = movingForwards ? animations.running : animations.runningBackward
                duration = 0.1
            } else if xySpeed > 0.1 {
                choice = movingForwards ? animations.walking : animations.walkingBackward
                duration = 0.2
            } else if let g = gesture, time < gestureEnd {
                // Back to standing for the last 0.3 s.
                choice = gestureEnd - time < 0.3 ? animations.idle : g
            } else {
                choice = animations.idle
            }
        } else {
            let flying = animState & Self.flying != 0
            let movingForwards = (velocity * forwards).sum() > speed * 0.4
            if !flying { duration = 0.15 }
            choice = speed > 10 && movingForwards && flying ? animations.flying : animations.floating
        }

        guard let wanted = choice ?? animations.idle, wanted != (next ?? current) else { return }
        // Mid-blend, the blend finishes first (upstream doesn't change `next` while transitioning).
        if next != nil, time < transitionEnd { return }
        next = wanted
        transitionStart = time
        transitionEnd = time + duration
    }

    /// Starts the gesture animation `index`, `length` seconds long, as upstream
    /// `AvatarGraphics::performGesture`: it blends in over 0.3 s, plays from `elapsed` seconds in
    /// (how long ago it started for everyone else), and plays until stopped if it `loops`.
    public mutating func performGesture(_ index: Int, length: Double, loops: Bool, elapsed: Double = 0) {
        transitionStart = time
        transitionEnd = time + 0.3
        timeOffset = -time + elapsed
        gesture = index
        gestureEnd = loops ? .infinity : time + length
        next = index
    }

    /// Ends the gesture, blending back to standing over 0.3 s (upstream `stopGesture`).
    public mutating func stopGesture() {
        guard gesture != nil, gestureEnd > time + 0.3 else { return }
        gestureEnd = time + 0.3
        transitionStart = time
        transitionEnd = time + 0.3
        next = animations.idle ?? current
    }
}
