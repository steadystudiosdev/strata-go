import Foundation
import SubstrataProtocol

/// A triangle of something solid, in world space (Substrata, z up), with its unit normal.
public struct CollisionTriangle: Sendable, Equatable {
    public var a: SIMD3<Double>
    public var b: SIMD3<Double>
    public var c: SIMD3<Double>
    public var normal: SIMD3<Double>
    /// The object it belongs to.
    public var owner: UID?

    public init(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, owner: UID? = nil) {
        self.owner = owner
        self.a = a
        self.b = b
        self.c = c
        let n = Geometry.cross(b - a, c - a)
        let length = Geometry.length(n)
        normal = length > 0 ? n / length : .zero
    }

    public var boundsMin: SIMD3<Double> { pointwiseMin(a, pointwiseMin(b, c)) }
    public var boundsMax: SIMD3<Double> { pointwiseMax(a, pointwiseMax(b, c)) }
}

/// The solid objects around us, for walking: upstream puts every collidable object's mesh
/// into Jolt as a static triangle mesh. Here each object's mesh is kept as handed over and
/// turned into world-space triangles, with a grid to find them by, only once something
/// comes near it.
public final class CollisionWorld {
    /// Where an object's mesh is placed: upstream's translation × rotation × scale.
    public struct Placement: Sendable, Equatable {
        public var position: SIMD3<Double>
        public var axis: SIMD3<Float>
        public var angle: Float
        public var scale: SIMD3<Float>

        public init(position: SIMD3<Double>, axis: SIMD3<Float> = SIMD3(0, 0, 1), angle: Float = 0, scale: SIMD3<Float> = SIMD3(repeating: 1)) {
            self.position = position
            self.axis = axis
            self.angle = angle
            self.scale = scale
        }

        public init(_ ob: WorldObject) {
            self.init(position: ob.position, axis: ob.axis, angle: ob.angle, scale: ob.scale)
        }

        /// A point of the mesh, in the world.
        func apply(_ p: SIMD3<Float>) -> SIMD3<Double> {
            let s = SIMD3<Double>(p * scale)
            return position + rotate(s)
        }

        private func rotate(_ v: SIMD3<Double>) -> SIMD3<Double> {
            let axis = SIMD3<Double>(self.axis)
            let length = Geometry.length(axis)
            guard length.isFinite, length > 1e-12, angle.isFinite, angle != 0 else { return v }
            // Rodrigues' rotation formula.
            let k = axis / length, theta = Double(angle)
            let cosT = cos(theta), sinT = sin(theta)
            return v * cosT + Geometry.cross(k, v) * sinT + k * (Geometry.dot(k, v) * (1 - cosT))
        }
    }

    private struct Source {
        var positions: [SIMD3<Float>]
        var indices: [UInt32]
        var placement: Placement
        var boundsMin: SIMD3<Double>
        var boundsMax: SIMD3<Double>
        /// The mesh's own box, so a move places its corners without going over every point.
        var localMin: SIMD3<Float>
        var localMax: SIMD3<Float>
        /// Walked into; otherwise only there to be pointed at (upstream's non-collidable layer).
        var solid: Bool
    }

    private struct Built {
        var triangles: [CollisionTriangle]
        /// Triangle indices by grid cell (x, y).
        var cells: [SIMD2<Int32>: [Int32]]
        /// Triangles too big for the grid, always looked at.
        var big: [Int32]
    }

    /// The side of a grid cell, in metres.
    static let cellSize: Double = 4
    /// Triangles covering more cells than this are kept in a list of their own.
    static let maxCellsPerTriangle = 64
    /// Objects' triangles are let go once we are this far from them.
    public static let forgetDistance: Double = 100

