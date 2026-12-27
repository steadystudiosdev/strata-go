import Foundation

/// Lightmap texture coordinates for voxel objects: upstream glare-core `UVUnwrapper::build`,
/// with `ShelfPack` and the lightmap size from `WorldObject::getLightMapSideResForAABBWS`.
///
/// Voxel groups carry no lightmap coordinates. The lightmapper bot unwraps each one when it
/// bakes, and clients unwrap it again when they load it, so the layout has to come out the
/// same here as in the bot, float for float. The arithmetic below follows upstream's operation
/// for operation (its SSE vector maths, written out per component in the same order), and
/// ties in the packing order follow MSVC's `std::sort`, which the bot is built with (see
/// `MSVCSort`). Golden fixtures from the C++ check it (Tools/GoldenFixtures/build_unwrap.sh).
public enum LightmapUnwrap {
    /// A 4x4 matrix as upstream's `Matrix4f` keeps it: four columns.
    public struct Matrix: Sendable, Equatable {
        public var columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

        public init(_ c0: SIMD4<Float>, _ c1: SIMD4<Float>, _ c2: SIMD4<Float>, _ c3: SIMD4<Float>) {
            columns = (c0, c1, c2, c3)
        }

        public static func == (a: Matrix, b: Matrix) -> Bool {
            a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 && a.columns.3 == b.columns.3
        }

        /// Column-major floats.
        public var elements: [Float] {
            let c = columns
            return [c.0.x, c.0.y, c.0.z, c.0.w, c.1.x, c.1.y, c.1.z, c.1.w,
                    c.2.x, c.2.y, c.2.z, c.2.w, c.3.x, c.3.y, c.3.z, c.3.w]
        }

        /// `Matrix4f::mul3Vector`: the upper 3x3 times `v`, as ((c0 x + c1 y) + c2 z).
        func mul3Vector(_ v: V3) -> V3 {
            let c0 = columns.0, c1 = columns.1, c2 = columns.2
            return V3((c0.x * v.x + c1.x * v.y) + c2.x * v.z,
                      (c0.y * v.x + c1.y * v.y) + c2.y * v.z,
                      (c0.z * v.x + c1.z * v.y) + c2.z * v.z)
        }
    }

    /// The result of unwrapping: a lightmap coordinate for each corner of each triangle (three
    /// per triangle, in mesh order), and how many flat patches the mesh was cut into.
    public struct Result: Sendable, Equatable {
        public var uvs: [SIMD2<Float>]
        public var patchCount: Int
    }

    // MARK: Object transform and lightmap size

    /// Upstream `obToWorldMatrix(pos, axis, angle, scale)`: rotation about the normalised axis
    /// (`Matrix4f::rotationMatrix`), columns scaled, then the position (as float) in column 3.
    public static func obToWorld(position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float, scale: SIMD3<Float>) -> Matrix {
        let a = normalise(V3(axis.x, axis.y, axis.z))
        let cost = cos(angle), sint = sin(angle)
        let omc = 1 - cost
        let v1 = V3(a.x * omc, a.y * omc, a.z * omc) // unit_axis * (1 - cos)
        let vs = V3(a.x * sint, a.y * sint, a.z * sint) // unit_axis * sin
        // col0 = x * v1 + [cos, z sin, -y sin]
        let col0 = V3(a.x * v1.x + cost, a.x * v1.y + vs.z, a.x * v1.z + -vs.y)
        // col1 = y * v1 + [-z sin, cos, x sin]
        let col1 = V3(a.y * v1.x + -vs.z, a.y * v1.y + cost, a.y * v1.z + vs.x)
        // col2 = z * v1 + [y sin, -x sin, cos]
        let col2 = V3(a.z * v1.x + vs.y, a.z * v1.y + -vs.x, a.z * v1.z + cost)
        let s = useScale(scale)
        return Matrix(SIMD4(col0.x * s.x, col0.y * s.x, col0.z * s.x, 0),
                      SIMD4(col1.x * s.y, col1.y * s.y, col1.z * s.y, 0),
                      SIMD4(col2.x * s.z, col2.y * s.z, col2.z * s.z, 0),
                      SIMD4(Float(position.x), Float(position.y), Float(position.z), 1))
    }

