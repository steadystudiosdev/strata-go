import Foundation
import simd

/// The sky as a picture: blue fading to a pale horizon, with thin clouds. After the sky part
/// of upstream's `env_frag_shader.glsl` and `getCloudFrac`, which lay a noise pattern on a
/// level sheet 1 km up (cumulus) and another 6 km up (cirrus). Upstream draws them each
/// frame and lets them drift; here they are painted once, onto the inside of a dome.
public enum CloudSky {
    /// sRGB, 0 to 1. Measured from the desktop client's sky on the main world.
    public static let zenith = clearSky[clearSky.count - 1].colour
    public static let horizon = clearSky[0].colour

    /// The clear sky's colour by height above the horizon in degrees, sRGB 0 to 255, read off
    /// a desktop screenshot of the sea (taking its view to be 60° tall). Red falls away quickly
    /// above the horizon while green and blue hold, which one fade between two colours cannot
    /// do: with one, the phone's sky at 13° was (133, 159, 184) where desktop's is
    /// (140, 172, 195). The screenshot stops at 35°; straight up is a guess that carries on.
    static let clearSky: [(degrees: Float, colour: SIMD3<Float>)] = [
        (0, SIMD3(186, 190, 195) / 255), (2.5, SIMD3(177, 190, 198) / 255), (6.5, SIMD3(159, 185, 200) / 255),
        (13, SIMD3(140, 172, 195) / 255), (19.5, SIMD3(109, 154, 188) / 255), (25, SIMD3(100, 144, 181) / 255),
        (31, SIMD3(91, 134, 175) / 255), (35, SIMD3(89, 129, 170) / 255), (90, SIMD3(66, 106, 158) / 255),
    ]

    /// The clear sky's colour where `up` is the sine of the height above the horizon.
    public static func clearSkyColour(up: Float) -> SIMD3<Float> {
        let degrees = asin(min(max(up, 0), 1)) * 180 / Float.pi
        for i in 1..<clearSky.count where degrees <= clearSky[i].degrees {
            let low = clearSky[i - 1], high = clearSky[i]
            return low.colour + (high.colour - low.colour) * ((degrees - low.degrees) / (high.degrees - low.degrees))
        }
        return zenith
    }
    public static let cloud = SIMD3<Float>(0.93, 0.94, 0.95)

    /// Upstream's `fbm_tex`: Perlin noise in octaves, repeating, with values from 0 to 1.
    public struct Noise: Sendable {
        public let size: Int
        let values: [Float]

        public init(size: Int = 512, octaves: Int = 7) {
            self.size = size
            var values = [Float](repeating: 0, count: size * size)
            for y in 0..<size {
                for x in 0..<size {
                    let px = Float(x) * 4 / Float(size), py = Float(y) * 4 / Float(size)
                    var sum: Float = 0, scale: Float = 1, weight: Float = 1
                    var period = 4
                    for _ in 0..<octaves {
                        sum += weight * Self.perlin(px * scale, py * scale, period: period)
                        scale *= 2
                        weight *= 0.5
                        period *= 2
                    }
                    values[y * size + x] = min(max(0.5 + 0.5 * sum, 0), 1)
                }
            }
            self.values = values
        }

        /// A unit vector for a grid point, the same every time.
        static func gradient(_ ix: Int, _ iy: Int) -> SIMD2<Float> {
            var h = UInt32(truncatingIfNeeded: ix) &* 374_761_393 &+ UInt32(truncatingIfNeeded: iy) &* 668_265_263
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h ^= h >> 16
            let angle = Float(h) / 4_294_967_296 * 2 * Float.pi
            return SIMD2(cos(angle), sin(angle))
        }

        /// Perlin noise that repeats every `period` cells. About -1 to 1.
        static func perlin(_ x: Float, _ y: Float, period: Int) -> Float {
            let x0 = x.rounded(.down), y0 = y.rounded(.down)
            let fx = x - x0, fy = y - y0
            let ix = ((Int(x0) % period) + period) % period, iy = ((Int(y0) % period) + period) % period
            let ix1 = (ix + 1) % period, iy1 = (iy + 1) % period
            let u = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
            let v = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
            let a = simd_dot(gradient(ix, iy), SIMD2(fx, fy))
            let b = simd_dot(gradient(ix1, iy), SIMD2(fx - 1, fy))
            let c = simd_dot(gradient(ix, iy1), SIMD2(fx, fy - 1))
            let d = simd_dot(gradient(ix1, iy1), SIMD2(fx - 1, fy - 1))
            let low = a + (b - a) * u, high = c + (d - c) * u
            return (low + (high - low) * v) * 1.414_213_56
        }