    private var sources: [UID: Source] = [:]
    private var built: [UID: Built] = [:]
    /// The solid objects' boxes in a flat list, for `triangles` to go over quickly (a walk
    /// or ride asks several times a frame, among thousands of objects), with each one's place.
    private struct SolidBox {
        var uid: UID
        var lo: SIMD3<Double>
        var hi: SIMD3<Double>
    }
    private var solidBoxes: [SolidBox] = []
    private var solidSlot: [UID: Int] = [:]
    /// Which triangles a query has already taken from the object it is looking at: a mark
    /// per triangle, current when it equals `generation`. Kept between queries, so a query
    /// allocates nothing to find them.
    private var marks: [UInt32] = []
    private var generation: UInt32 = 0

    /// Keeps `solidBoxes` in step with `sources[uid]`.
    private func updateSolid(_ uid: UID) {
        if let s = sources[uid], s.solid {
            let box = SolidBox(uid: uid, lo: s.boundsMin, hi: s.boundsMax)
            if let i = solidSlot[uid] { solidBoxes[i] = box } else {
                solidSlot[uid] = solidBoxes.count
                solidBoxes.append(box)
            }
        } else if let i = solidSlot.removeValue(forKey: uid) {
            let last = solidBoxes.removeLast()
            if i < solidBoxes.count {
                solidBoxes[i] = last
                solidSlot[last.uid] = i
            }
        }
    }

    public init() {}

    /// How many objects are kept, and how many of them have their triangles made.
    public var objectCount: Int { sources.count }
    public var builtCount: Int { built.count }

    /// Sets the solid mesh of `uid` (positions and triangle indices in the mesh's own space),
    /// replacing any it had.
    public func set(_ uid: UID, positions: [SIMD3<Float>], indices: [UInt32], placement: Placement, solid: Bool = true) {
        guard indices.count >= 3, !positions.isEmpty else { return remove(uid) }
        var mn = SIMD3<Float>(repeating: .infinity), mx = SIMD3<Float>(repeating: -.infinity)
        for p in positions {
            mn = pointwiseMin(mn, p)
            mx = pointwiseMax(mx, p)
        }
        guard mn.x.isFinite, mx.x.isFinite else { return remove(uid) }
        let (lo, hi) = Self.placedBox(mn, mx, placement)
        sources[uid] = Source(positions: positions, indices: indices, placement: placement, boundsMin: lo, boundsMax: hi,
                              localMin: mn, localMax: mx, solid: solid)
        built[uid] = nil
        updateSolid(uid)
    }

    /// The placed corners of a mesh's box hold every placed point.
    private static func placedBox(_ mn: SIMD3<Float>, _ mx: SIMD3<Float>, _ placement: Placement) -> (SIMD3<Double>, SIMD3<Double>) {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for i in 0 ..< 8 {
            let corner = SIMD3(i & 1 == 0 ? mn.x : mx.x, i & 2 == 0 ? mn.y : mx.y, i & 4 == 0 ? mn.z : mx.z)
            let w = placement.apply(corner)
            lo = pointwiseMin(lo, w)
            hi = pointwiseMax(hi, w)
        }
        return (lo, hi)
    }

    /// Moves an object's mesh, as when it is edited or a path carries it on (every frame for
    /// the monorail): its triangles are placed again only when next asked for.
    public func move(_ uid: UID, to placement: Placement) {
        guard var s = sources[uid], s.placement != placement else { return }
        s.placement = placement
        (s.boundsMin, s.boundsMax) = Self.placedBox(s.localMin, s.localMax, placement)
        sources[uid] = s
        built[uid] = nil
        updateSolid(uid)
    }

    /// Makes an object solid or not, as when its collidable box is ticked.
    public func setSolid(_ uid: UID, _ solid: Bool) {
        sources[uid]?.solid = solid
        updateSolid(uid)
    }

    public func remove(_ uid: UID) {
        sources[uid] = nil
        built[uid] = nil
        updateSolid(uid)
    }

    public func removeAll() {
        sources = [:]
        built = [:]
        solidBoxes = []
        solidSlot = [:]
    }

