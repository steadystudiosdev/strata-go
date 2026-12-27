import Foundation
import simd
import SubstrataAssets
import SubstrataProtocol

/// Someone's own avatar file made ready to wear, as the desktop client's avatar settings do
/// (gui_client/AvatarSettingsDialog.cpp `loadModelIntoPreview`, then
/// GUIClient.cpp `updateOurAvatarModel`): the model written as a `.bmesh`, its textures, the
/// materials that refer to them, and the matrix that stands it on the ground.
///
/// `files` holds every file the settings refer to, by URL. The server asks for the ones it
/// doesn't have after the avatar update; the client uploads them then.
public struct CustomAvatar: Sendable {
    public var settings: AvatarSettings
    public var files: [String: [UInt8]]
    public var isVRM: Bool
    public var triangleCount: Int

    public init(settings: AvatarSettings, files: [String: [UInt8]], isVRM: Bool, triangleCount: Int) {
        self.settings = settings
        self.files = files
        self.isVRM = isVRM
        self.triangleCount = triangleCount
    }

    /// Imports a `.glb` or `.vrm` file. `fileName` is the file's own name, which the model's
    /// URL starts with, as upstream. `idle` is the movement animation retargeted onto the
    /// skeleton to find where the feet are (the bundled Idle animation by default).
    public static func make(glb bytes: [UInt8], fileName: String, idle: AnimationData? = nil) throws -> CustomAvatar {
        let imported = try GLTFImport.decodeGLB(bytes)
        let bmesh = try imported.mesh.encode(animation: imported.animation)
        var files: [String: [UInt8]] = [:]
        let modelURL = ResourceNaming.url(name: fileName, extension: "bmesh", bytes: bmesh)
        files[modelURL] = bmesh

        // Each image the file holds becomes a file of its own, named as upstream names a
        // texture it wrote to disk: its name and extension, then its hash.
        let imageURLs: [String?] = imported.images.map { image in
            guard let data = image.bytes, !data.isEmpty, !image.fileExtension.isEmpty else { return nil }
            let url = ResourceNaming.url(name: image.name + "." + image.fileExtension, extension: image.fileExtension, bytes: data)
            files[url] = data
            return url
        }
        func url(_ i: Int?) -> String {
            guard let i, imageURLs.indices.contains(i) else { return "" }
            return imageURLs[i] ?? ""
        }

        // One per material the mesh uses, as upstream (which caps an avatar at 1024).
        let referenced = min(Int(imported.mesh.batches.map { $0.materialIndex + 1 }.max() ?? 0), 1024)
        let materials = (0 ..< referenced).map { i in
            i < imported.materials.count ? material(imported.materials[i], url: url) : WorldMaterial()
        }

        var animation = imported.animation
        let idleAnimation = try idle ?? AvatarModel.bundledAnimations().first
        let matrix = preObjectToWorld(mesh: imported.mesh, animation: &animation, idle: idleAnimation)

        let settings = AvatarSettings(modelURL: modelURL, materials: materials,
                                      preObjectToWorldMatrix: Self.floats(matrix))
        return CustomAvatar(settings: settings, files: files, isVRM: imported.isVRM,
                            triangleCount: imported.mesh.batches.reduce(0) { $0 + Int($1.numIndices) } / 3)
    }

    /// Upstream ModelLoading.cpp, for a glTF material.
    static func material(_ m: GLTFImport.Material, url: (Int?) -> String) -> WorldMaterial {
        var w = WorldMaterial()
        w.colour = nonLinearSRGB(m.colour)
        w.colourTextureURL = url(m.colourTexture)
        // Upstream keeps the metallic-roughness texture on the roughness value.
        w.roughness = ScalarValue(m.roughness, textureURL: url(m.metallicRoughnessTexture))
        w.emissionTextureURL = url(m.emissiveTexture)
        w.normalMapURL = url(m.normalTexture)
        w.emission = nonLinearSRGB(m.emissive)
        let glows = m.emissive != .zero
        // Luminance chosen upstream to give a bit of a glow in daylight.
        w.emissionLuminousFluxOrLuminance = glows ? 2.0e5 : 0
        w.opacity = ScalarValue(m.alpha)
        w.metallicFraction = ScalarValue(m.metallic)
        w.textureMatrix = SIMD4(1, 0, 0, -1)
        w.flags = m.doubleSided ? MaterialStyle.doubleSidedFlag : 0
        return w
    }

    /// glare-core `toNonLinearSRGB`.
    static func nonLinearSRGB(_ c: SIMD3<Float>) -> SIMD3<Float> {
        func f(_ x: Float) -> Float { x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055 }
        return SIMD3(f(c.x), f(c.y), f(c.z))
    }

    /// Upstream `getScaleForMesh`: by tens, until the model is under 5 m and over 1 cm across.
    static func scale(for mesh: BatchedMesh) -> Float {
        let size = mesh.aabbMax - mesh.aabbMin
        var span = max(size.x, max(size.y, size.z))
        var scale: Float = 1
        guard span.isFinite, span > 0 else { return 1 }
        while span >= 5 { scale *= 0.1; span *= 0.1 }
        while span <= 0.01 { scale *= 10; span *= 10 }
        return scale
    }

    /// From model space (y up) to the avatar's eyes (z up): the glTF turn to z-up and scale,
    /// then down by the eye height and the height of the feet once the movement animations
    /// are retargeted, so the feet touch the ground.
    static func preObjectToWorld(mesh: BatchedMesh, animation: inout AnimationData, idle: AnimationData?) -> simd_float4x4 {
        let s = scale(for: mesh)
        let toZUp = simd_float4x4(columns: (SIMD4(s, 0, 0, 0), SIMD4(0, 0, s, 0), SIMD4(0, -s, 0, 0), SIMD4(0, 0, 0, 1)))
        let toe = animation.restPositionInModel("LeftToe_End")
        var footHeight = toe.y - 0.0362269469
        if let idle, (try? animation.retarget(idle)) != nil {
            footHeight = animation.retargetedRestPositionInModel("LeftToe_End").y - 0.03
        }
        var down = matrix_identity_float4x4
        down.columns.3 = SIMD4(0, 0, -Float(AvatarModel.eyeHeight) - footHeight, 1)
        return down * toZUp
    }

    static func floats(_ m: simd_float4x4) -> [Float] {
        [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }
}
