import simd

/// Where the world's trees stand: upstream's `TerrainScattering` (large tree chunks), which
/// scatters elm trees over the ground wherever the terrain's mask map says vegetation (the
/// mountains) or a "biome: park" object lies (the parks between neighbourhoods), unless the
/// tree mask map says no. Trees are not world objects: every client works them out the same
/// way from the same seeds, so this matches desktop tree for tree.
public enum TreeScatter {
    /// Upstream `LARGE_TREE_CHUNK_W`: trees are worked out a square of this many metres at a time.
    public static let chunkWidth: Float = 256
    /// Trees a square metre (upstream `makeTreeChunk`).
    public static let density: Float = 0.005
    public static let baseScale: Float = 3
    /// How evenly they are spread: candidates closer than a minimum distance are dropped.
    static let evenness: Float = 0.6
    /// Upstream draws a tree's imposter `scale * 4.5` high and 0.64 times as wide.
    public static let imposterHeightPerScale: Float = 4.5
    public static let imposterWidthOverHeight: Float = 0.64

    public struct Tree: Sendable, Equatable {
        /// World position of the foot of the trunk (Substrata, Z up).
        public var position: SIMD3<Float>
        /// How many times the elm model's size.
        public var scale: Float
    }

    /// The trees in chunk (`x`, `y`), the square from (`x`, `y`) × `chunkWidth` (upstream
    /// `buildVegLocationInfo`, with the same random numbers, in the same order).
    public static func trees(chunkX: Int32, chunkY: Int32, map: TerrainMap, parks: ParkMask?) -> [Tree] {
        var rng = PCG32(state: UInt64(bitPattern: Int64(chunkX)), sequence: UInt64(bitPattern: Int64(chunkY)))
        let area = chunkWidth * chunkWidth
        let overscatter = 1 + 3 * evenness * evenness
        let n = Int((area * density * overscatter).rounded(.up))
        let cellWidth = 2 / density.squareRoot()
        let minDistance = 0.7 * evenness.squareRoot() / density.squareRoot()
        let minDistance2 = minDistance * minDistance
        // Accepted points, by cell of a grid `cellWidth` wide.
        var grid: [SIMD2<Int32>: [SIMD2<Float>]] = [:]
        var out: [Tree] = []
        for _ in 0..<n {
            let u = rng.unitRandom(), v = rng.unitRandom()
            let p = SIMD2((Float(chunkX) + u) * chunkWidth, (Float(chunkY) + v) * chunkWidth)
            var vegetation = map.vegetationMask(x: p.x, y: p.y)
            if let parks, parks.contains(p) { vegetation = 1 }
            guard vegetation >= 0.5, map.treeMask(x: p.x, y: p.y) >= 0.5 else { continue }
            // Upstream compares in chunk-local cells hashed into a table; a dictionary of
            // the same cells finds the same neighbours.
            let lo = SIMD2<Int32>(Int32(((p.x - minDistance) / cellWidth).rounded(.towardZero)),
                                  Int32(((p.y - minDistance) / cellWidth).rounded(.towardZero)))
            let hi = SIMD2<Int32>(Int32(((p.x + minDistance) / cellWidth).rounded(.towardZero)),
                                  Int32(((p.y + minDistance) / cellWidth).rounded(.towardZero)))
            var tooClose = false
            search: for cy in lo.y...hi.y {
                for cx in lo.x...hi.x {
                    for q in grid[SIMD2(cx, cy)] ?? [] where simd_distance_squared(q, p) < minDistance2 {
                        tooClose = true
                        break search
                    }
                }
            }
            if tooClose { continue }
            let cell = SIMD2<Int32>(Int32((p.x / cellWidth).rounded(.towardZero)), Int32((p.y / cellWidth).rounded(.towardZero)))
            grid[cell, default: []].append(p)
            let f = rng.unitRandom() * rng.unitRandom() * rng.unitRandom()
            let z = map.height(x: p.x, y: p.y)
            out.append(Tree(position: SIMD3(p.x, p.y, z), scale: baseScale + f * baseScale / 3))
        }
        return out
    }

