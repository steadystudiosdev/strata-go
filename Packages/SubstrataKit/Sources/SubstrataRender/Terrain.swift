import Foundation
import simd

/// The ground of a world, from its world settings: a grid of square sections, each with a
/// height map in metres and a mask map that says what grows where. After upstream's
/// `TerrainSystem` (`evalTerrainHeight`) and the TERRAIN part of its `phong_frag_shader`.
public struct TerrainMap: Sendable {
    public struct Section: Sendable {
        public var width: Int
        public var height: Int
        /// `width * height` heights in metres, top row first. The top row is the section's
        /// south edge: upstream reads row `ny * height` for a point `ny` of the way north.
        public var heights: [Float]
        public var maskWidth = 0
        public var maskHeight = 0
        /// RGBA8, rows as for `heights`. Blue is vegetation. Empty when the section has none.
        public var mask: [UInt8] = []
        /// Where trees may grow (upstream's tree mask map), one byte a pixel, rows as for
        /// `mask`. Trees are allowed where it is half or more. Empty when the section has none,
        /// which allows them everywhere.
        public var treeMaskWidth = 0
        public var treeMaskHeight = 0
        public var treeMask: [UInt8] = []

        public init(width: Int, height: Int, heights: [Float], maskWidth: Int = 0, maskHeight: Int = 0, mask: [UInt8] = [],
                    treeMaskWidth: Int = 0, treeMaskHeight: Int = 0, treeMask: [UInt8] = []) {
            self.width = width
            self.height = height
            self.heights = heights
            self.maskWidth = maskWidth
            self.maskHeight = maskHeight
            self.mask = mask
            self.treeMaskWidth = treeMaskWidth
            self.treeMaskHeight = treeMaskHeight
            self.treeMask = treeMask
        }
    }

    /// By section coordinates. Section (0, 0) is centred on the world's origin.
    public var sections: [SIMD2<Int32>: Section] = [:]
    public var sectionWidth: Float = 8192
    public var heightScale: Float = 1
    /// The height where there is no section.
    public var defaultZ: Float = 0
    public var waterZ: Float = -4
    public var hasWater = false

    public init() {}

    /// The level beaches are measured from: upstream's scene has water level 0 without water.
    var waterLevel: Float { hasWater ? waterZ : 0 }

    private func locate(_ x: Float, _ y: Float) -> (section: Section, u: Float, v: Float)? {
        guard sectionWidth > 0 else { return nil }
        let nx = x / sectionWidth + 0.5, ny = y / sectionWidth + 0.5
        let fx = nx.rounded(.down), fy = ny.rounded(.down)
        guard abs(fx) < 1e6, abs(fy) < 1e6, let section = sections[SIMD2(Int32(fx), Int32(fy))] else { return nil }
        return (section, nx - fx, ny - fy)
    }