    /// The nearest object along a ray from `origin` in `direction` (any length), within
    /// `maxDistance`: what a tap points at, as upstream's `traceRay` against every object.
    public func raycast(from origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double = 200) -> (uid: UID, point: SIMD3<Double>, distance: Double)? {
        let length = Geometry.length(direction)
        guard length > 0, length.isFinite else { return nil }
        let d = direction / length
        let end = origin + d * maxDistance
        var best: (uid: UID, point: SIMD3<Double>, distance: Double)?
        for (uid, s) in sources {
            guard let entry = Geometry.rayBoxEntry(origin, d, s.boundsMin, s.boundsMax), entry <= (best?.distance ?? maxDistance) else { continue }
            let b = built[uid] ?? build(uid, s)
            if built[uid] == nil { built[uid] = b }
            for t in b.triangles {
                guard let x = Geometry.intersection(origin, end, t) else { continue }
                let distance = Geometry.length(x - origin)
                if distance < (best?.distance ?? .infinity) { best = (uid, x, distance) }
            }
        }
        return best
    }

    /// The solid triangles that may touch the box from `lo` to `hi`.
    public func triangles(from lo: SIMD3<Double>, to hi: SIMD3<Double>) -> [CollisionTriangle] {
        triangles(from: lo, to: hi, excluding: nil)
    }

    /// The same, leaving out `excluding`'s: a vehicle never looks at itself. It moves every
    /// frame, so its triangles would be placed again for each look, all for nothing (a
    /// detailed motorbike cost the whole frame).
    public func triangles(from lo: SIMD3<Double>, to hi: SIMD3<Double>, excluding: UID?) -> [CollisionTriangle] {
        var result: [CollisionTriangle] = []
        let c0 = Self.cell(lo), c1 = Self.cell(hi)
        let cellCount = (Int(c1.x) - Int(c0.x) + 1) * (Int(c1.y) - Int(c0.y) + 1)
        let huge = cellCount > Self.maxCellsPerTriangle * 4
        // A triangle is listed once in each cell it covers (big ones only in `big`), so only a
        // query over several cells can meet one twice.
        let dedupe = !huge && cellCount > 1
        for box in solidBoxes where box.uid != excluding && Geometry.overlaps(box.lo, box.hi, lo, hi) {
            let b: Built
            if let made = built[box.uid] {
                b = made
            } else {
                guard let s = sources[box.uid] else { continue }
                b = build(box.uid, s)
                built[box.uid] = b
            }
            if dedupe {
                generation &+= 1
                if generation == 0 {
                    for i in marks.indices { marks[i] = 0 }
                    generation = 1
                }
                if marks.count < b.triangles.count { marks.append(contentsOf: repeatElement(0, count: b.triangles.count - marks.count)) }
            }
            for i in b.big {
                let t = b.triangles[Int(i)]
                if Geometry.overlaps(t.boundsMin, t.boundsMax, lo, hi) { result.append(t) }
            }
            if huge {
                // A huge query: look at every triangle that isn't big (those are done).
                for t in b.triangles where Geometry.overlaps(t.boundsMin, t.boundsMax, lo, hi) && !Self.isBig(t) { result.append(t) }
                continue
            }
            for x in c0.x ... c1.x {
                for y in c0.y ... c1.y {
                    guard let list = b.cells[SIMD2(x, y)] else { continue }
                    for i in list {
                        if dedupe {
                            if marks[Int(i)] == generation { continue }
                            marks[Int(i)] = generation
                        }
                        let t = b.triangles[Int(i)]
                        if Geometry.overlaps(t.boundsMin, t.boundsMax, lo, hi) { result.append(t) }
                    }
                }
            }
        }
        return result
    }

    /// Whether `build` lists `t` with the big triangles.
    private static func isBig(_ t: CollisionTriangle) -> Bool {
        let c0 = cell(t.boundsMin), c1 = cell(t.boundsMax)
        return (Int(c1.x) - Int(c0.x) + 1) * (Int(c1.y) - Int(c0.y) + 1) > maxCellsPerTriangle
    }