    /// Upstream's per-tree leaf colour factor, 0.7 to 1 in each channel, from the tree's position
    /// (`treeColourFactor`, the same in its imposter shader).
    public static func colourFactor(_ position: SIMD3<Float>) -> SIMD3<Float> {
        let h = lowbias32(position.x.bitPattern ^ lowbias32(position.y.bitPattern))
        return SIMD3(0.7 + Float(h & 0x3FF) * (0.3 / 1023),
                     0.7 + Float((h >> 10) & 0x3FF) * (0.3 / 1023),
                     0.7 + Float((h >> 20) & 0x3FF) * (0.3 / 1023))
    }

    /// A number 0 to 1 from the tree's position, for choices that should not change as it is
    /// worked out again (its turn about the trunk, its colour group).
    public static func unitHash(_ position: SIMD3<Float>, salt: UInt32 = 0) -> Float {
        let seed = (position.x.bitPattern &+ (0x9E37_79B9 &* salt)) ^ lowbias32(position.y.bitPattern)
        return Float(lowbias32(seed) >> 8) / Float(1 << 24)
    }

    /// See https://nullprogram.com/blog/2018/07/31/ (lowbias32).
    static func lowbias32(_ v: UInt32) -> UInt32 {
        var x = v
        x ^= x >> 16
        x = x &* 0x7feb_352d
        x ^= x >> 15
        x = x &* 0x846c_a68b
        x ^= x >> 16
        return x
    }

    /// Which of the four pictures in upstream's elm imposter texture (0 lit from behind, 1 from
    /// the front, 2 from the left, 3 from the right) to show for a tree seen from `camera`
    /// with the sun towards `towardsSun`. Upstream blends the two nearest per pixel
    /// (`imposter_frag_shader`); this takes the nearer of them, once per tree.
    public static func sprite(tree: SIMD2<Float>, camera: SIMD2<Float>, towardsSun: SIMD2<Float>) -> Int {
        let d = tree - camera
        guard simd_length_squared(d) > 1e-6, simd_length_squared(towardsSun) > 1e-12 else { return 1 }
        let forward = simd_normalize(d), sun = simd_normalize(towardsSun)
        let right = SIMD2(forward.y, -forward.x)
        let r = simd_dot(right, sun)
        let backlit = simd_dot(forward, sun) > 0
        let side = r > 0 ? 3 : 2
        let facing = backlit ? 0 : 1
        // Upstream: mix(side, facing, 1 - |r|).
        return 1 - abs(r) > 0.5 ? facing : side
    }
}

/// The parks between neighbourhoods: the ground covered by objects whose content starts with
/// "biome: park", as seen from above. Upstream draws those objects into a 0.5 m mask over the
/// middle 2 km of the world (eight by eight squares of 256 m round the origin) and lets trees
/// grow on it as on vegetation.
public struct ParkMask: Sendable, Equatable {
    /// Upstream `detail_mask_map_width_m` and its 512 pixels.
    public static let sectionWidth: Float = 256
    public static let sectionPixels = 512
    /// Upstream `DETAIL_MASK_MAP_SECTION_RES`.
    public static let sections = 8

    /// One bit a pixel, by section index; only sections with a park in them.
    private var bits: [Int: [UInt64]] = [:]

    public init() {}

    public var isEmpty: Bool { bits.isEmpty }

    /// Whether `content` makes an object a park (upstream `hasPrefix(ob->content, "biome: park")`).
    public static func isPark(content: String) -> Bool { content.hasPrefix("biome: park") }

    private static var pixelSize: Float { sectionWidth / Float(sectionPixels) }
    private static var minCorner: Float { -Float(sections / 2) * sectionWidth }

    /// The pixel at world point `p` (column, row over the whole mask), or nil off it.
    private static func pixel(_ p: SIMD2<Float>) -> SIMD2<Int>? {
        let size = sections * sectionPixels
        let fx = ((p.x - minCorner) / pixelSize).rounded(.down), fy = ((p.y - minCorner) / pixelSize).rounded(.down)
        guard fx >= 0, fy >= 0, fx < Float(size), fy < Float(size) else { return nil }
        return SIMD2(Int(fx), Int(fy))
    }

