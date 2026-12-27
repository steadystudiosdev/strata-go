import Foundation
import simd
import SubstrataProtocol

/// An object that travels along a path, as upstream's `<follow_path>` XML script
/// (`Scripting::parseXMLScript` and `ObjectPathController`): the main world's monorail
/// trains, lifts and moving platforms.
///
///     <?xml version="1.0" encoding="utf-8"?>
///     <script>
///       <follow_path>
///         <speed>10</speed>
///         <time_offset>93</time_offset>
///         <waypoint><pos>43 -24.419 12</pos> <type>CurveIn</type></waypoint>
///         <waypoint><pos>67.4171 0 12</pos> <type>CurveOut</type></waypoint>
///         <waypoint><pos>277.577 0 12</pos> <type>Stop</type> <pause_time>10</pause_time></waypoint>
///         …
///       </follow_path>
///     </script>
///
/// The path loops back from the last waypoint to the first. A `CurveIn` waypoint starts a
/// circular arc that turns from the way in to the way out of the next waypoint; a `Stop`
/// waypoint is a station, where the object waits `pause_time` seconds. Every client puts the
/// object at the same place for the same server time, so nothing is sent over the network.
/// A carriage can instead follow another object (`follow_ob_uid`) a distance behind it
/// along the path (`follow_dist`).
///
/// Where the object is comes from the path alone: its own position is not used. Its own
/// rotation is kept, turned about z to face along the path unless `orient_along_path` is false.
public struct FollowPath: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Start of a curve (circular arc) to the next waypoint.
        case curveIn
        /// End of a curve: straight on to the next waypoint.
        case curveOut
        /// A station: the object stops here for the waypoint's pause time.
        case station
    }

    public struct Waypoint: Equatable, Sendable {
        public var position: SIMD3<Double>
        public var kind: Kind
        /// Seconds stopped here, for stations.
        public var pauseTime: Double = 10
        /// Metres a second to the next waypoint.
        public var speed: Double = 2

        // Worked out from the path (upstream `ObjectPathController::PathWaypoint`).
        /// Distance along the path to the next waypoint.
        var segmentLength: Double = 0
        /// For curves: the arc's length, the straight before it, its angle and radius, and
        /// the way out after it.
        var curveLength: Double = 0
        var entryLength: Double = 0
        var curveAngle: Double = 0
        var curveRadius: Double = 0
        var exitDirection = SIMD3<Double>(1, 0, 0)

        public init(position: SIMD3<Double>, kind: Kind, pauseTime: Double = 10, speed: Double = 2) {
            self.position = position
            self.kind = kind
            self.pauseTime = pauseTime
            self.speed = speed
        }
    }

    public private(set) var waypoints: [Waypoint]
    /// Seconds added to the server's clock, so objects on one path are spread along it.
    public var timeOffset: Double
    /// The object this one follows, `followDistance` metres behind it.
    public var follows: UID?
    public var followDistance: Double
    /// Turn to face along the path.
    public var orientAlongPath: Bool
    /// Seconds to go round once, stops included.
    public private(set) var loopTime: Double

    /// Where along the path an object is: at or just past waypoint `waypoint`, `distance`
    /// metres and `time` seconds (a station's stop included) along the way to the next one.
    public struct Progress: Equatable, Sendable {
        public var waypoint = 0
        public var distance = 0.0
        public var time = 0.0
        public init(waypoint: Int = 0, distance: Double = 0, time: Double = 0) {
            self.waypoint = waypoint
            self.distance = distance
            self.time = time
        }
    }

    /// A place on the path and the way along it there (unit length).
    public struct Pose: Equatable, Sendable {
        public var position: SIMD3<Double>
        public var direction: SIMD3<Double>
    }

    // MARK: Reading the script

    /// Reads `script`, or nil when it has no usable `<follow_path>` (as upstream, which shows
    /// the script's error and leaves the object where it is). Upstream reads XML scripts
    /// only when they start with `<?xml`.
    public init?(script: String) {
        let text = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<?xml"), let body = VehicleScript.element("follow_path", in: text) else { return nil }
        let outer = Self.withoutWaypoints(body)
        let defaultSpeed = VehicleScript.number("speed", in: outer) ?? 2
        var waypoints: [Waypoint] = []
        for w in VehicleScript.elements("waypoint", in: body) {
            guard let position = VehicleScript.vector("pos", in: w) else { return nil }
            let kind: Kind
            switch VehicleScript.element("type", in: w)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "CurveIn": kind = .curveIn
            case "CurveOut": kind = .curveOut
            case "Stop": kind = .station
            default: return nil
            }
            waypoints.append(Waypoint(position: position, kind: kind,
                                      pauseTime: VehicleScript.number("pause_time", in: w) ?? 10,
                                      speed: VehicleScript.number("speed", in: w) ?? defaultSpeed))
        }
        let follows = VehicleScript.element("follow_ob_uid", in: outer)
            .flatMap { UInt64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map(UID.init)
        self.init(waypoints: waypoints,
                  timeOffset: VehicleScript.number("time_offset", in: outer) ?? 0,
                  follows: follows,
                  followDistance: VehicleScript.number("follow_dist", in: outer) ?? 0,
                  orientAlongPath: VehicleScript.element("orient_along_path", in: outer).map(Self.bool) ?? true)
    }

    /// Whether `script` might be a path script, cheaply, before parsing it.
    public static func mightBePath(_ script: String) -> Bool {
        script.contains("follow_path")
    }

    /// `FollowPath(script:)`, parsed once per distinct script, for callers that ask every frame.
    public static func cached(_ script: String) -> FollowPath? {
        guard mightBePath(script) else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let known = cache[script] { return known.path }
        let parsed = FollowPath(script: script)
        cache[script] = Cached(path: parsed)
        return parsed
    }

    /// The object's path, if its script is one: what callers that ask for every object on
    /// every pass use. Remembered by object, so an unchanged script costs one comparison (the
    /// same string compares by identity) rather than a search and a hash of its text, and an
    /// object with no script costs nothing.
    public static func of(_ ob: WorldObject) -> FollowPath? {
        if ob.script.isEmpty { return nil }
        cacheLock.lock()
        if let known = byObject[ob.uid], known.script == ob.script {
            cacheLock.unlock()
            return known.path
        }
        cacheLock.unlock()
        let path = cached(ob.script)
        cacheLock.lock()
        byObject[ob.uid] = (ob.script, path)
        cacheLock.unlock()
        return path
    }

    nonisolated(unsafe) private static var byObject: [UID: (script: String, path: FollowPath?)] = [:]

    private struct Cached { var path: FollowPath? }
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Cached] = [:]

    /// The settings outside the waypoints, so a waypoint's `<speed>` isn't taken for the
    /// path's.
    private static func withoutWaypoints(_ body: String) -> String {
        var text = body
        while let start = text.range(of: "<waypoint"), let end = text.range(of: "</waypoint>", range: start.upperBound ..< text.endIndex) {
            text.removeSubrange(start.lowerBound ..< end.upperBound)
        }
        return text
    }

    private static func bool(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !(t == "false" || t == "0")
    }

    /// Works out the curves and lengths, as upstream's constructor. Nil for a path upstream
    /// rejects: fewer than two waypoints, a near zero length segment or a negative follow
    /// distance.
    public init?(waypoints: [Waypoint], timeOffset: Double = 0, follows: UID? = nil, followDistance: Double = 0, orientAlongPath: Bool = true) {
        guard waypoints.count >= 2, followDistance >= 0, followDistance.isFinite, timeOffset.isFinite else { return nil }
        self.waypoints = waypoints
        self.timeOffset = timeOffset
        self.follows = follows
        self.followDistance = followDistance
        self.orientAlongPath = orientAlongPath
        loopTime = 0
        var total = 0.0
        for i in waypoints.indices {
            let entry = position(i), exit = position(i + 1)
            let entryDir = Self.normalise(entry - position(i - 1))
            let exitDir = Self.normalise(position(i + 2) - exit)
            guard simd_distance(entry, exit) >= 1e-5 else { return nil }
            var w = self.waypoints[i]
            if w.kind == .curveIn {
                let angle = acos(min(max(simd_dot(entryDir, exitDir), -1), 1))
                if angle < 1e-6 {
                    // Straight on: not a circle, just a straight.
                    w.segmentLength = simd_distance(entry, exit)
                    w.curveLength = 0
                    w.entryLength = w.segmentLength
                    w.curveAngle = 0
                    w.curveRadius = 1000
                    w.exitDirection = Self.normalise(exit - entry)
                } else {
                    let corner = Self.closestPointOnLine(entry, entryDir, toRay: exit, exitDir)
                    let toEntry = simd_distance(corner, entry), toExit = simd_distance(corner, exit)
                    let d = min(toEntry, toExit)
                    let radius = d / tan(angle / 2)
                    w.curveLength = angle * radius
                    w.entryLength = max(toEntry - d, 0)
                    w.segmentLength = w.curveLength + w.entryLength + max(toExit - d, 0)
                    w.curveAngle = angle
                    w.curveRadius = radius
                    w.exitDirection = Self.normalise(exit - corner)
                }
            } else {
                w.segmentLength = simd_distance(entry, exit)
            }
            guard w.segmentLength.isFinite, w.segmentLength >= 1e-5, w.speed > 0, w.speed.isFinite, w.pauseTime.isFinite else { return nil }
            self.waypoints[i] = w
            total += w.segmentLength / w.speed
            if w.kind == .station { total += max(w.pauseTime, 0) }
        }
        loopTime = total
    }

    // MARK: Where the object is

    /// Where the object is when the server's clock reads `globalTime`, and how far along. As
    /// upstream, which starts each object at `globalTime + timeOffset` round the loop and walks
    /// it on from there.
    public func pose(at globalTime: Double) -> (pose: Pose, progress: Progress) {
        guard loopTime > 0, globalTime.isFinite else { return (Pose(position: position(0), direction: SIMD3(1, 0, 0)), Progress()) }
        var t = (globalTime + timeOffset).truncatingRemainder(dividingBy: loopTime)
        if t < 0 { t += loopTime }
        var progress = Progress()
        let pose = walk(&progress, for: t)
        return (pose, progress)
    }

    /// Where a carriage is, `followDistance` behind its leader, which is at `leader` along this
    /// path (upstream `evalAlongPathDistBackwards`). With no leader (it isn't loaded), it waits at
    /// the first waypoint, as upstream.
    public func pose(following leader: Progress?) -> Pose {
        guard let leader else { return Pose(position: position(0), direction: SIMD3(1, 0, 0)) }
        return back(from: Self.wrap(leader.waypoint, waypoints.count), distance: leader.distance, by: followDistance)
    }

    /// The object's rotation on the path: its own, turned about z to face `direction`
    /// (upstream: `track_rot * initial_ob_rot`, the track angle from the x axis).
    public func rotation(facing direction: SIMD3<Double>, own: simd_quatd) -> simd_quatd {
        guard orientAlongPath else { return own }
        let angle = atan2(direction.y, direction.x)
        return simd_quatd(angle: angle, axis: SIMD3(0, 0, 1)) * own
    }

    /// The box holding every waypoint, for deciding whether the object is near enough to show.
    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>) {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for w in waypoints {
            lo = pointwiseMin(lo, w.position)
            hi = pointwiseMax(hi, w.position)
        }
        return (lo, hi)
    }

    // MARK: Upstream's walk

    private func position(_ i: Int) -> SIMD3<Double> { waypoints[Self.wrap(i, waypoints.count)].position }

    private static func wrap(_ i: Int, _ n: Int) -> Int { ((i % n) + n) % n }

    /// Walks `p` on by `dt` seconds (upstream `walkAlongPathForTime`).
    private func walk(_ p: inout Progress, for dt: Double) -> Pose {
        var remaining = dt
        var pose = Pose(position: position(p.waypoint), direction: SIMD3(1, 0, 0))
        // Each pass ends on this waypoint's stretch or moves on to the next. Bounded, in case
        // of rounding at a stretch's end.
        var passes = 0
        while remaining > 0, passes < waypoints.count * 4 + 8 {
            passes += 1
            let w = waypoints[p.waypoint]
            let entry = position(p.waypoint), exit = position(p.waypoint + 1)
            let beginDir = Self.normalise(entry - position(p.waypoint - 1))
            let speed = w.speed
            switch w.kind {
            case .curveIn:
                let left = w.segmentLength / speed - p.time
                if remaining < left {
                    p.distance += remaining * speed
                    p.time += remaining
                    remaining = 0
                    pose = curvePose(p.waypoint, distance: p.distance, entry: entry, exit: exit, beginDir: beginDir)
                } else {
                    remaining -= left
                    next(&p)
                }

            case .station:
                if p.time < w.pauseTime {
                    let stopLeft = w.pauseTime - p.time
                    if remaining < stopLeft {
                        p.time += remaining
                        remaining = 0
                        pose = Pose(position: entry, direction: beginDir)
                        break
                    }
                    remaining -= stopLeft
                    p.time += stopLeft
                }
                let travelled = p.time - max(w.pauseTime, 0)
                let left = w.segmentLength / speed - travelled
                if remaining < left {
                    p.distance += remaining * speed
                    p.time += remaining
                    remaining = 0
                    let frac = p.distance / w.segmentLength
                    pose = Pose(position: entry + (exit - entry) * frac,
                                direction: Self.ease(beginDir, Self.normalise(exit - entry), frac))
                } else {
                    remaining -= left
                    next(&p)
                }

            case .curveOut:
                let left = w.segmentLength / speed - p.time
                if remaining < left {
                    p.distance += remaining * speed
                    p.time += remaining
                    remaining = 0
                    pose = Pose(position: entry + (exit - entry) * (p.distance / w.segmentLength),
                                direction: Self.normalise(exit - entry))
                } else {
                    remaining -= left
                    next(&p)
                }
            }
        }
        if remaining > 0 { pose = Pose(position: position(p.waypoint), direction: Self.normalise(position(p.waypoint + 1) - position(p.waypoint))) }
        return pose
    }

    private func next(_ p: inout Progress) {
        p.distance = 0
        p.time = 0
        p.waypoint = Self.wrap(p.waypoint + 1, waypoints.count)
    }

    /// On a `CurveIn` waypoint's stretch, `distance` along: the straight before the arc, the
    /// arc, or the straight after it.
    private func curvePose(_ i: Int, distance: Double, entry: SIMD3<Double>, exit: SIMD3<Double>, beginDir: SIMD3<Double>) -> Pose {
        let w = waypoints[i]
        if distance < w.entryLength {
            return Pose(position: entry + beginDir * distance, direction: beginDir)
        } else if distance < w.entryLength + w.curveLength {
            let frac = (distance - w.entryLength) / w.curveLength
            let side = Self.normalise(w.exitDirection - beginDir * simd_dot(w.exitDirection, beginDir))
            let angle = frac * w.curveAngle
            let r = w.curveRadius
            return Pose(position: entry + beginDir * w.entryLength + beginDir * (r * sin(angle)) + side * (r * (1 - cos(angle))),
                        direction: beginDir * cos(angle) + side * sin(angle))
        } else {
            return Pose(position: exit - w.exitDirection * (w.segmentLength - distance), direction: w.exitDirection)
        }
    }

    /// From `distance` along waypoint `i`'s stretch, `by` metres back along the path.
    private func back(from i: Int, distance: Double, by: Double) -> Pose {
        var i = i, along = distance, delta = by
        var passes = 0
        while delta >= 0, passes < waypoints.count * 4 + 8 {
            passes += 1
            let w = waypoints[i]
            let entry = position(i), exit = position(i + 1)
            let entryDir = Self.normalise(entry - position(i - 1))
            if delta < along {
                along -= delta
                if w.kind == .curveIn {
                    return curvePose(i, distance: along, entry: entry, exit: exit, beginDir: entryDir)
                }
                let frac = along / w.segmentLength
                let endDir = Self.normalise(exit - entry)
                return Pose(position: entry + (exit - entry) * frac,
                            direction: w.kind == .curveOut ? endDir : Self.ease(entryDir, endDir, frac))
            }
            delta -= along
            i = Self.wrap(i - 1, waypoints.count)
            along = waypoints[i].segmentLength
        }
        return Pose(position: position(i), direction: Self.normalise(position(i + 1) - position(i)))
    }

    /// Upstream turns from the way in to the way along a straight in its first half:
    /// `lerp(begin, end, smoothStep(0, 1, frac + 0.5) * 2 - 1)` (not normalised, as upstream).
    private static func ease(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ frac: Double) -> SIMD3<Double> {
        let x = min(max(frac + 0.5, 0), 1)
        let t = x * x * (3 - 2 * x) * 2 - 1
        return a + (b - a) * t
    }

    private static func normalise(_ v: SIMD3<Double>) -> SIMD3<Double> {
        let l = simd_length(v)
        return l > 0 && l.isFinite ? v / l : SIMD3(1, 0, 0)
    }

    /// Upstream `closestPointOnLineToRay`.
    private static func closestPointOnLine(_ a: SIMD3<Double>, _ b: SIMD3<Double>, toRay c: SIMD3<Double>, _ d: SIMD3<Double>) -> SIMD3<Double> {
        let bd = simd_dot(b, d)
        let t = (simd_dot(c - a, b) + simd_dot(a - c, d) * bd) / (1 - bd * bd)
        return a + b * t
    }
}
