import Foundation
import simd
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

/// Objects moved along `<follow_path>` scripts, as upstream's `ObjectPathController`: the
/// main world's monorail.
@Suite("Follow path")
struct FollowPathTests {
    /// The start of the main world's monorail front carriage (object 173374), with the path
    /// cut short.
    static let train = """
    <?xml version="1.0" encoding="utf-8"?> <script> <follow_path>   <speed>10</speed>  <time_offset>93</time_offset>
      <waypoint><pos>43 -24.419 12</pos>    <type>CurveIn </type>  </waypoint>
      <waypoint><pos>67.4171 0 12.0000</pos>   <type>CurveOut </type>  </waypoint>
      <waypoint><pos>277.577 0 12.0000</pos> <type>Stop</type> <pause_time>20</pause_time> <speed>5</speed> </waypoint>
    </follow_path> </script>
    """

    /// The carriage behind it (object 173420).
    static let carriage = """
    <?xml version="1.0" encoding="utf-8"?> <script> <follow_path>   <follow_ob_uid>173374</follow_ob_uid>  <follow_dist>7.4</follow_dist>   <speed>10</speed>
      <waypoint><pos>43 -24.419 12</pos>    <type>CurveIn </type>  </waypoint>
      <waypoint><pos>67.4171 0 12.0000</pos>   <type>CurveOut </type>  </waypoint>
      <waypoint><pos>277.577 0 12.0000</pos> <type>Stop</type> </waypoint>
    </follow_path> </script>
    """

    @Test func readsTheMonorailScript() throws {
        let path = try #require(FollowPath(script: Self.train))
        #expect(path.waypoints.count == 3)
        #expect(path.waypoints.map(\.kind) == [.curveIn, .curveOut, .station])
        #expect(path.waypoints[0].position == SIMD3(43, -24.419, 12))
        #expect(path.timeOffset == 93)
        #expect(path.follows == nil)
        // The path's speed, unless a waypoint gives its own.
        #expect(path.waypoints[0].speed == 10)
        #expect(path.waypoints[2].speed == 5)
        #expect(path.waypoints[2].pauseTime == 20)
        #expect(path.waypoints[0].pauseTime == 10)
        #expect(path.orientAlongPath)

        let behind = try #require(FollowPath(script: Self.carriage))
        #expect(behind.follows == UID(173374))
        #expect(behind.followDistance == 7.4)
        #expect(behind.timeOffset == 0)
    }

    @Test func ignoresScriptsThatAreNotPaths() {
        #expect(FollowPath(script: "") == nil)
        #expect(FollowPath(script: VehicleTests.jetSki) == nil)
        // Upstream reads XML scripts only when they start with `<?xml`.
        #expect(FollowPath(script: "<script><follow_path><waypoint><pos>0 0 0</pos><type>Stop</type></waypoint><waypoint><pos>1 0 0</pos><type>Stop</type></waypoint></follow_path></script>") == nil)
        // An unknown waypoint type, a single waypoint, or two in one place, as upstream refuses.
        #expect(FollowPath(script: "<?xml?><script><follow_path><waypoint><pos>0 0 0</pos><type>Bend</type></waypoint><waypoint><pos>1 0 0</pos><type>Stop</type></waypoint></follow_path></script>") == nil)
        #expect(FollowPath(script: "<?xml?><script><follow_path><waypoint><pos>0 0 0</pos><type>Stop</type></waypoint></follow_path></script>") == nil)
        #expect(FollowPath(script: "<?xml?><script><follow_path><waypoint><pos>0 0 0</pos><type>Stop</type></waypoint><waypoint><pos>0 0 0</pos><type>Stop</type></waypoint></follow_path></script>") == nil)
    }

