import Foundation
import simd
import SubstrataProtocol
import SubstrataAssets

/// The ready-made avatars offered in the avatar settings.
///
/// Upstream ships one default avatar, the xbot robot (`DEFAULT_AVATAR_MODEL_URL`, with
/// `Avatar::defaultMat0Col` and friends for its colours): the desktop client's Avatar
/// Settings offers it and a file picker, and nothing else. So the choices here are that
/// robot as upstream draws it, and the same robot in other colours.
///
/// A coloured robot is worn as upstream would wear any model it was given: its avatar
/// settings name the robot's mesh, uploaded like any custom avatar
/// (`AvatarModel.uploadedDefaultModelURL`), with two materials, body then joints, and the
/// matrix that stands it up. Desktop and web clients draw that with no change; this app
/// draws it from the bundled copy, so nothing downloads.
///
/// Not the server's own copy (`serverDefaultModelURL`): desktop asks for an optimised
/// version of an avatar's mesh, and the server never makes one for a file of its own
/// distribution (it writes the optimised mesh beside the original, outside its resource
/// store), so desktop showed only a name tag walking about.
public struct AvatarPreset: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// sRGB, as `WorldMaterial.colour`.
    public var body: SIMD3<Float>
    public var joints: SIMD3<Float>
    public var bodyMetallic: Float
    public var bodyRoughness: Float

    public init(id: String, name: String, body: SIMD3<Float>, joints: SIMD3<Float>,
                bodyMetallic: Float = 0.5, bodyRoughness: Float = 0.3) {
        self.id = id
        self.name = name
        self.body = body
        self.joints = joints
        self.bodyMetallic = bodyMetallic
        self.bodyRoughness = bodyRoughness
    }

    /// Upstream's own default avatar, which is worn with empty settings, as upstream does.
    public static let classic = AvatarPreset(id: "classic", name: "Classic",
                                             body: SIMD3(0.5, 0.6, 0.7), joints: SIMD3(repeating: 0.8))

    public static let all: [AvatarPreset] = [
        classic,
        AvatarPreset(id: "midnight", name: "Midnight", body: SIMD3(0.07, 0.08, 0.11), joints: SIMD3(0.95, 0.6, 0.1),
                     bodyMetallic: 0.6, bodyRoughness: 0.35),
        AvatarPreset(id: "ruby", name: "Ruby", body: SIMD3(0.7, 0.07, 0.1), joints: SIMD3(repeating: 0.85)),
        AvatarPreset(id: "sunset", name: "Sunset", body: SIMD3(0.95, 0.45, 0.18), joints: SIMD3(0.22, 0.18, 0.3),
                     bodyMetallic: 0.3, bodyRoughness: 0.4),
        AvatarPreset(id: "gold", name: "Gold", body: SIMD3(0.85, 0.66, 0.26), joints: SIMD3(0.12, 0.12, 0.12),
                     bodyMetallic: 0.9, bodyRoughness: 0.25),
        AvatarPreset(id: "mint", name: "Mint", body: SIMD3(0.3, 0.78, 0.6), joints: SIMD3(0.95, 0.95, 0.95),
                     bodyMetallic: 0.2, bodyRoughness: 0.4),
        AvatarPreset(id: "ocean", name: "Ocean", body: SIMD3(0.1, 0.35, 0.8), joints: SIMD3(0.85, 0.9, 1.0)),
        AvatarPreset(id: "violet", name: "Violet", body: SIMD3(0.45, 0.28, 0.75), joints: SIMD3(0.98, 0.8, 0.3)),
        AvatarPreset(id: "snow", name: "Snow", body: SIMD3(0.93, 0.93, 0.95), joints: SIMD3(0.2, 0.5, 0.9),
                     bodyMetallic: 0, bodyRoughness: 0.5),
        AvatarPreset(id: "forest", name: "Forest", body: SIMD3(0.16, 0.4, 0.2), joints: SIMD3(0.75, 0.6, 0.4),
                     bodyMetallic: 0.2, bodyRoughness: 0.45),
        AvatarPreset(id: "bubblegum", name: "Bubblegum", body: SIMD3(0.98, 0.5, 0.75), joints: SIMD3(0.55, 0.85, 0.98),
                     bodyMetallic: 0.15, bodyRoughness: 0.4),
        AvatarPreset(id: "graphite", name: "Graphite", body: SIMD3(0.3, 0.31, 0.33), joints: SIMD3(0.2, 0.9, 0.4),
                     bodyMetallic: 0.7, bodyRoughness: 0.3),
    ]

    /// The two materials, body then joints, as upstream's default avatar has them.
    public var materials: [WorldMaterial] {
        var body = WorldMaterial()
        body.colour = self.body
        body.metallicFraction = ScalarValue(bodyMetallic)
        body.roughness = ScalarValue(bodyRoughness)
        var joints = WorldMaterial()
        joints.colour = self.joints
        joints.metallicFraction = ScalarValue(0)
        return [body, joints]
    }

    /// The settings to wear it with: empty for `classic` (upstream's own default), else the
    /// server's xbot in these colours.
    public var settings: AvatarSettings {
        if self == Self.classic { return AvatarSettings() }
        return AvatarSettings(modelURL: AvatarModel.uploadedDefaultModelURL, materials: materials,
                              preObjectToWorldMatrix: AvatarModel.defaultPreObjectToWorldFloats)
    }

    /// The robot in these settings' colours, if they are the default robot's.
    public static func colours(of settings: AvatarSettings) -> AvatarPreset? {
        if settings.modelURL.isEmpty { return classic }
        guard AvatarModel.isDefaultModel(settings.modelURL), settings.materials.count >= 2 else {
            return AvatarModel.isDefaultModel(settings.modelURL) ? classic : nil
        }
        let b = settings.materials[0], j = settings.materials[1]
        return AvatarPreset(id: "custom", name: "Custom", body: b.colour, joints: j.colour,
                            bodyMetallic: b.metallicFraction.value, bodyRoughness: b.roughness.value)
    }

    /// The preset these settings wear, if any.
    public static func matching(_ settings: AvatarSettings) -> AvatarPreset? {
        guard let colours = colours(of: settings) else { return nil }
        return all.first { $0.sameLook(as: colours) }
    }

    func sameLook(as other: AvatarPreset) -> Bool {
        func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool { simd_length(a - b) < 0.01 }
        return close(body, other.body) && close(joints, other.joints)
            && abs(bodyMetallic - other.bodyMetallic) < 0.01 && abs(bodyRoughness - other.bodyRoughness) < 0.01
    }
}

