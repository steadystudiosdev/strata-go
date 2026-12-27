import SubstrataAssets
import SubstrataProtocol

/// How a `WorldMaterial` looks without its textures, cleaned up as upstream does
/// (`ModelLoading::setGLMaterialFromWorldMaterial`).
public struct MaterialStyle: Sendable, Hashable {
    /// sRGB, 0 to 1. Upstream stores colours in sRGB and converts to linear for shading; the
    /// system colour types take sRGB, so this stays as stored.
    public var colour: SIMD3<Float>
    /// The colour of the light the material gives off, sRGB. Zero unless `emissionStrength`
    /// is above zero: a new material's emission colour is light grey with no luminance, and
    /// upstream multiplies the two, so on its own the colour means nothing.
    public var emission: SIMD3<Float>
    /// How brightly it glows: upstream's `emission_scale`, the material's luminance in nits
    /// over 683.002 × 106.856. Zero for most materials.
    public var emissionStrength: Float
    /// The texture the emission colour is multiplied by (upstream `HAVE_EMISSION_TEX_FLAG`),
    /// as on a lit sign, which glows with its own picture. Empty for a plain glow.
    public var emissionTextureURL: String
    public var roughness: Float
    public var metallic: Float
    public var opacity: Float
    public var doubleSided: Bool
    /// Just emission, no light scattering (upstream `HOLOGRAM_FLAG`).
    public var hologram: Bool
    /// Laid over another surface (upstream `DECAL_FLAG`).
    public var decal: Bool
    /// The mesh's vertex colours say how the wind bends it, as on trees, and are not colours
    /// (upstream `USE_VERT_COLOURS_FOR_WIND`).
    public var vertexColoursAreWind: Bool
    public var colourTextureURL: String
    /// Upstream `COLOUR_TEX_HAS_ALPHA_FLAG`.
    public var colourTextureHasAlpha: Bool
    /// The diagonal of the texture matrix as RealityKit applies it. Upstream uses
    /// (1, 0, 0, -1) × the material's matrix; RealityKit samples with v flipped, which
    /// takes that flip back out, so this is the material's own diagonal. Off-diagonal terms
    /// (shear) are rare and not drawn yet.
    public var textureScale: SIMD2<Float>

    /// Upstream `WorldMaterial::HOLOGRAM_FLAG` and `DOUBLE_SIDED_FLAG`.
    static let hologramFlag: UInt32 = 4
    static let windFlag: UInt32 = 8
    static let doubleSidedFlag: UInt32 = 16
    static let decalFlag: UInt32 = 32

    /// Whether a material casts a shadow. Upstream keeps transparent, hologram and decal
    /// materials out of its shadow maps (`OpenGLEngine`: `draw_into_depth_buffer`), so glass
    /// and holograms let the sun through.
    public static func castsShadow(_ m: WorldMaterial) -> Bool {
        m.flags & (hologramFlag | decalFlag) == 0 && scalar(m.opacity.value, default: 1) >= 1
    }

    /// Whether an object with these materials casts a shadow. RealityKit decides this for a
    /// whole object, so one solid material is enough; an object without materials is drawn
    /// with a solid one.
    public static func castsShadow(_ materials: [WorldMaterial]) -> Bool {
        materials.isEmpty || materials.contains { castsShadow($0) }
    }

    public init(_ m: WorldMaterial) {
        colour = Self.sanitise(m.colour, fallback: SIMD3(repeating: 0.2))
        let luminance = m.emissionLuminousFluxOrLuminance
        emissionStrength = luminance.isFinite ? min(max(luminance, 0), 1e8) / (683.002 * 106.856) : 0
        emission = emissionStrength > 0 ? Self.sanitise(m.emission, fallback: .zero) : .zero
        emissionTextureURL = emission == .zero || !AssetURLs.couldNameAResource(m.emissionTextureURL) ? "" : m.emissionTextureURL
        roughness = Self.scalar(m.roughness.value, default: 0.5)
        metallic = Self.scalar(m.metallicFraction.value, default: 0)
        opacity = Self.scalar(m.opacity.value, default: 1)
        doubleSided = m.flags & Self.doubleSidedFlag != 0
        hologram = m.flags & Self.hologramFlag != 0
        decal = m.flags & Self.decalFlag != 0
        vertexColoursAreWind = m.flags & Self.windFlag != 0
        colourTextureURL = AssetURLs.couldNameAResource(m.colourTextureURL) ? m.colourTextureURL : ""
        colourTextureHasAlpha = m.flags & 1 != 0
        let t = m.textureMatrix
        textureScale = t.x.isFinite && t.w.isFinite ? SIMD2(t.x, t.w) : SIMD2(1, -1)
    }

    /// The look of a part whose material index the object has no material for.
    public static let missing = MaterialStyle(WorldMaterial())

    public var isTransparent: Bool { opacity < 1 }

    /// This look with everything dropped that only matters once a picture is drawn: which
    /// pictures, how they are scaled and whether they cut the surface out. A glow that
    /// follows a picture is dropped too, as it isn't drawn until the picture is there.
    ///
    /// Parts wait for their pictures in a material made from this. Most textured parts are
    /// plain white under their picture, so they share one material while they wait, where
    /// each used to get its own: on a phone, making those was a quarter of the main thread's
    /// time while flying into a built-up area.
    public var withoutPictures: MaterialStyle {
        var s = self
        if !emissionTextureURL.isEmpty {
            s.emission = .zero
            s.emissionStrength = 0
            s.emissionTextureURL = ""
        }
        s.colourTextureURL = ""
        s.colourTextureHasAlpha = false
        s.vertexColoursAreWind = false
        s.textureScale = SIMD2(1, -1)
        return s
    }

    /// Upstream `sanitiseAlbedoColour`: clamp to 0...1, and fall back if any part isn't finite.
    static func sanitise(_ c: SIMD3<Float>, fallback: SIMD3<Float>) -> SIMD3<Float> {
        let clamped = SIMD3(min(max(c.x, 0), 1), min(max(c.y, 0), 1), min(max(c.z, 0), 1))
        return clamped.x.isFinite && clamped.y.isFinite && clamped.z.isFinite && c.x.isFinite && c.y.isFinite && c.z.isFinite ? clamped : fallback
    }

    /// Upstream `sanitiseScalar` over 0...1.
    static func scalar(_ x: Float, default d: Float) -> Float {
        x.isFinite ? min(max(x, 0), 1) : d
    }
}