    /// A 10 m square of stations, 1 m/s, stopping 2 s at each corner.
    static func square(offset: Double = 0) -> FollowPath {
        let corners: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(10, 10, 0), SIMD3(0, 10, 0)]
        return FollowPath(waypoints: corners.map { .init(position: $0, kind: .station, pauseTime: 2, speed: 1) }, timeOffset: offset)!
    }

    static func close(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tolerance: Double = 1e-6) -> Bool {
        simd_distance(a, b) < tolerance
    }

    @Test func stopsAtStationsAndGoesRound() {
        let path = Self.square()
        #expect(path.loopTime == 48)
        // Waiting at the first station.
        #expect(Self.close(path.pose(at: 1).pose.position, SIMD3(0, 0, 0)))
        // Halfway to the next, facing along the way.
        let half = path.pose(at: 7)
        #expect(Self.close(half.pose.position, SIMD3(5, 0, 0)))
        #expect(Self.close(half.pose.direction, SIMD3(1, 0, 0)))
        #expect(half.progress == FollowPath.Progress(waypoint: 0, distance: 5, time: 7))
        // Round again, a loop later.
        #expect(Self.close(path.pose(at: 7 + 48 * 1000).pose.position, SIMD3(5, 0, 0), 1e-3))
        // The last side, back towards the start: an offset moves everyone on the path alike.
        #expect(Self.close(path.pose(at: 47).pose.position, SIMD3(0, 1, 0)))
        #expect(Self.close(Self.square(offset: -1).pose(at: 48).pose.position, SIMD3(0, 1, 0)))
    }

    @Test func turnsOnTheWayOutOfAStation() {
        let path = Self.square()
        // Just leaving the second corner, still mostly facing the way it came in (+x),
        // eased round to +y by halfway.
        let leaving = path.pose(at: 12 + 2 + 0.1).pose.direction
        #expect(leaving.x > 0.9)
        let half = path.pose(at: 12 + 2 + 5).pose.direction
        #expect(Self.close(half, SIMD3(0, 1, 0)))
    }

    @Test func followsAtADistanceBehind() throws {
        let leader = Self.square()
        var path = Self.square()
        path.followDistance = 3
        let at = leader.pose(at: 7).progress
        #expect(Self.close(path.pose(following: at).position, SIMD3(2, 0, 0)))
        // Back round the corner, on the side before.
        path.followDistance = 7
        #expect(Self.close(path.pose(following: at).position, SIMD3(0, 2, 0)))
        // No leader: waits at the first waypoint, as upstream.
        #expect(Self.close(path.pose(following: nil).position, SIMD3(0, 0, 0)))
    }

    @Test func roundsCurves() throws {
        // Straight up +y to a curve at the origin, turning right to go along +x.
        let path = try #require(FollowPath(waypoints: [
            .init(position: SIMD3(0, -10, 0), kind: .station, pauseTime: 0, speed: 1),
            .init(position: SIMD3(0, 0, 0), kind: .curveIn, speed: 1),
            .init(position: SIMD3(10, 10, 0), kind: .curveOut, speed: 1),
            .init(position: SIMD3(20, 10, 0), kind: .station, pauseTime: 0, speed: 1),
        ]))
        // A quarter circle of radius 10 from the origin to (10, 10).
        let arc = 10 * Double.pi / 2
        #expect(abs(path.waypoints[1].segmentLength - arc) < 1e-9)
        let mid = path.pose(at: 10 + arc / 2).pose
        let s = 10 * sin(Double.pi / 4)
        #expect(Self.close(mid.position, SIMD3(10 - s, s, 0)))
        #expect(Self.close(mid.direction, SIMD3(sin(Double.pi / 4), cos(Double.pi / 4), 0)))
        #expect(Self.close(path.pose(at: 10 + arc + 5).pose.position, SIMD3(15, 10, 0)))
        // A carriage 1 m behind the curve's end is on the arc.
        var behind = path
        behind.followDistance = arc / 2
        let leaderAtEnd = FollowPath.Progress(waypoint: 2, distance: 0)
        #expect(Self.close(behind.pose(following: leaderAtEnd).position, SIMD3(10 - s, s, 0)))
    }

    @Test func facesAlongThePath() {
        let path = Self.square()
        let own = simd_quatd(angle: .pi / 2, axis: SIMD3(1, 0, 0))
        let turned = path.rotation(facing: SIMD3(0, 1, 0), own: own)
        // A quarter turn about z after the object's own rotation.
        let expected = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1)) * own
        #expect(simd_length(turned.vector - expected.vector) < 1e-9)
        var fixed = path
        fixed.orientAlongPath = false
        #expect(fixed.rotation(facing: SIMD3(0, 1, 0), own: own) == own)
    }

    /// Looked up by object for every object on every pass: an edited script is read again.
    @Test func remembersEachObjectsPath() {
        var ob = WorldObject(uid: UID(424_242))
        #expect(FollowPath.of(ob) == nil)
        ob.script = Self.train
        #expect(FollowPath.of(ob)?.timeOffset == 93)
        #expect(FollowPath.of(ob)?.timeOffset == 93)
        ob.script = Self.carriage
        #expect(FollowPath.of(ob)?.follows == UID(173374))
        ob.script = "print('hi')"
        #expect(FollowPath.of(ob) == nil)
    }
}