        /// The noise at (u, v), where 1 is one repeat. Smoothed between its points.
        public func sample(_ u: Float, _ v: Float) -> Float {
            let n = Float(size)
            let x = (u - u.rounded(.down)) * n - 0.5, y = (v - v.rounded(.down)) * n - 0.5
            let x0 = x.rounded(.down), y0 = y.rounded(.down)
            let fx = x - x0, fy = y - y0
            let xa = ((Int(x0) % size) + size) % size, ya = ((Int(y0) % size) + size) % size
            let xb = (xa + 1) % size, yb = (ya + 1) % size
            let top = values[ya * size + xa] * (1 - fx) + values[ya * size + xb] * fx
            let bottom = values[yb * size + xa] * (1 - fx) + values[yb * size + xb] * fx
            return top * (1 - fy) + bottom * fy
        }

        /// Upstream's `fbmMix`: the noise plus a turned copy at twice the scale. About -1.5 to 1.5.
        public func mix(_ u: Float, _ v: Float) -> Float {
            let theta: Float = 1.618_034 * 2 * .pi
            let c = cos(theta), s = sin(theta)
            return (sample(u, v) - 0.5) * 2 + (sample(c * 2 * u - s * 2 * v, s * 2 * u + c * 2 * v) - 0.5)
        }
    }

