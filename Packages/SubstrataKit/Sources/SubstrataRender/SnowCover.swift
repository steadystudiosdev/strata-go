import Foundation
import simd
import SubstrataProtocol
import SubstrataWorld

/// Snow lying on the ground, roofs and anything else that faces up, in worlds that switch it on
/// (upstream `WorldSettings::SNOW_COVER_FLAG`; falling snow is separate, `PrecipitationField`).
/// After the snow in upstream's `phong_frag_shader`: white where the normal's upwards part is
/// over 0.6, none under 0.56. The GPU decides that per pixel (`SnowMaterial`); this holds what
/// is worked out beforehand.
///
/// Not drawn: snow on trees' leaves, and upstream's grooves behind snowboards and footprints.
public enum SnowCover {
    /// Upstream's snow albedo, linear.
    public static let albedo: Float = 0.85
    /// The same as a material's colour, which is sRGB.
    static let colour = SIMD3<Float>(repeating: srgb(albedo))
    /// The normal's upwards part where snow begins, and where it is solid.
    static let edgeStart: Float = 0.56
    static let edgeEnd: Float = 0.6

    /// How much snow lies on a surface whose unit normal has `up` upwards, 0 to 1.
    public static func amount(up: Float) -> Float {
        guard up.isFinite else { return 0 }
        return TerrainMap.smoothstep(edgeStart, edgeEnd, up)
    }

    // MARK: - Objects

    /// Whether snow lies on an object: not on moving ones (upstream `updateDrawSnowForObject`:
    /// dynamic objects, which vehicles are, and ones that follow a path).
    public static func lies(on ob: WorldObject) -> Bool {
        !ob.isDynamic && FollowPath.of(ob) == nil
    }

    /// How a part of a mesh takes snow, from how much of it faces up. Most parts of a building
    /// are walls: those keep the materials they have, and cost nothing more.
    public enum Lie: UInt8, Sendable, Hashable {
        /// Nothing, or next to nothing, of the part faces up.
        case none
        /// Some of it does: drawn by a material that looks at each pixel's normal.
        case some
        /// Nearly all of it does: on a warm phone it can be drawn plain white, in RealityKit's
        /// cheap unlit material.
        case all

        /// From the share of a part's area that snow lies on.
        init(share: Float) {
            self = share < 0.05 ? .none : share < 0.85 ? .some : .all
        }
    }

    /// How snow lies on each of `mesh`'s materials. `up` is the world's up in the mesh's own
    /// coordinates (the object's rotation undone), and `scale` the object's scale. Undersides
    /// are left out of the share: a road is a slab whose underside nobody sees.
    public static func lie(on mesh: MeshData, up: SIMD3<Float>, scale: SIMD3<Float>) -> [Lie] {
        let count = max(mesh.materialCount, 1)
        var snowy = [Float](repeating: 0, count: count), seen = snowy
        let scale = SceneSpace.useScale(scale)
        let length = simd_length(up)
        let up = length > 1e-6 && length.isFinite ? up / length : SIMD3<Float>(0, 0, 1)
        let hasNormals = mesh.normals.count == mesh.positions.count
        for part in mesh.parts {
            let material = min(max(part.materialIndex, 0), count - 1)
            var i = part.indexStart
            let end = min(part.indexStart + part.indexCount, mesh.indices.count)
            while i + 2 < end {
                let a = Int(mesh.indices[i]), b = Int(mesh.indices[i + 1]), c = Int(mesh.indices[i + 2])
                i += 3
                let e1 = mesh.positions[b] - mesh.positions[a], e2 = mesh.positions[c] - mesh.positions[a]
                let area = simd_length(simd_cross(e1 * scale, e2 * scale))
                guard area.isFinite, area > 0 else { continue }
                var normal = SIMD3<Float>.zero
                if hasNormals { normal = mesh.normals[a] + mesh.normals[b] + mesh.normals[c] }
                if simd_length_squared(normal) < 1e-12 { normal = simd_cross(e1, e2) }
                normal /= scale
                let size = simd_length(normal)
                let facing = size > 1e-20 ? simd_dot(normal / size, up) : 0
                guard facing > -edgeStart else { continue }
                seen[material] += area
                snowy[material] += amount(up: facing) * area
            }
        }
        return (0..<count).map { Lie(share: seen[$0] > 0 ? snowy[$0] / seen[$0] : 0) }
    }

    // MARK: - The far city

    /// Lays snow on a chunk's mesh, whose colours are in its vertices (Z up). Before
    /// `ChunkMesh.bakeLight`, so the snow is lit with the rest.
    public static func lay(on data: inout MeshData) {
        guard var colours = data.colours, colours.count == data.normals.count else { return }
        for i in colours.indices {
            let snow = SIMD3<Float>(repeating: albedo)
            colours[i] += (snow - colours[i]) * amount(up: data.normals[i].z)
        }
        data.colours = colours
    }