    /// Lets go of the triangles of objects far from `point`; they are made again if needed.
    public func forget(farFrom point: SIMD3<Double>) {
        for uid in built.keys {
            guard let s = sources[uid] else { built[uid] = nil; continue }
            let nearest = pointwiseMin(pointwiseMax(point, s.boundsMin), s.boundsMax)
            if Geometry.length(nearest - point) > Self.forgetDistance { built[uid] = nil }
        }
    }

    static func cell(_ p: SIMD3<Double>) -> SIMD2<Int32> {
        func c(_ v: Double) -> Int32 { Int32(clamping: Int((v / cellSize).rounded(.down).clamped(-1e9, 1e9))) }
        return SIMD2(c(p.x), c(p.y))
    }

    private func build(_ uid: UID, _ s: Source) -> Built {
        let world = s.positions.map(s.placement.apply)
        var triangles: [CollisionTriangle] = []
        triangles.reserveCapacity(s.indices.count / 3)
        var cells: [SIMD2<Int32>: [Int32]] = [:]
        var big: [Int32] = []
        var i = 0
        while i + 2 < s.indices.count {
            let ia = Int(s.indices[i]), ib = Int(s.indices[i + 1]), ic = Int(s.indices[i + 2])
            i += 3
            guard ia < world.count, ib < world.count, ic < world.count else { continue }
            let t = CollisionTriangle(world[ia], world[ib], world[ic], owner: uid)
            guard t.normal != .zero else { continue }
            let index = Int32(triangles.count)
            triangles.append(t)
            let c0 = Self.cell(t.boundsMin), c1 = Self.cell(t.boundsMax)
            if (Int(c1.x) - Int(c0.x) + 1) * (Int(c1.y) - Int(c0.y) + 1) > Self.maxCellsPerTriangle {
                big.append(index)
                continue
            }
            for x in c0.x ... c1.x {
                for y in c0.y ... c1.y { cells[SIMD2(x, y), default: []].append(index) }
            }
        }
        return Built(triangles: triangles, cells: cells, big: big)
    }
}

extension Double {
    fileprivate func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}