    /// The direction (Substrata, Z up) a point of the picture shows. `u` goes once around the
    /// vertical from +X towards +Y; `v` is 0 straight up and 1 at the horizon.
    public static func direction(u: Float, v: Float) -> SIMD3<Float> {
        let azimuth = u * 2 * Float.pi, elevation = (1 - v) * Float.pi / 2
        return SIMD3(cos(azimuth) * cos(elevation), sin(azimuth) * cos(elevation), sin(elevation))
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The sky's colour in a direction (Z up, unit length, not below the horizon), and how much
    /// of it is cloud. `towardsSun` brightens the edges of clouds near the sun, as upstream does.
    public static func colour(direction d: SIMD3<Float>, towardsSun: SIMD3<Float>, noise: Noise,
                              eyeHeight: Float = 2) -> (colour: SIMD3<Float>, cloud: Float) {
        let up = min(max(d.z, 0), 1)
        var colour = clearSkyColour(up: up)
        let dz = max(d.z, 1e-4)

        // Cumulus: upstream's `cumulusCoverage` on the sheet 1 km up, gone by 40 km away.
        let t = (1000 - eyeHeight) / dz
        let cumulus = min(max(noise.mix(d.x * t * 1e-4 + 2.3453, d.y * t * 1e-4 + 1.4354) * 1.6 - 1, 0), 1)
        let cumulusShown = cumulus * (1 - smoothstep(20_000, 40_000, t))

        // Cirrus, 6 km up. Upstream multiplies coarse noise by a picture of cirrus cloud; that
        // picture is not ours to ship, so stretched noise stands in for it.
        let t6 = 6000 / dz
        let px = d.x * t6 * 1e-4, py = d.y * t6 * 1e-4
        let coarse = noise.mix(px * 0.16, py * 0.20)
        let wisps = min(max(noise.sample(px * 0.7, py * 2.3) * 2.2 - 1, 0), 1)
        let cirrus = max(coarse * 0.9, 0) * wisps * 1.5 * (1 - smoothstep(40_000, 100_000, t6))

        let fraction = min(max(max(cumulusShown, cirrus), 0), 1)
        colour += (cloud - colour) * fraction

        let towards = max(simd_dot(d, towardsSun), 0)
        let edge = smoothstep(0.0001, 0.1, cumulus) - smoothstep(0.2, 0.6, cumulus) * 0.5
        let glow = min(max(edge, 0), 1) * pow(towards, 32)
        colour += (SIMD3<Float>(1, 1, 1) - colour) * glow
        return (colour, fraction)
    }

    /// The upper half of the sky, `width` by `height` RGBA8 sRGB pixels. The top row is
    /// straight up and the bottom row the horizon; columns go around as `direction(u:v:)`.
    public static func image(width: Int, height: Int, towardsSun: SIMD3<Float>, noise: Noise) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            for x in 0..<width {
                let d = direction(u: (Float(x) + 0.5) / Float(width), v: v)
                let c = simd_clamp(colour(direction: d, towardsSun: towardsSun, noise: noise).colour, .zero, .one) * 255 + 0.5
                let i = (y * width + x) * 4
                pixels[i] = UInt8(c.x)
                pixels[i + 1] = UInt8(c.y)
                pixels[i + 2] = UInt8(c.z)
            }
        }
        return pixels
    }

    /// The direction (the scene's, Y up) that a point of an equirectangular environment shows,
    /// as RealityKit reads one: `v` is 0 straight up and 1 straight down, and `u` goes round
    /// the vertical. This is the usual layout but is not yet checked against RealityKit: CI
    /// draws environments too blurred to tell (see `SkyDomeTests`), so a phone has to show it.
    public static func environmentDirection(u: Float, v: Float) -> SIMD3<Float> {
        let around = (u - 0.5) * 2 * Float.pi, elevation = (0.5 - v) * Float.pi
        return SIMD3(sin(around) * cos(elevation), sin(elevation), -cos(around) * cos(elevation))
    }

    /// The whole sky as an environment for shiny things to mirror, `2 * height` by `height`
    /// RGBA8 sRGB pixels laid out as `environmentDirection` says. Below the horizon it is the
    /// horizon's colour.
    public static func environmentImage(height: Int, towardsSun: SIMD3<Float>, noise: Noise) -> [UInt8] {
        let width = height * 2
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            for x in 0..<width {
                let scene = environmentDirection(u: (Float(x) + 0.5) / Float(width), v: v)
                // The scene's (x, y, z) is Substrata's (x, -z, y).
                let d = SIMD3(scene.x, -scene.z, max(scene.y, 0))
                let c = simd_clamp(colour(direction: simd_normalize(d), towardsSun: towardsSun, noise: noise).colour, .zero, .one) * 255 + 0.5
                let i = (y * width + x) * 4
                pixels[i] = UInt8(c.x)
                pixels[i + 1] = UInt8(c.y)
                pixels[i + 2] = UInt8(c.z)
            }
        }
        return pixels
    }

    /// A dome to see the picture on from inside (Z up, centred on the origin): the upper half
    /// of a sphere with the picture's texture coordinates, closed below by a cone in the
    /// horizon's colour.
    public static func dome(radius: Float, segments: Int = 64, rings: Int = 24) -> MeshData {
        var data = MeshData()
        // One extra ring at the bottom: the point straight down, still showing the horizon row.
        for j in 0...(rings + 1) {
            let v = min(Float(j) / Float(rings), 1)
            for i in 0...segments {
                // The top point has no direction around; give it the middle of its triangle.
                let u = (Float(i) + (j == 0 ? 0.5 : 0)) / Float(segments)
                let d = j > rings ? SIMD3<Float>(0, 0, -1) : direction(u: Float(i) / Float(segments), v: v)
                data.positions.append(d * radius)
                data.normals.append(-d)
                // RealityKit counts texture rows from the bottom of the picture (seen on CI).
                data.uvs.append(SIMD2(u, 1 - v))
            }
        }
        let row = segments + 1
        for j in 0...rings {
            for i in 0..<segments {
                let a = UInt32(j * row + i), b = UInt32(j * row + i + 1)
                let c = UInt32((j + 1) * row + i), d = UInt32((j + 1) * row + i + 1)
                if j > 0 { data.indices.append(contentsOf: [a, b, c]) }
                if j == 0 { data.indices.append(contentsOf: [a, d, c]) } else if j < rings { data.indices.append(contentsOf: [b, d, c]) }
            }
        }
        data.parts = [.init(indexStart: 0, indexCount: data.indices.count, materialIndex: 0)]
        data.boundsMin = SIMD3(repeating: -radius)
        data.boundsMax = SIMD3(repeating: radius)
        return data
    }
}