    // MARK: - The snow picture

    /// How wide one repeat of the snow picture is, in metres (`SnowU` in the shader graphs).
    static let tile: Float = 24

    /// The snow's colour over `tile` metres of level ground, `size` by `size` grey pixels
    /// (sRGB), with the light and shade of its drifts and lumps in it.
    ///
    /// Upstream bends the surface's normal by the slope of a made-up height field, and lights
    /// that. The shader graphs would need a tangent space the meshes don't have, so the light on
    /// the bent normal, over the light on flat ground, goes in the colour: one picture to read
    /// in place of upstream's two, and nothing more to work out per pixel. The drifts (6 m
    /// across, 0.25 m high) and lumps (1.25 m, 0.12 m) are upstream's.
    ///
    /// `towardsSun` is in the scene (Y up). Columns run along the scene's x; the top row is the
    /// far end of its z, since the graphs count v from the bottom of a picture.
    static func picture(size: Int, towardsSun: SIMD3<Float>) -> [UInt8] {
        guard size > 0 else { return [] }
        let length = simd_length(towardsSun)
        let sun = length > 1e-6 && length.isFinite ? towardsSun / length : SIMD3<Float>(0, 1, 0)
        var heights = [Float](repeating: 0, count: size * size)
        // Upstream's height runs from 0 to 1 over the noise's -1 to 1, hence the halves.
        addNoise(to: &heights, size: size, cells: 4, height: 0.25 / 2)
        addNoise(to: &heights, size: size, cells: 19, height: 0.12 / 2)
        let step = 2 * tile / Float(size)
        let flat = BakedLight.sky + BakedLight.sun * max(sun.y, 0)
        var pixels = [UInt8](repeating: 0, count: size * size)
        for j in 0..<size {
            let above = (j + 1) % size * size, below = (j + size - 1) % size * size
            let row = (size - 1 - j) * size
            for i in 0..<size {
                let dx = (heights[j * size + (i + 1) % size] - heights[j * size + (i + size - 1) % size]) / step
                let dz = (heights[above + i] - heights[below + i]) / step
                let normal = simd_normalize(SIMD3(-dx, 1, -dz))
                let light = (BakedLight.sky + BakedLight.sun * max(simd_dot(normal, sun), 0)) / flat
                pixels[row + i] = UInt8((srgb(min(albedo * light, 1)) * 255).rounded())
            }
        }
        return pixels
    }

    /// Adds gradient noise that repeats over the picture: `cells` hills across, then finer
    /// layers, each half as high, for as long as a hill covers a few pixels.
    private static func addNoise(to heights: inout [Float], size: Int, cells: Int, height: Float) {
        var cells = cells, height = height
        while cells * 4 <= size {
            let slopes: [SIMD2<Float>] = (0..<cells * cells).map { n in
                let angle = Float(hash(UInt32(n), UInt32(cells))) / Float(UInt32.max) * 2 * .pi
                return SIMD2(cos(angle), sin(angle))
            }
            let scale = Float(cells) / Float(size)
            for j in 0..<size {
                let y = (Float(j) + 0.5) * scale
                let y0 = min(Int(y), cells - 1), fy = y - Float(y0)
                let low = y0 * cells, high = (y0 + 1) % cells * cells
                let sy = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
                for i in 0..<size {
                    let x = (Float(i) + 0.5) * scale
                    let x0 = min(Int(x), cells - 1), fx = x - Float(x0)
                    let x1 = (x0 + 1) % cells
                    let sx = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
                    let a = simd_dot(slopes[low + x0], SIMD2(fx, fy)), b = simd_dot(slopes[low + x1], SIMD2(fx - 1, fy))
                    let c = simd_dot(slopes[high + x0], SIMD2(fx, fy - 1)), d = simd_dot(slopes[high + x1], SIMD2(fx - 1, fy - 1))
                    let bottom = a + (b - a) * sx, top = c + (d - c) * sx
                    heights[j * size + i] += (bottom + (top - bottom) * sy) * height
                }
            }
            cells *= 2
            height /= 2
        }
    }

    private static func hash(_ n: UInt32, _ seed: UInt32) -> UInt32 {
        var h = n &* 0x9E37_79B1 ^ seed &* 0x85EB_CA77
        h = (h ^ (h >> 15)) &* 0xC2B2_AE3D
        h = (h ^ (h >> 13)) &* 0x27D4_EB2F
        return h ^ (h >> 16)
    }

    private static func srgb(_ c: Float) -> Float {
        c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}
