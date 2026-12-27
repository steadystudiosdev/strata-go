import simd
import SubstrataProtocol

/// Where objects go in the scene. Substrata's world is Z up, in metres; RealityKit's is Y up.
/// Meshes keep their Substrata coordinates, and each object's transform turns it upright, so a
/// mesh can be shared by objects without being rewritten.
///
/// Positions are relative to an origin near the camera, since the scene works in `Float`
/// and the world's positions are `Double`.
public enum SceneSpace {
    /// Substrata (x, y, z) is RealityKit (x, z, -y): a rotation, so triangle winding is kept.
    public static func toScene(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, v.z, -v.y) }
    public static func toScene(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(v.x, v.z, -v.y) }
    public static func fromScene(_ v: SIMD3<Double>) -> SIMD3<Double> { SIMD3(v.x, -v.z, v.y) }

    /// The rotation from Z up to Y up: -90° about X.
    public static let zUpToYUp = simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))

    /// Upstream `MIN_SCALE_VAL`: a zero scale would make the matrix uninvertible.
    static let minScale: Float = 1e-6

    /// Upstream `useScaleForWorldOb`.
    public static func useScale(_ scale: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(abs(scale.x) < minScale ? minScale : scale.x,
              abs(scale.y) < minScale ? minScale : scale.y,
              abs(scale.z) < minScale ? minScale : scale.z)
    }

    /// The object's rotation in Substrata space (upstream `obToWorldMatrix`: rotate about the
    /// normalised axis by the angle). A zero or non-finite axis means no rotation.
    public static func rotation(of ob: WorldObject) -> simd_quatf {
        let length = simd_length(ob.axis)
        guard length.isFinite, length > 1e-12, ob.angle.isFinite else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatf(angle: ob.angle, axis: ob.axis / length)
    }

    /// The object's placement in the scene: scale, then rotate, then move (upstream's
    /// translation × rotation × scale), turned Y up. A script is applied as upstream's
    /// `evalObjectScript` does: `evalTranslation` adds to the position and `evalRotation`
    /// replaces the object's own rotation. `scriptTime` is the script clock
    /// (`WinterScript.scriptTime`); without it, scripts that change with time are left out.
    public static func placement(of ob: WorldObject, origin: SIMD3<Double>, scriptTime: Float? = nil) -> (scale: SIMD3<Float>, rotation: simd_quatf, translation: SIMD3<Float>) {
        placement(of: ob, origin: origin, script: WinterScript.cached(ob.script), scriptTime: scriptTime)
    }

    /// The same, with `ob`'s script already parsed (`WinterScript.cached(ob.script)`).
    public static func placement(of ob: WorldObject, origin: SIMD3<Double>, script: WinterScript?, scriptTime: Float?) -> (scale: SIMD3<Float>, rotation: simd_quatf, translation: SIMD3<Float>) {
        let offset = SIMD3<Float>(ob.position - origin) + (script?.translation(at: scriptTime) ?? .zero)
        return (useScale(ob.scale), zUpToYUp * (script?.rotation(at: scriptTime) ?? rotation(of: ob)), toScene(offset))
    }

    /// The same placement as a matrix, for tests and culling.
    public static func matrix(of ob: WorldObject, origin: SIMD3<Double>) -> simd_float4x4 {
        let p = placement(of: ob, origin: origin)
        var m = simd_float4x4(p.rotation)
        m.columns.0 *= p.scale.x
        m.columns.1 *= p.scale.y
        m.columns.2 *= p.scale.z
        m.columns.3 = SIMD4(p.translation, 1)
        return m
    }
}
