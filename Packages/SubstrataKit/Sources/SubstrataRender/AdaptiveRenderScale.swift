import Foundation

/// Chooses how much of the screen's resolution the 3D view is drawn at, so a hot phone keeps
/// its frame rate. With the whole world in view and the phone at thermal state Serious, the
/// world centre ran at 44 fps at full resolution, 60 standing still and 52 orbiting at 75%,
/// and a locked 60 at 60%; cool, it held 60 at full. So: full resolution until the phone is
/// hot and the frame rate has dropped, then down a step at a time, only as far as needed, and
/// back up once the phone has cooled.
///
/// With `cheapLightFirst`, the first step down keeps full resolution and asks for the objects'
/// cheaper baked light instead (`BakedLight`, worth 9 to 12 fps on a throttled phone); the
/// resolution goes down only if that was not enough. It is the last thing given back.
public struct AdaptiveRenderScale: Sendable, Equatable {
    /// The scales, each way, from sharpest. Full resolution first: starting at 85%
    /// was ~6% faster, but the picture was soft and text blurry on the phone.
    /// One step down only: at 60% the picture was too soft to accept, even on
    /// a hot phone.
    public static let steps: [Double] = [1, 0.75]
    /// Frame rates are taken over this many seconds.
    public static let window: Double = 3
    /// A hot phone slower than this over a window goes down a step.
    public static let slowFPS: Double = 54
    /// Seconds after a change before another, so the new scale's frame rate is what is judged
    /// (and the hitch of resizing the picture isn't).
    public static let settle: Double = 6
    /// Seconds the phone must stay cool before going up a step.
    public static let coolFor: Double = 20
    /// A frame longer than this isn't drawing time (the app was paused): it starts the window
    /// again.
    public static let pause: Double = 0.5

    public private(set) var step = 0
    /// Whether the first step down is the cheaper light, and whether there are resolution
    /// steps at all.
    public let cheapLightFirst: Bool
    public let resolutionSteps: Bool
    public var scale: Double { resolutionSteps ? Self.steps[max(0, step - (cheapLightFirst ? 1 : 0))] : 1 }
    /// Whether the objects should be drawn with the cheaper light now.
    public var cheapLight: Bool { cheapLightFirst && step >= 1 }
    private var lastStep: Int { (cheapLightFirst ? 1 : 0) + (resolutionSteps ? Self.steps.count - 1 : 0) }

    private var windowTime = 0.0
    private var windowFrames = 0
    private var sinceChange = Double.infinity
    private var coolTime = 0.0

    public init(cheapLightFirst: Bool = false, resolutionSteps: Bool = true) {
        self.cheapLightFirst = cheapLightFirst
        self.resolutionSteps = resolutionSteps
    }

    /// Call for every frame drawn, with its time in seconds and whether the phone is hot: the
    /// app passes any thermal state above Nominal, since the phone already slows at Fair.
    /// Returns whether `scale` or `cheapLight` changed.
    public mutating func frame(_ delta: Double, hot: Bool) -> Bool {
        guard delta > 0, delta < Self.pause else {
            windowTime = 0
            windowFrames = 0
            return false
        }
        sinceChange += delta
        coolTime = hot ? 0 : coolTime + delta
        windowTime += delta
        windowFrames += 1

        if !hot, step > 0, coolTime >= Self.coolFor, sinceChange >= Self.settle {
            return change(to: step - 1)
        }
        guard windowTime >= Self.window else { return false }
        let fps = Double(windowFrames) / windowTime
        windowTime = 0
        windowFrames = 0
        if hot, fps < Self.slowFPS, step < lastStep, sinceChange >= Self.settle {
            return change(to: step + 1)
        }
        return false
    }

    private mutating func change(to new: Int) -> Bool {
        step = new
        sinceChange = 0
        coolTime = 0
        windowTime = 0
        windowFrames = 0
        return true
    }
}