    /// Reads a grid of `width * height` values at (u, v), each 0 to 1, between the four values
    /// around it. Upstream's own reading is a smoother one over sixteen.
    private static func sample(_ value: (Int) -> Float, width: Int, height: Int, u: Float, v: Float) -> Float {
        let px = u * Float(width), py = v * Float(height)
        let x0 = min(max(Int(px), 0), width - 1), y0 = min(max(Int(py), 0), height - 1)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let tx = min(max(px - Float(x0), 0), 1), ty = min(max(py - Float(y0), 0), 1)
        let a = value(y0 * width + x0), b = value(y0 * width + x1)
        let c = value(y1 * width + x0), d = value(y1 * width + x1)
        return (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
    }

    /// The ground's height at a point of the world, in metres.
    public func height(x: Float, y: Float) -> Float {
        guard let (section, u, v) = locate(x, y), section.width > 0, section.height > 0,
              section.heights.count >= section.width * section.height else { return defaultZ }
        let h = Self.sample({ section.heights[$0] }, width: section.width, height: section.height, u: u, v: v)
        return h.isFinite ? max(-100_000, h * heightScale) : defaultZ
    }

    /// The mask map's blue channel at a point, 0 to 1: how much the ground is vegetation.
    public func vegetationMask(x: Float, y: Float) -> Float {
        guard let (section, u, v) = locate(x, y), section.maskWidth > 0, section.maskHeight > 0,
              section.mask.count >= section.maskWidth * section.maskHeight * 4 else { return 0 }
        return Self.sample({ Float(section.mask[$0 * 4 + 2]) }, width: section.maskWidth, height: section.maskHeight, u: u, v: v) / 255
    }

    /// Whether trees may grow at a point, 0 to 1, from the tree mask map (upstream
    /// `TerrainSystem::evalTreeMask`). 1 where a section has no tree mask, or there is no
    /// section.
    public func treeMask(x: Float, y: Float) -> Float {
        guard let (section, u, v) = locate(x, y), section.treeMaskWidth > 0, section.treeMaskHeight > 0,
              section.treeMask.count >= section.treeMaskWidth * section.treeMaskHeight else { return 1 }
        return Self.sample({ Float(section.treeMask[$0]) }, width: section.treeMaskWidth, height: section.treeMaskHeight, u: u, v: v) / 255
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// What the ground is made of at a point `z` high whose normal has `normalZ` upwards: how
    /// much is vegetation, how much beach sand, and how much darker it is (wet sand at the
    /// water's edge, and deeper under water). Upstream decides these per pixel with noise; here
    /// they are smooth, for a mesh's vertices.
    public func surface(x: Float, y: Float, z: Float, normalZ: Float) -> SIMD3<Float> {
        let h = z - waterLevel
        let beachFactor = 1 - Self.smoothstep(0, 2, h)
        let vegetation = Self.smoothstep(0.45, 0.55, vegetationMask(x: x, y: y) - beachFactor)
        guard hasWater else { return SIMD3(vegetation, 0, 0) }
        // Beach top 3.5 m above the water, on ground that is not steep.
        let beach = (1 - Self.smoothstep(3.2, 3.7, h)) * Self.smoothstep(0.85, 0.95, normalZ) * (1 - vegetation)
        // Wet sand is half as bright. Under water the ground also fades with depth, which
        // upstream does with the water's absorption.
        let wet = h < -0.5 ? 1 : 1 - Self.smoothstep(0.1, 0.18, h)
        let deep = Self.smoothstep(0, 25, -h)
        return SIMD3(vegetation, beach, min(wet * 0.5 * beach + deep * 0.45, 0.95))
    }
}

/// Meshes of the ground. Coordinates are Substrata's (Z up), relative to `base`.
public enum TerrainMesh {
    /// The width in metres of one repeat of the sediment and vegetation textures: upstream
    /// scales the terrain's texture coordinates by `8 * 1024 / 4` over an 8192 m section.
    public static let detailTileSize: Float = 4

    /// A grid of `quadsX` by `quadsY` squares, `quadSize` wide, whose corner with the lowest x
    /// and y is at `minCorner` in the world. Squares whose middle is inside `hole` are left
    /// out, for a finer grid to fill. `skirt` hangs a wall that far down from the outer edge,
    /// to cover the cracks where a finer grid meets a coarser one.
    ///
    /// Positions are relative to (`base.x`, `base.y`, 0). Vertex colours carry
    /// `TerrainMap.surface`, as they are (not sRGB). Texture coordinates are world metres
    /// over `detailTileSize`, less a whole number of repeats so they stay small.
    public static func grid(map: TerrainMap, minCorner: SIMD2<Float>, quadSize: Float, quadsX: Int, quadsY: Int,
                            hole: (min: SIMD2<Float>, max: SIMD2<Float>)? = nil, skirt: Float = 0,
                            base: SIMD2<Float>) -> MeshData {
        var data = MeshData()
        guard quadsX > 0, quadsY > 0, quadSize > 0 else { return data }
        let columns = quadsX + 1, rows = quadsY + 1
        data.positions.reserveCapacity(columns * rows)
        var colours: [SIMD3<Float>] = []
        colours.reserveCapacity(columns * rows)
        // An even number of repeats, so the sand, whose tile is twice as wide, also lines up.
        let uvBase = (minCorner / (detailTileSize * 2)).rounded(.down) * 2
        var low = Float.greatestFiniteMagnitude, high = -Float.greatestFiniteMagnitude
        for j in 0..<rows {
            for i in 0..<columns {
                let x = minCorner.x + Float(i) * quadSize, y = minCorner.y + Float(j) * quadSize
                let z = map.height(x: x, y: y)
                // The slope from the heights one square either side.
                let dx = (map.height(x: x + quadSize, y: y) - map.height(x: x - quadSize, y: y)) / (2 * quadSize)
                let dy = (map.height(x: x, y: y + quadSize) - map.height(x: x, y: y - quadSize)) / (2 * quadSize)
                let normal = simd_normalize(SIMD3(-dx, -dy, 1))
                data.positions.append(SIMD3(x - base.x, y - base.y, z))
                data.normals.append(normal)
                data.uvs.append(SIMD2(x, y) / detailTileSize - uvBase)
                colours.append(map.surface(x: x, y: y, z: z, normalZ: normal.z))
                low = min(low, z)
                high = max(high, z)
            }
        }
        for j in 0..<quadsY {
            for i in 0..<quadsX {
                if let hole {
                    let middle = minCorner + SIMD2(Float(i) + 0.5, Float(j) + 0.5) * quadSize
                    if middle.x > hole.min.x, middle.x < hole.max.x, middle.y > hole.min.y, middle.y < hole.max.y { continue }
                }
                let a = UInt32(j * columns + i), b = a + 1, c = a + UInt32(columns), d = c + 1
                // Anticlockwise seen from above.
                data.indices += [a, b, d, a, d, c]
            }
        }
        if skirt > 0 {
            // The outer edge, in order round the grid.
            var edge: [Int] = []
            edge += (0..<columns).map { $0 }
            edge += (1..<rows).map { $0 * columns + quadsX }
            edge += (0..<quadsX).reversed().map { quadsY * columns + $0 }
            edge += (1..<quadsY).reversed().map { $0 * columns }
            let first = data.positions.count
            for index in edge {
                var p = data.positions[index]
                p.z -= skirt
                data.positions.append(p)
                data.normals.append(data.normals[index])
                data.uvs.append(data.uvs[index])
                colours.append(colours[index])
            }
            low -= skirt
            for k in 0..<edge.count {
                let next = (k + 1) % edge.count
                let a = UInt32(edge[k]), b = UInt32(edge[next]), c = UInt32(first + k), d = UInt32(first + next)
                // Both ways round, so the wall shows from either side.
                data.indices += [a, c, d, a, d, b, a, d, c, a, b, d]
            }
        }
        data.colours = colours
        data.coloursAreLinear = true
        data.lightmapUVs = snowAllowed(map: map, positions: data.positions)
        data.parts = [.init(indexStart: 0, indexCount: data.indices.count, materialIndex: 0)]
        data.boundsMin = SIMD3(minCorner.x - base.x, minCorner.y - base.y, low)
        data.boundsMax = SIMD3(minCorner.x - base.x + Float(quadsX) * quadSize, minCorner.y - base.y + Float(quadsY) * quadSize, high)
        return data
    }

    /// Where snow may lie on the ground, for its shader (uv1's x, 0 to 1): not more than 3 m
    /// under water, as upstream.
    static func snowAllowed(map: TerrainMap, positions: [SIMD3<Float>]) -> [SIMD2<Float>] {
        guard map.hasWater else { return Array(repeating: SIMD2(1, 0), count: positions.count) }
        return positions.map { $0.z < map.waterZ - 3 ? .zero : SIMD2(1, 0) }
    }

    /// A round piece of ground `radius` across from `centre`, for a model of the world on a
    /// table: `rings` circles of `segments` points out from the middle, and a wall from the
    /// rim down to `floor` (a height in the world), so it stands as a slab. Positions are
    /// relative to (`centre.x`, `centre.y`, 0); colours and texture coordinates as `grid`.
    public static func disc(map: TerrainMap, centre: SIMD2<Float>, radius: Float, rings: Int = 40, segments: Int = 96,
                            floor: Float) -> MeshData {
        var data = MeshData()
        guard rings > 0, segments >= 3, radius > 0 else { return data }
        var colours: [SIMD3<Float>] = []
        let uvBase = (centre / (detailTileSize * 2)).rounded(.down) * 2
        let step = radius / Float(rings)
        var low = Float.greatestFiniteMagnitude, high = -Float.greatestFiniteMagnitude
        func add(_ p: SIMD2<Float>) {
            let z = map.height(x: p.x, y: p.y)
            let dx = (map.height(x: p.x + step, y: p.y) - map.height(x: p.x - step, y: p.y)) / (2 * step)
            let dy = (map.height(x: p.x, y: p.y + step) - map.height(x: p.x, y: p.y - step)) / (2 * step)
            let normal = simd_normalize(SIMD3(-dx, -dy, 1))
            data.positions.append(SIMD3(p.x - centre.x, p.y - centre.y, z))
            data.normals.append(normal)
            data.uvs.append(p / detailTileSize - uvBase)
            colours.append(map.surface(x: p.x, y: p.y, z: z, normalZ: normal.z))
            low = min(low, z)
            high = max(high, z)
        }
        func direction(_ k: Int) -> SIMD2<Float> {
            let a = Float(k) / Float(segments) * 2 * .pi
            return SIMD2(cos(a), sin(a))
        }
        // The middle, then each ring anticlockwise from +x.
        add(centre)
        for ring in 1...rings {
            for k in 0..<segments { add(centre + direction(k) * step * Float(ring)) }
        }
        func index(_ ring: Int, _ k: Int) -> UInt32 { UInt32(1 + (ring - 1) * segments + k % segments) }
        for k in 0..<segments { data.indices += [0, index(1, k), index(1, k + 1)] }
        if rings > 1 {
            for ring in 1..<rings {
                for k in 0..<segments {
                    let a = index(ring, k), b = index(ring, k + 1), c = index(ring + 1, k), d = index(ring + 1, k + 1)
                    // Anticlockwise seen from above.
                    data.indices += [a, c, d, a, d, b]
                }
            }
        }
        // The wall: the rim again, then the same points down at the floor, facing out.
        let bottom = min(floor, low)
        let top = data.positions.count
        for k in 0..<segments {
            let rim = data.positions[Int(index(rings, k))]
            let out = SIMD3(direction(k), 0)
            data.positions.append(rim)
            data.normals.append(out)
            data.uvs.append(SIMD2(Float(k) / Float(segments) * 2 * .pi * radius / detailTileSize, rim.z / detailTileSize))
            colours.append(SIMD3(0, 0, 0.55))
        }
        for k in 0..<segments {
            let rim = data.positions[top + k]
            data.positions.append(SIMD3(rim.x, rim.y, bottom))
            data.normals.append(SIMD3(direction(k), 0))
            data.uvs.append(SIMD2(Float(k) / Float(segments) * 2 * .pi * radius / detailTileSize, bottom / detailTileSize))
            colours.append(SIMD3(0, 0, 0.55))
        }
        for k in 0..<segments {
            let a = UInt32(top + k), b = UInt32(top + (k + 1) % segments)
            let c = a + UInt32(segments), d = b + UInt32(segments)
            // Anticlockwise seen from outside.
            data.indices += [a, c, d, a, d, b]
        }
        low = min(low, bottom)
        data.colours = colours
        data.coloursAreLinear = true
        data.lightmapUVs = snowAllowed(map: map, positions: data.positions)
        data.parts = [.init(indexStart: 0, indexCount: data.indices.count, materialIndex: 0)]
        data.boundsMin = SIMD3(-radius, -radius, low)
        data.boundsMax = SIMD3(radius, radius, high)
        return data
    }

    /// One level of detail of the ground: where its grid is and how fine.
    public struct Level: Sendable, Equatable {
        public var minCorner: SIMD2<Float>
        public var quadSize: Float
        public var quadsX: Int
        public var quadsY: Int
        public var maxCorner: SIMD2<Float> { minCorner + SIMD2(Float(quadsX), Float(quadsY)) * quadSize }
    }

    /// The grids that cover the ground around `focus`, finest first: 8 m squares for 1 km
    /// around it (the height maps have a value every 8 m), 32 m squares for 4 km, and 128 m
    /// squares over all the sections. Each finer grid's edges lie on the next one's lines, and
    /// it only moves in steps of four of that grid's squares, so they meet without overlap.
    public static func levels(map: TerrainMap, focus: SIMD2<Float>) -> [Level] {
        func square(quadSize: Float, quads: Int, step: Float) -> Level {
            let centre = (focus / step).rounded(.toNearestOrAwayFromZero) * step
            return Level(minCorner: centre - SIMD2(repeating: Float(quads) * quadSize / 2), quadSize: quadSize, quadsX: quads, quadsY: quads)
        }
        var levels = [square(quadSize: 8, quads: 128, step: 128), square(quadSize: 32, quads: 128, step: 512)]
        if let first = map.sections.keys.first, map.sectionWidth > 0 {
            var low = first, high = first
            for key in map.sections.keys {
                low = SIMD2(min(low.x, key.x), min(low.y, key.y))
                high = SIMD2(max(high.x, key.x), max(high.y, key.y))
            }
            // Section (0, 0) is centred on the origin. Kept to a size a phone can hold.
            let minCorner = (SIMD2<Float>(Float(low.x), Float(low.y)) - 0.5) * map.sectionWidth
            let size = (SIMD2<Float>(Float(high.x - low.x), Float(high.y - low.y)) + 1) * map.sectionWidth
            let quadSize = max(128, (max(size.x, size.y) / 256 / 128).rounded(.up) * 128)
            let aligned = (minCorner / quadSize).rounded(.down) * quadSize
            levels.append(Level(minCorner: aligned, quadSize: quadSize,
                                quadsX: Int(((minCorner.x + size.x - aligned.x) / quadSize).rounded(.up)),
                                quadsY: Int(((minCorner.y + size.y - aligned.y) / quadSize).rounded(.up))))
        }
        return levels
    }
}