/// Small vector helpers over the standard library's SIMD types.
enum Geometry {
    static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }
    static func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
    static func length(_ a: SIMD3<Double>) -> Double { dot(a, a).squareRoot() }

    static func overlaps(_ aMin: SIMD3<Double>, _ aMax: SIMD3<Double>, _ bMin: SIMD3<Double>, _ bMax: SIMD3<Double>) -> Bool {
        all(aMin .<= bMax) && all(bMin .<= aMax)
    }

    /// The point of triangle abc nearest p (Ericson, Real-Time Collision Detection 5.1.5).
    static func closestPoint(on t: CollisionTriangle, to p: SIMD3<Double>) -> SIMD3<Double> {
        let a = t.a, b = t.b, c = t.c
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = dot(ab, ap), d2 = dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = dot(ab, bp), d4 = dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = dot(ab, cp), d6 = dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
        }
        let denom = 1 / (va + vb + vc)
        return a + ab * (vb * denom) + ac * (vc * denom)
    }

    /// The nearest points of segments p1q1 and p2q2 (Ericson 5.1.9).
    static func closestPoints(_ p1: SIMD3<Double>, _ q1: SIMD3<Double>, _ p2: SIMD3<Double>, _ q2: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = dot(d1, d1), e = dot(d2, d2), f = dot(d2, r)
        let eps = 1e-12
        var s = 0.0, t = 0.0
        if a <= eps && e <= eps { return (p1, p2) }
        if a <= eps {
            t = min(max(f / e, 0), 1)
        } else {
            let c = dot(d1, r)
            if e <= eps {
                s = min(max(-c / a, 0), 1)
            } else {
                let b = dot(d1, d2)
                let denom = a * e - b * b
                s = denom != 0 ? min(max((b * f - c * e) / denom, 0), 1) : 0
                t = (b * s + f) / e
                if t < 0 {
                    t = 0
                    s = min(max(-c / a, 0), 1)
                } else if t > 1 {
                    t = 1
                    s = min(max((b - c) / a, 0), 1)
                }
            }
        }
        return (p1 + d1 * s, p2 + d2 * t)
    }

    /// How far along a ray (unit `d`) it enters the box, if it does.
    static func rayBoxEntry(_ o: SIMD3<Double>, _ d: SIMD3<Double>, _ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> Double? {
        var near = 0.0, far = Double.infinity
        for i in 0 ..< 3 {
            if abs(d[i]) < 1e-12 {
                if o[i] < lo[i] || o[i] > hi[i] { return nil }
                continue
            }
            var t0 = (lo[i] - o[i]) / d[i], t1 = (hi[i] - o[i]) / d[i]
            if t0 > t1 { swap(&t0, &t1) }
            near = max(near, t0)
            far = min(far, t1)
            if near > far { return nil }
        }
        return near
    }

    /// Where segment pq passes through the triangle, from either side, if it does.
    static func intersection(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ t: CollisionTriangle) -> SIMD3<Double>? {
        let d = q - p
        let denom = dot(t.normal, d)
        guard abs(denom) > 1e-12 else { return nil }
        let s = dot(t.normal, t.a - p) / denom
        guard s >= 0, s <= 1 else { return nil }
        let x = p + d * s
        let c0 = dot(cross(t.b - t.a, x - t.a), t.normal)
        let c1 = dot(cross(t.c - t.b, x - t.b), t.normal)
        let c2 = dot(cross(t.a - t.c, x - t.c), t.normal)
        return c0 >= 0 && c1 >= 0 && c2 >= 0 ? x : nil
    }

    /// The nearest points of segment pq and the triangle: on the segment, then on the triangle.
    static func closestPoints(segment p: SIMD3<Double>, _ q: SIMD3<Double>, triangle t: CollisionTriangle) -> (SIMD3<Double>, SIMD3<Double>) {
        if let x = intersection(p, q, t) { return (x, x) }
        var best = (p, closestPoint(on: t, to: p))
        var bestDistance = length(best.0 - best.1)
        func consider(_ pair: (SIMD3<Double>, SIMD3<Double>)) {
            let d = length(pair.0 - pair.1)
            if d < bestDistance { best = pair; bestDistance = d }
        }
        consider((q, closestPoint(on: t, to: q)))
        consider(closestPoints(p, q, t.a, t.b))
        consider(closestPoints(p, q, t.b, t.c))
        consider(closestPoints(p, q, t.c, t.a))
        return best
    }

    /// Height of the triangle's plane above (x, y), when (x, y) is inside it seen from above.
    static func heightOf(_ t: CollisionTriangle, x: Double, y: Double) -> Double? {
        guard abs(t.normal.z) > 1e-9 else { return nil }
        let p = SIMD2(x, y)
        let a = SIMD2(t.a.x, t.a.y), b = SIMD2(t.b.x, t.b.y), c = SIMD2(t.c.x, t.c.y)
        func edge(_ u: SIMD2<Double>, _ v: SIMD2<Double>) -> Double { (v.x - u.x) * (p.y - u.y) - (v.y - u.y) * (p.x - u.x) }
        let e0 = edge(a, b), e1 = edge(b, c), e2 = edge(c, a)
        let inside = (e0 >= 0 && e1 >= 0 && e2 >= 0) || (e0 <= 0 && e1 <= 0 && e2 <= 0)
        guard inside else { return nil }
        // On the plane n · (x - a) = 0.
        return t.a.z - (t.normal.x * (x - t.a.x) + t.normal.y * (y - t.a.y)) / t.normal.z
    }
}