    /// Upstream `getUseScale`: components smaller than 1e-6 in magnitude become 1e-6.
    static func useScale(_ s: SIMD3<Float>) -> SIMD3<Float> {
        let minScale: Float = 1.0e-6
        return SIMD3(abs(s.x) < minScale ? minScale : s.x,
                     abs(s.y) < minScale ? minScale : s.y,
                     abs(s.z) < minScale ? minScale : s.z)
    }

    /// Upstream `WorldObject::getLightMapSideResForAABBWS` of the object-space bounds
    /// transformed by `obToWorld` (`AABBox::transformedAABB`): the lightmap's width and height
    /// in pixels, from 64 to 2048.
    public static func sideResolution(boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>, obToWorld m: Matrix) -> Int {
        let (c0, c1, c2, c3) = m.columns
        func mul(_ c: SIMD4<Float>, _ s: Float) -> SIMD4<Float> { SIMD4(c.x * s, c.y * s, c.z * s, c.w * s) }
        func add(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> { SIMD4(a.x + b.x, a.y + b.y, a.z + b.z, a.w + b.w) }
        let lo = SIMD4<Float>(boundsMin.x, boundsMin.y, boundsMin.z, 1)
        let hi = SIMD4<Float>(boundsMax.x, boundsMax.y, boundsMax.z, 1)
        let c0Min = mul(c0, lo.x), c0Max = mul(c0, hi.x)
        let c1Min = mul(c1, lo.y), c1Max = mul(c1, hi.y)
        let c2Min = mul(c2, lo.z), c2Max = mul(c2, hi.z)
        var bmin = add(add(c0Min, c1Min), add(c2Min, c3))
        var bmax = bmin
        for p in [add(add(c0Min, c1Min), add(c2Max, c3)), add(add(c0Min, c1Max), add(c2Min, c3)),
                  add(add(c0Min, c1Max), add(c2Max, c3)), add(add(c0Max, c1Min), add(c2Min, c3)),
                  add(add(c0Max, c1Min), add(c2Max, c3)), add(add(c0Max, c1Max), add(c2Min, c3)),
                  add(add(c0Max, c1Max), add(c2Max, c3))] {
            bmin = SIMD4(sseMin(bmin.x, p.x), sseMin(bmin.y, p.y), sseMin(bmin.z, p.z), sseMin(bmin.w, p.w))
            bmax = SIMD4(sseMax(bmax.x, p.x), sseMax(bmax.y, p.y), sseMax(bmax.z, p.z), sseMax(bmax.w, p.w))
        }
        // AABBox::getSurfaceArea
        let d = SIMD3(bmax.x - bmin.x, bmax.y - bmin.y, bmax.z - bmin.z)
        let area = 2 * ((d.x * d.z + d.y * d.x) + d.z * d.y)

        let parcelW: Float = 20, parcelH: Float = 10
        let parcelA = parcelW * parcelW * 2 + parcelW * parcelH * 4
        let frac = area / parcelA
        let fullPixels: Float = 2048 * 2048
        let sideRes = (frac * fullPixels).squareRoot()
        guard sideRes.isFinite, sideRes < Float(Int32.max) else { return sideRes.isNaN ? 64 : 2048 }
        let truncated = Int(Int32(sideRes))
        let rounded = (truncated + 3) & ~3
        return min(max(rounded, 64), 2048)
    }

    /// `_mm_min_ps` / `_mm_max_ps`: the second operand when the comparison is false.
    private static func sseMin(_ a: Float, _ b: Float) -> Float { a < b ? a : b }
    private static func sseMax(_ a: Float, _ b: Float) -> Float { a > b ? a : b }

    // MARK: Unwrapping

    /// Lightmap coordinates for a voxel object, as upstream makes them when it loads one with a
    /// lightmap: three per triangle, in `mesh.triangles` order, rounded to half precision as
    /// upstream stores them.
    public static func voxelLightmapUVs(_ mesh: VoxelMesh, position: SIMD3<Double>, axis: SIMD3<Float>,
                                        angle: Float, scale: SIMD3<Float>) -> [SIMD2<Float>] {
        let m = obToWorld(position: position, axis: axis, angle: angle, scale: scale)
        let sideRes = sideResolution(boundsMin: mesh.boundsMin, boundsMax: mesh.boundsMax, obToWorld: m)
        let result = unwrap(positions: mesh.positions, triangles: mesh.triangles.map(\.indices),
                            obToWorld: m, normedMargin: 2 / Float(sideRes))
        return result.uvs.map { uv in
            SIMD2(HalfFloat.float(fromBits: HalfFloat.bits(from: uv.x)), HalfFloat.float(fromBits: HalfFloat.bits(from: uv.y)))
        }
    }

    /// Upstream `UVUnwrapper::build` for a triangle mesh without normals or texture
    /// coordinates, which is what voxel meshing makes. `normedMargin` is 2 pixels at the
    /// lightmap's size (2 / `sideResolution`).
    public static func unwrap(positions: [SIMD3<Float>], triangles: [(UInt32, UInt32, UInt32)],
                              obToWorld m: Matrix, normedMargin: Float) -> Result {
        let triCount = triangles.count
        guard triCount > 0 else { return Result(uvs: [], patchCount: 0) }
        func pos(_ i: UInt32) -> V3 { let p = positions[Int(i)]; return V3(p.x, p.y, p.z) }
        func corners(_ t: Int) -> (UInt32, UInt32, UInt32) { triangles[t] }
        func corner(_ t: Int, _ i: Int) -> UInt32 {
            let c = triangles[t]
            return i == 0 ? c.0 : (i == 1 ? c.1 : c.2)
        }

        // Adjacency: edges keyed by their end points (normals are all zero here), and
        // axis-aligned lines keyed by where they cross the plane of the other two axes.
        struct EdgeKey: Hashable { var a: SIMD3<UInt32>; var b: SIMD3<UInt32> }
        struct AlignedKey: Hashable { var start: SIMD3<UInt32>; var axis: Int }
        struct AdjacentRef { var poly: Int; var edge: Int }
        var edgeIndex: [EdgeKey: Int] = [:]
        edgeIndex.reserveCapacity(triCount * 2)
        var edgeAdjacent: [[Int]] = []
        var alignedIndex: [AlignedKey: Int] = [:]
        var alignedAdjacent: [[AdjacentRef]] = []
        var alignedAxis: [Int] = []
        var polyEdge = [SIMD3<Int32>](repeating: .zero, count: triCount)
        var polyAligned = [SIMD3<Int32>](repeating: .zero, count: triCount)

        for t in 0..<triCount {
            for i in 0..<3 {
                let i1 = (i + 1) % 3
                let pi = pos(corner(t, i)), pi1 = pos(corner(t, i1))
                let key = pi.lexicographicallyLess(pi1) ? EdgeKey(a: pi.bits, b: pi1.bits) : EdgeKey(a: pi1.bits, b: pi.bits)
                if let e = edgeIndex[key] {
                    edgeAdjacent[e].append(t)
                    polyEdge[t][i] = Int32(e)
                } else {
                    let e = edgeAdjacent.count
                    edgeAdjacent.append([t])
                    edgeIndex[key] = e
                    polyEdge[t][i] = Int32(e)
                }

                let v = V3(pi1.x - pi.x, pi1.y - pi.y, pi1.z - pi.z)
                var axis = -1
                if v.y == 0 && v.z == 0 { axis = 0 }
                else if v.x == 0 && v.z == 0 { axis = 1 }
                else if v.x == 0 && v.y == 0 { axis = 2 }
                if axis >= 0 {
                    var start = pi
                    start[axis] = 0
                    let akey = AlignedKey(start: start.bits, axis: axis)
                    let ref = AdjacentRef(poly: t, edge: i)
                    if let e = alignedIndex[akey] {
                        alignedAdjacent[e].append(ref)
                        polyAligned[t][i] = Int32(e)
                    } else {
                        let e = alignedAdjacent.count
                        alignedAdjacent.append([ref])
                        alignedAxis.append(axis)
                        alignedIndex[akey] = e
                        polyAligned[t][i] = Int32(e)
                    }
                } else {
                    polyAligned[t][i] = -1
                }
            }
        }

        func normal(_ t: Int) -> V3 {
            let c = corners(t)
            let p0 = pos(c.0), p1 = pos(c.1), p2 = pos(c.2)
            return normalise(cross(m.mul3Vector(p1 - p0), m.mul3Vector(p2 - p0)))
        }

        // Grow patches of adjacent polygons facing the same way.
        var processed = [Bool](repeating: false, count: triCount)
        var patchPolys: [[Int]] = []
        var vertUVs = [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)](repeating: (.zero, .zero, .zero), count: triCount)
        var stack: [Int] = []

        for initial in 0..<triCount where !processed[initial] {
            var polys: [Int] = []
            processed[initial] = true
            stack.removeAll(keepingCapacity: true)

            let c = corners(initial)
            let edge01 = m.mul3Vector(pos(c.1) - pos(c.0))
            let edge02 = m.mul3Vector(pos(c.2) - pos(c.0))
            let patchNormal = normalise(cross(edge01, edge02))
            let basisI = normalise(edge01)
            let basisJ = cross(patchNormal, basisI)

            stack.append(initial)
            while let t = stack.popLast() {
                var vertPos = (V3.zero, V3.zero, V3.zero)
                var uvs = (SIMD2<Float>.zero, SIMD2<Float>.zero, SIMD2<Float>.zero)
                for z in 0..<3 {
                    let p = pos(corner(t, z))
                    let w = m.mul3Vector(p)
                    let uv = SIMD2(dot(w, basisI), dot(w, basisJ))
                    switch z {
                    case 0: vertPos.0 = p; uvs.0 = uv
                    case 1: vertPos.1 = p; uvs.1 = uv
                    default: vertPos.2 = p; uvs.2 = uv
                    }
                }
                vertUVs[t] = uvs
                polys.append(t)

                for e in 0..<3 {
                    var foundAdjacent = false
                    for adj in edgeAdjacent[Int(polyEdge[t][e])] {
                        if adj == t || processed[adj] { continue }
                        if dot(patchNormal, normal(adj)) > 0.9 {
                            stack.append(adj)
                            processed[adj] = true
                            foundAdjacent = true
                        }
                    }
                    if !foundAdjacent {
                        let aligned = Int(polyAligned[t][e])
                        if aligned >= 0 {
                            let e1 = (e + 1) % 3
                            let ve = e == 0 ? vertPos.0 : (e == 1 ? vertPos.1 : vertPos.2)
                            let ve1 = e1 == 0 ? vertPos.0 : (e1 == 1 ? vertPos.1 : vertPos.2)
                            let axis = alignedAxis[aligned]
                            let edgeA = glareMin(ve[axis], ve1[axis])
                            let edgeB = glareMax(ve[axis], ve1[axis])
                            for ref in alignedAdjacent[aligned] {
                                let adj = ref.poly
                                if adj == t || processed[adj] { continue }
                                if dot(patchNormal, normal(adj)) > 0.9 {
                                    let z = ref.edge, z1 = (z + 1) % 3
                                    let vz = pos(corner(adj, z)), vz1 = pos(corner(adj, z1))
                                    let a = glareMin(vz[axis], vz1[axis])
                                    let b = glareMax(vz[axis], vz1[axis])
                                    if a < edgeB && b > edgeA {
                                        stack.append(adj)
                                        processed[adj] = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            patchPolys.append(polys)
        }

        // Patch bounds in patch space.
        var minBounds: [SIMD2<Float>] = []
        var maxBounds: [SIMD2<Float>] = []
        var rects: [ShelfPack.Rect] = []
        minBounds.reserveCapacity(patchPolys.count)
        for polys in patchPolys {
            var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
            for t in polys {
                let u = vertUVs[t]
                for uv in [u.0, u.1, u.2] {
                    lo = SIMD2(glareMin(lo.x, uv.x), glareMin(lo.y, uv.y))
                    hi = SIMD2(glareMax(hi.x, uv.x), glareMax(hi.y, uv.y))
                }
            }
            minBounds.append(lo)
            maxBounds.append(hi)
            rects.append(ShelfPack.Rect(w: hi.x - lo.x, h: hi.y - lo.y))
        }

        // Pack, leaving a margin around each patch.
        var sumA: Float = 0
        for r in rects { sumA += r.area }
        let maxX = sumA.squareRoot() * 1.2
        let useMargin = normedMargin * maxX
        for i in rects.indices {
            rects[i].w += 2 * useMargin
            rects[i].h += 2 * useMargin
        }
        ShelfPack.pack(&rects)
        for i in rects.indices {
            rects[i].w -= 2 * useMargin
            rects[i].h -= 2 * useMargin
            rects[i].pos.x += normedMargin
            rects[i].pos.y += normedMargin
        }

        // Patch space to the unit square.
        var out = [SIMD2<Float>](repeating: .zero, count: triCount * 3)
        for (i, polys) in patchPolys.enumerated() {
            let rect = rects[i]
            let swap: (Float, Float, Float, Float) = rect.rotated ? (0, 1, 1, 0) : (1, 0, 0, 1)
            let s: (Float, Float, Float, Float) = (rect.scale.x, 0, 0, rect.scale.y)
            // Matrix2 * Matrix2
            let e0 = s.0 * swap.0 + s.1 * swap.2
            let e1 = s.0 * swap.1 + s.1 * swap.3
            let e2 = s.2 * swap.0 + s.3 * swap.2
            let e3 = s.2 * swap.1 + s.3 * swap.3
            let lo = minBounds[i]
            for t in polys {
                let u = vertUVs[t]
                for (v, uv) in [u.0, u.1, u.2].enumerated() {
                    let p = SIMD2(uv.x - lo.x, uv.y - lo.y)
                    let x = (e0 * p.x + e1 * p.y) + rect.pos.x
                    let y = (e2 * p.x + e3 * p.y) + rect.pos.y
                    out[t * 3 + v] = SIMD2(x, y)
                }
            }
        }
        return Result(uvs: out, patchCount: patchPolys.count)
    }

    /// glare-core `myMin` / `myMax`.
    private static func glareMin(_ a: Float, _ b: Float) -> Float { a <= b ? a : b }
    private static func glareMax(_ a: Float, _ b: Float) -> Float { a >= b ? a : b }

    // MARK: Vector maths as upstream's Vec4f does it (w = 0)

    struct V3 {
        var x, y, z: Float
        init(_ x: Float, _ y: Float, _ z: Float) { self.x = x; self.y = y; self.z = z }
        static let zero = V3(0, 0, 0)
        static func - (a: V3, b: V3) -> V3 { V3(a.x - b.x, a.y - b.y, a.z - b.z) }
        subscript(i: Int) -> Float {
            get { i == 0 ? x : (i == 1 ? y : z) }
            set { if i == 0 { x = newValue } else if i == 1 { y = newValue } else { z = newValue } }
        }
        var bits: SIMD3<UInt32> { SIMD3(x.bitPattern, y.bitPattern, z.bitPattern) }
        /// Indigo `Vec3` `operator <`: x, then y, then z.
        func lexicographicallyLess(_ o: V3) -> Bool {
            if x < o.x { return true } else if x > o.x { return false }
            if y < o.y { return true } else if y > o.y { return false }
            return z < o.z
        }
    }

    /// `dot` (`_mm_dp_ps`): (x x' + y y') + (z z' + w w'), with w = 0.
    static func dot(_ a: V3, _ b: V3) -> Float {
        let xy = a.x * b.x + a.y * b.y
        let zw = a.z * b.z + 0
        return xy + zw
    }

    static func cross(_ a: V3, _ b: V3) -> V3 {
        V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    /// `a / a.length()`, dividing each component.
    static func normalise(_ a: V3) -> V3 {
        let l = dot(a, a).squareRoot()
        return V3(a.x / l, a.y / l, a.z / l)
    }
}

/// glare-core `ShelfPack::shelfPack`: packs rectangles onto shelves in the unit square,
/// largest area first.
enum ShelfPack {
    struct Rect {
        var w: Float
        var h: Float
        var pos = SIMD2<Float>.zero
        var scale = SIMD2<Float>.zero
        var rotated = false
        var originalIndex = 0
        var area: Float { w * h }
    }

    private struct Shelf {
        var topY: Float
        var height: Float
        var rightX: Float
    }

    static func pack(_ rectsInOut: inout [Rect]) {
        guard !rectsInOut.isEmpty else { return }
        var rects = rectsInOut
        for i in rects.indices { rects[i].originalIndex = i }
        MSVCSort.sort(&rects) { $0.area > $1.area }

        var sumA: Float = 0
        for r in rects { sumA += r.area }
        let maxX = sumA.squareRoot() * 1.2

        var shelves: [Shelf] = []
        for i in rects.indices {
            let rect = rects[i]
            var minLeftover = Float.infinity
            var best = 0
            var bestRotated = false
            for s in shelves.indices {
                if shelves[s].rightX + rect.w <= maxX {
                    let leftover = shelves[s].height - rect.h
                    if leftover >= 0 && leftover < minLeftover {
                        minLeftover = leftover
                        best = s
                        bestRotated = false
                    }
                }
                if shelves[s].rightX + rect.h <= maxX {
                    let leftover = shelves[s].height - rect.w
                    if leftover >= 0 && leftover < minLeftover {
                        minLeftover = leftover
                        best = s
                        bestRotated = true
                    }
                }
            }
            if minLeftover != .infinity {
                let width = bestRotated ? rect.h : rect.w
                rects[i].pos = SIMD2(shelves[best].rightX, shelves[best].topY)
                rects[i].rotated = bestRotated
                shelves[best].rightX += width
            } else {
                // A new shelf, with the rectangle's longer side along it.
                let w = rect.w >= rect.h ? rect.w : rect.h // myMax
                let h = rect.w <= rect.h ? rect.w : rect.h // myMin
                let top = shelves.last.map { $0.topY + $0.height } ?? 0
                shelves.append(Shelf(topY: top, height: h, rightX: w))
                rects[i].pos = SIMD2(0, top)
                rects[i].rotated = w != rect.w
            }
        }

        var maxRight: Float = 0
        for s in shelves { maxRight = maxRight >= s.rightX ? maxRight : s.rightX } // myMax
        let curY = shelves[shelves.count - 1].topY + shelves[shelves.count - 1].height
        for r in rects {
            let i = r.originalIndex
            rectsInOut[i].pos = SIMD2(r.pos.x / maxRight, r.pos.y / curY)
            rectsInOut[i].scale = SIMD2(1 / maxRight, 1 / curY)
            rectsInOut[i].rotated = r.rotated
        }
    }
}
