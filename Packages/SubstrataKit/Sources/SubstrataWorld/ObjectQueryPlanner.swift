import SubstrataProtocol

/// Works out which parts of the world to ask the server for as the camera moves, like
/// upstream gui_client/ProximityLoader.cpp. The world is cut into 200 m cubes. On connect
/// the client asks for every cube within `loadDistance` of the camera with one
/// `queryObjectsInAABB`, and as the camera moves it asks for the cubes that came into range
/// with `queryObjects`.
///
/// With a long load distance the server would send the whole box in its own order, and the
/// objects around the camera could be the last to arrive: a run at parcel 1400 with 5 km
/// loaded still had none of the parcel's own objects after two and a half minutes. So the
/// first query covers only the columns of cubes near the camera, and the rest wait in
/// `pendingColumnCount` columns for `next(_:near:)` to hand out, nearest to wherever the
/// camera is by then.
///
/// Unlike upstream, a cube is asked for only once per connection. The server sends every
/// change to every client anyway, so asking again would only fetch objects we already have.
public struct ObjectQueryPlanner: Sendable {
    public let loadDistance: Double
    public let cellWidth: Double

    /// The first query reaches this far; further columns are asked for afterwards.
    public static let nearDistance: Double = 500
    /// Cubes along each side of a column asked for in one go.
    static let columnCells: Int32 = 3

    public private(set) var cameraPosition: SIMD3<Double>?
    private var queried: Set<SIMD3<Int32>> = []
    /// Boxes of cubes in range that haven't been asked for yet (lowest and highest cube).
    private var pending: [(lo: SIMD3<Int32>, hi: SIMD3<Int32>)] = []

    /// Columns still to ask for with `next(_:near:)`.
    public var pendingColumnCount: Int { pending.count }

    public init(loadDistance: Double, cellWidth: Double = WireProtocol.objectQueryCellWidth) {
        precondition(loadDistance > 0 && cellWidth > 0)
        self.loadDistance = loadDistance
        self.cellWidth = cellWidth
    }

    /// Number of cubes asked for so far.
    public var queriedCellCount: Int { queried.count }

    /// Forgets everything, for a new connection.
    public mutating func reset() {
        cameraPosition = nil
        queried = []
        pending = []
    }

    /// The first query after connecting.
    public mutating func start(at camera: SIMD3<Double>) -> ClientMessage {
        reset()
        cameraPosition = camera
        let (lo, hi) = cellRange(around: camera)
        var cells = Set<SIMD3<Int32>>()
        Self.forEachCell(lo, hi) { cells.insert($0) }
        queried = cells
        // Columns of 3 x 3 cubes, the full height of the box. Those within `nearDistance` of
        // the camera make one box, asked for now; the rest wait.
        let n = Self.columnCells
        func column(_ v: Int32) -> Int32 { v >= 0 ? v / n : -((-v + n - 1) / n) }
        let near = SIMD3<Double>(repeating: min(loadDistance, Self.nearDistance))
        let nearLo = cell(containing: camera - near), nearHi = cell(containing: camera + near)
        let nearColumns = (x: column(nearLo.x)...column(nearHi.x), y: column(nearLo.y)...column(nearHi.y))
        func clipped(_ cx: ClosedRange<Int32>, _ cy: ClosedRange<Int32>) -> (lo: SIMD3<Int32>, hi: SIMD3<Int32>) {
            (SIMD3(max(lo.x, cx.lowerBound * n), max(lo.y, cy.lowerBound * n), lo.z),
             SIMD3(min(hi.x, cx.upperBound * n + n - 1), min(hi.y, cy.upperBound * n + n - 1), hi.z))
        }
        for cy in column(lo.y)...column(hi.y) {
            for cx in column(lo.x)...column(hi.x) where !(nearColumns.x.contains(cx) && nearColumns.y.contains(cy)) {
                pending.append(clipped(cx...cx, cy...cy))
            }
        }
        let first = clipped(nearColumns.x, nearColumns.y)
        return query(first.lo, first.hi, camera: camera)
    }

