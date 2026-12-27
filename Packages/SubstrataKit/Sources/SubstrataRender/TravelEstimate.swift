import simd

/// Where a moving point (the renderer's focus) is heading: its smoothed velocity, carried a
/// couple of seconds forward. Downloads near that point go sooner, so while flying the
/// buildings coming up ahead load before the ones being left behind.
struct TravelEstimate: Sendable {
    /// How far ahead to look, in seconds of travel.
    var lead: Double = 2.5
    /// The furthest ahead to look, in metres.
    var maxAhead: Double = 250
    /// Faster than this, in metres a second, is a jump (a teleport or a new world), not travel.
    var maxSpeed: Double = 400
    private(set) var velocity: SIMD3<Double> = .zero
    private var last: (position: SIMD3<Double>, time: ContinuousClock.Instant)?

    /// Takes a new position of the point, and gives where it will be `lead` seconds on.
    mutating func ahead(of position: SIMD3<Double>, at time: ContinuousClock.Instant) -> SIMD3<Double> {
        if let last {
            let dt = (time - last.time) / .seconds(1)
            // Samples closer together than this are too noisy; the next one is measured from
            // the same start.
            if dt >= 0.05 {
                let v = (position - last.position) / dt
                if simd_length(v) > maxSpeed {
                    velocity = .zero
                } else if dt > 2 {
                    velocity = v
                } else {
                    velocity = velocity * 0.5 + v * 0.5
                }
                self.last = (position, time)
            }
        } else {
            last = (position, time)
        }
        var offset = velocity * lead
        let length = simd_length(offset)
        if length > maxAhead { offset *= maxAhead / length }
        return position + offset
    }
}
