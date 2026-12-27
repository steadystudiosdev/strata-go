import simd

/// The sun and sky the 3D view lights the world with.
public enum SkyLighting {
    /// The direction towards the sun, in Substrata coordinates (Z up), from the world's sun
    /// angles in radians: theta from straight up, phi around the vertical from +X. This is
    /// how upstream sets the sun from `WorldSettings` (`GUIClient`: `setSunDir`).
    public static func sunDirection(theta: Float, phi: Float) -> SIMD3<Float> {
        simd_normalize(SIMD3(cos(phi) * sin(theta), sin(phi) * sin(theta), cos(theta)))
    }

    /// Sky colours, sRGB 0 to 1: straight up, at the horizon, and the ground seen below it.
    public struct Palette: Sendable, Equatable {
        public var zenith: SIMD3<Float>
        public var horizon: SIMD3<Float>
        public var ground: SIMD3<Float>

        public init(zenith: SIMD3<Float>, horizon: SIMD3<Float>, ground: SIMD3<Float>) {
            self.zenith = zenith
            self.horizon = horizon
            self.ground = ground
        }

        /// A clear midday sky over grass, as it looks.
        public static let day = Palette(zenith: SIMD3(0.24, 0.45, 0.78), horizon: SIMD3(0.66, 0.77, 0.88),
                                        ground: SIMD3(0.22, 0.25, 0.2))

        /// The light that reaches a surface out of the sun, for use as the image-based light at
        /// intensity exponent 0. It differs from how the sky looks in two ways, both measured
        /// against the desktop client on the plaza of the main world.
        ///
        /// The sky half is less blue. Desktop's marble in shadow has 14%, 19% and 27% of its
        /// sunlit red, green and blue; `day` at exponent -1 gave 5%, 14% and 21%.
        ///
        /// The ground half is sunlit ground, not grass in the shade. Upstream lights walls with
        /// probes that see the sunlit ground around them, so a wall turned from the sun is still
        /// well lit, mostly from below. `day`'s ground is some thirty times darker than ground
        /// in the sun, which left such walls nearly black. Ground of albedo `groundAlbedo`
        /// under `sunLux` gives off `albedo * sunLux * sunUp` lux over a hemisphere, and an
        /// image of linear value 1 lights like `luxPerUnit` (from the device runs: `day` at -1
        /// added 0.111 to the marble's linear blue where a 2000 lux sun added 0.286).
        ///
        /// `sunUp` is the sine of the sun's elevation. `bounce` scales the ground's light; 0
        /// leaves the ground black. Ground in shadow bounces as much as ground in the sun here,
        /// which upstream's probes do not do.
        public static func light(sunLux: Float, sunUp: Float, bounce: Float = 1) -> Palette {
            let ground = groundAlbedo * (max(sunLux, 0) * max(sunUp, 0) / luxPerUnit * max(bounce, 0))
            return Palette(zenith: SIMD3(0.42, 0.53, 0.65), horizon: SIMD3(0.63, 0.67, 0.68),
                           ground: SIMD3(encoded(ground.x), encoded(ground.y), encoded(ground.z)))
        }

        /// Linear. Between sand, paving and grass.
        static let groundAlbedo = SIMD3<Float>(0.30, 0.27, 0.20)
        static let luxPerUnit: Float = 1970

        /// Linear light to sRGB, clamped to what an 8-bit image holds.
        static func encoded(_ linear: Float) -> Float {
            let l = min(max(linear, 0), 1)
            return l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
        }
    }

    /// An equirectangular sky, `2 * height` by `height` RGBA8 sRGB pixels, top row first (the
    /// top row is straight up). It is the same in every direction around the vertical, so it
    /// does not depend on how a renderer orients the image. RealityKit uses it as the
    /// background and as the image-based light.
    public static func skyImage(height: Int, palette: Palette = .day) -> [UInt8] {
        let width = height * 2
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            // Elevation from +90° at the top to -90° at the bottom.
            let elevation = Float.pi / 2 - (Float(y) + 0.5) / Float(height) * .pi
            let up = sin(elevation)
            let c: SIMD3<Float>
            if up >= 0 {
                // Fades quickly from the horizon colour to the zenith colour.
                let t = pow(up, 0.5)
                c = palette.horizon + (palette.zenith - palette.horizon) * t
            } else {
                let t = min(-up * 8, 1)
                c = palette.horizon + (palette.ground - palette.horizon) * t
            }
            let rgb = SIMD3<UInt8>(simd_clamp(c, .zero, .one) * 255 + 0.5)
            for x in 0..<width {
                let i = (y * width + x) * 4
                pixels[i] = rgb.x
                pixels[i + 1] = rgb.y
                pixels[i + 2] = rgb.z
            }
        }
        return pixels
    }
}