    private func query(_ lo: SIMD3<Int32>, _ hi: SIMD3<Int32>, camera: SIMD3<Double>) -> ClientMessage {
        let w = Float(cellWidth)
        let lower = SIMD3<Float>(Float(lo.x), Float(lo.y), Float(lo.z)) * w
        let upper = SIMD3<Float>(Float(hi.x) + 1, Float(hi.y) + 1, Float(hi.z) + 1) * w
        return .queryObjectsInAABB(cameraPosition: camera, lower: lower, upper: upper)
    }

    /// Queries for up to `count` of the waiting columns, those nearest `camera` across the
    /// ground first. Call now and then until `pendingColumnCount` is 0.
    public mutating func next(_ count: Int, near camera: SIMD3<Double>) -> [ClientMessage] {
        guard count > 0, !pending.isEmpty else { return [] }
        func distanceSquared(_ box: (lo: SIMD3<Int32>, hi: SIMD3<Int32>)) -> Double {
            let x = (Double(box.lo.x) + Double(box.hi.x) + 1) / 2 * cellWidth - camera.x
            let y = (Double(box.lo.y) + Double(box.hi.y) + 1) / 2 * cellWidth - camera.y
            return x * x + y * y
        }
        // Furthest first, so the nearest come off the end.
        pending.sort { distanceSquared($0) > distanceSquared($1) }
        var messages: [ClientMessage] = []
        for _ in 0..<min(count, pending.count) {
            let box = pending.removeLast()
            messages.append(query(box.lo, box.hi, camera: camera))
        }
        return messages
    }

    /// Call when the camera moves. Returns a query for any cubes that came into range,
    /// nearest first, or nil if there are none.
    public mutating func move(to camera: SIMD3<Double>) -> ClientMessage? {
        guard let last = cameraPosition else { return start(at: camera) }
        // Upstream ignores moves of a metre or less.
        guard distance(last, camera) > 1 else { return nil }
        cameraPosition = camera

        let (lo, hi) = cellRange(around: camera)
        var cells: [SIMD3<Int32>] = []
        Self.forEachCell(lo, hi) { cells.append($0) }
        cells = cells.filter { queried.insert($0).inserted }
        guard !cells.isEmpty else { return nil }
        cells.sort { distanceSquared(to: $0, from: camera) < distanceSquared(to: $1, from: camera) }
        return .queryObjects(cameraPosition: camera, cells: cells)
    }

    /// The cube that contains a point (upstream `bucketIndicesForPoint`).
    public func cell(containing p: SIMD3<Double>) -> SIMD3<Int32> {
        SIMD3<Int32>(
            clamping((p.x / cellWidth).rounded(.down)),
            clamping((p.y / cellWidth).rounded(.down)),
            clamping((p.z / cellWidth).rounded(.down))
        )
    }

    private func cellRange(around p: SIMD3<Double>) -> (SIMD3<Int32>, SIMD3<Int32>) {
        let d = SIMD3<Double>(repeating: loadDistance)
        return (cell(containing: p - d), cell(containing: p + d))
    }

    private static func forEachCell(_ lo: SIMD3<Int32>, _ hi: SIMD3<Int32>, _ body: (SIMD3<Int32>) -> Void) {
        for z in lo.z...hi.z {
            for y in lo.y...hi.y {
                for x in lo.x...hi.x { body(SIMD3(x, y, z)) }
            }
        }
    }

    private func distanceSquared(to cell: SIMD3<Int32>, from p: SIMD3<Double>) -> Double {
        let centre = SIMD3<Double>(Double(cell.x) + 0.5, Double(cell.y) + 0.5, Double(cell.z) + 0.5) * cellWidth
        let d = centre - p
        return (d * d).sum()
    }
}

private func clamping(_ v: Double) -> Int32 {
    guard !v.isNaN else { return 0 }
    return Int32(max(Double(Int32.min), min(Double(Int32.max), v)))
}

private func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
    let d = a - b
    return (d * d).sum().squareRoot()
}