/// Something to find solid triangles in: the whole world, or a region of it taken once.
public protocol CollisionQuery: AnyObject {
    /// The solid triangles that may touch the box from `lo` to `hi`, other than `excluding`'s.
    func triangles(from lo: SIMD3<Double>, to hi: SIMD3<Double>, excluding: UID?) -> [CollisionTriangle]
}

extension CollisionWorld: CollisionQuery {}

extension CollisionQuery {
    /// The solid triangles that may touch the box from `lo` to `hi`.
    public func triangles(from lo: SIMD3<Double>, to hi: SIMD3<Double>) -> [CollisionTriangle] {
        triangles(from: lo, to: hi, excluding: nil)
    }
}

/// The solid triangles in a box, taken from the world once and then asked many times: a
/// vehicle's springs and bumpers look several times a substep, and going to the world each
/// time cost a motorbike the whole frame. Kept in a fine grid, so each small look sees only
/// the few triangles near it. A query reaching outside the box goes to the world.
public final class CollisionRegion: CollisionQuery {
    public let lo: SIMD3<Double>
    public let hi: SIMD3<Double>
    public let triangles: [CollisionTriangle]
    public let world: CollisionWorld
    private let excluding: UID?
    /// Triangle indices by cell of `cellSize`, counted from `lo`.
    private var cells: [SIMD2<Int32>: [Int32]] = [:]
    /// Seen marks for queries over several cells (current when equal to `generation`).
    private var marks: [UInt32]
    private var generation: UInt32 = 0
    static let cellSize: Double = 0.5

    /// Leaves out `excluding`'s triangles (the vehicle asking).
    public init(_ world: CollisionWorld, from lo: SIMD3<Double>, to hi: SIMD3<Double>, excluding: UID? = nil) {
        self.world = world
        self.lo = lo
        self.hi = hi
        self.excluding = excluding
        triangles = world.triangles(from: lo, to: hi, excluding: excluding)
        marks = [UInt32](repeating: 0, count: triangles.count)
        for (i, t) in triangles.enumerated() {
            let c0 = cell(pointwiseMax(t.boundsMin, lo)), c1 = cell(pointwiseMin(t.boundsMax, hi))
            guard c0.x <= c1.x, c0.y <= c1.y else { continue }
            for x in c0.x ... c1.x {
                for y in c0.y ... c1.y { cells[SIMD2(x, y), default: []].append(Int32(i)) }
            }
        }
    }

    private func cell(_ p: SIMD3<Double>) -> SIMD2<Int32> {
        SIMD2(Int32(((p.x - lo.x) / Self.cellSize).rounded(.down)), Int32(((p.y - lo.y) / Self.cellSize).rounded(.down)))
    }

    /// Whether the box is inside this region (for `excluding`, or for nobody's in particular).
    public func holds(from qlo: SIMD3<Double>, to qhi: SIMD3<Double>, excluding other: UID? = nil) -> Bool {
        all(qlo .>= lo) && all(qhi .<= hi) && (other == excluding || other == nil)
    }

    public func triangles(from qlo: SIMD3<Double>, to qhi: SIMD3<Double>, excluding other: UID?) -> [CollisionTriangle] {
        guard holds(from: qlo, to: qhi, excluding: other) else { return world.triangles(from: qlo, to: qhi, excluding: other) }
        var result: [CollisionTriangle] = []
        let c0 = cell(qlo), c1 = cell(qhi)
        let several = c0 != c1
        if several {
            generation &+= 1
            if generation == 0 {
                for i in marks.indices { marks[i] = 0 }
                generation = 1
            }
        }
        for x in c0.x ... c1.x {
            for y in c0.y ... c1.y {
                guard let list = cells[SIMD2(x, y)] else { continue }
                for i in list {
                    if several {
                        if marks[Int(i)] == generation { continue }
                        marks[Int(i)] = generation
                    }
                    let t = triangles[Int(i)]
                    if Geometry.overlaps(t.boundsMin, t.boundsMax, qlo, qhi) { result.append(t) }
                }
            }
        }
        return result
    }
}