    public func contains(_ p: SIMD2<Float>) -> Bool {
        guard !bits.isEmpty, let px = Self.pixel(p) else { return false }
        let section = (px.y / Self.sectionPixels) * Self.sections + px.x / Self.sectionPixels
        guard let words = bits[section] else { return false }
        let i = (px.y % Self.sectionPixels) * Self.sectionPixels + px.x % Self.sectionPixels
        return words[i >> 6] & (1 << UInt64(i & 63)) != 0
    }

    private mutating func set(column x: Int, row y: Int) {
        let section = (y / Self.sectionPixels) * Self.sections + x / Self.sectionPixels
        let i = (y % Self.sectionPixels) * Self.sectionPixels + x % Self.sectionPixels
        bits[section, default: [UInt64](repeating: 0, count: Self.sectionPixels * Self.sectionPixels / 64)][i >> 6] |= 1 << UInt64(i & 63)
    }

    /// Marks the pixels whose middles a triangle (world x and y) covers, as upstream's
    /// top-down drawing of the object does.
    public mutating func fill(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) {
        let size = Self.sections * Self.sectionPixels
        let lo = simd_min(a, simd_min(b, c)), hi = simd_max(a, simd_max(b, c))
        let x0 = max(Int(((lo.x - Self.minCorner) / Self.pixelSize - 0.5).rounded(.up)), 0)
        let y0 = max(Int(((lo.y - Self.minCorner) / Self.pixelSize - 0.5).rounded(.up)), 0)
        let x1 = min(Int(((hi.x - Self.minCorner) / Self.pixelSize - 0.5).rounded(.down)), size - 1)
        let y1 = min(Int(((hi.y - Self.minCorner) / Self.pixelSize - 0.5).rounded(.down)), size - 1)
        guard x0 <= x1, y0 <= y1 else { return }
        func edge(_ p: SIMD2<Float>, _ q: SIMD2<Float>, _ r: SIMD2<Float>) -> Float {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        let area = edge(a, b, c)
        guard abs(area) > 1e-9 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let p = SIMD2(Self.minCorner + (Float(x) + 0.5) * Self.pixelSize, Self.minCorner + (Float(y) + 0.5) * Self.pixelSize)
                let w0 = edge(b, c, p), w1 = edge(c, a, p), w2 = edge(a, b, p)
                let inside = area > 0 ? (w0 >= 0 && w1 >= 0 && w2 >= 0) : (w0 <= 0 && w1 <= 0 && w2 <= 0)
                if inside { set(column: x, row: y) }
            }
        }
    }

    /// Marks the ground under a mesh placed by `transform` (object to world, Z up).
    public mutating func fill(positions: [SIMD3<Float>], indices: [UInt32], transform: simd_float4x4) {
        let world = positions.map { p -> SIMD2<Float> in
            let w = transform * SIMD4(p, 1)
            return SIMD2(w.x, w.y)
        }
        var k = 0
        while k + 2 < indices.count {
            let i = Int(indices[k]), j = Int(indices[k + 1]), l = Int(indices[k + 2])
            if i < world.count, j < world.count, l < world.count { fill(world[i], world[j], world[l]) }
            k += 3
        }
    }
}

/// PCG random numbers (glare-core `PCG32`), so trees land where upstream puts them.
struct PCG32 {
    private var state: UInt64 = 0
    private var inc: UInt64

    init(state initState: UInt64, sequence: UInt64) {
        inc = (sequence << 1) | 1
        _ = nextUInt()
        state = state &+ initState
        _ = nextUInt()
    }

    mutating func nextUInt() -> UInt32 {
        let old = state
        state = old &* 0x5851_f42d_4c95_7f2d &+ inc
        let xorshifted = UInt32(truncatingIfNeeded: ((old >> 18) ^ old) >> 27)
        let rot = UInt32(truncatingIfNeeded: old >> 59)
        return (xorshifted >> rot) | (xorshifted << ((~rot &+ 1) & 31))
    }

    /// 0 up to 1 (glare `unitRandom`: the top 23 bits as a float's fraction).
    mutating func unitRandom() -> Float {
        Float(bitPattern: (nextUInt() >> 9) | 0x3f80_0000) - 1
    }
}