extension AvatarModel {
    /// The default avatar as every server holds it (upstream `server_dist_resources`, which
    /// the web client draws for anyone with no avatar). The same mesh as the bundled
    /// `xbot.bmesh`, stored in an older bmesh version.
    public static let serverDefaultModelURL = "xbot_glb_3242545562312850498.bmesh"

    /// The bundled robot's mesh as an uploaded resource: named from its bytes, as any
    /// upload, so it is the same for everyone and goes up once per server.
    public static let uploadedDefaultModelURL: String = {
        guard let bytes = try? defaultMeshBytes() else { return serverDefaultModelURL }
        return ResourceNaming.url(name: "xbot.bmesh", extension: "bmesh", bytes: bytes)
    }()

    /// The files to offer the server for settings that wear `uploadedDefaultModelURL`.
    public static func defaultModelFiles(for settings: AvatarSettings) -> [String: [UInt8]] {
        guard settings.modelURL == uploadedDefaultModelURL, let bytes = try? defaultMeshBytes() else { return [:] }
        return [uploadedDefaultModelURL: bytes]
    }

    /// Whether a model URL is the default robot, drawn from the bundled mesh.
    public static func isDefaultModel(_ url: String) -> Bool {
        url.isEmpty || url == defaultModelURL || url == serverDefaultModelURL || url == uploadedDefaultModelURL
    }

    /// Settings from before the robot was uploaded (they named `serverDefaultModelURL`,
    /// which desktop can't draw), moved to the uploaded robot. Nil if they need no change.
    public static func repaired(_ settings: AvatarSettings) -> AvatarSettings? {
        guard settings.modelURL == serverDefaultModelURL, uploadedDefaultModelURL != serverDefaultModelURL else { return nil }
        var fixed = settings
        fixed.modelURL = uploadedDefaultModelURL
        return fixed
    }

    /// `defaultPreObjectToWorld` as avatar settings hold it (16 floats, column by column).
    public static var defaultPreObjectToWorldFloats: [Float] {
        let m = defaultPreObjectToWorld
        return [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }
}

extension AvatarSettings {
    /// The settings as bytes, in the network form, to keep them on the device.
    public var encoded: [UInt8] {
        var w = BinaryWriter()
        write(to: &w)
        return w.bytes
    }

    public static func decode(_ bytes: [UInt8]) throws -> AvatarSettings {
        var r = BinaryReader(bytes)
        return try read(from: &r)
    }
}
