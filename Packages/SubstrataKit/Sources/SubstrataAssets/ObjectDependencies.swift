import SubstrataProtocol

/// Which resources an object needs at a level of detail (upstream
/// `WorldObject::appendDependencyURLs` and `WorldMaterial::appendDependencyURLs`), and which
/// level of detail it shows at from a camera position (upstream `WorldObject::getLODLevel`).
public enum ObjectDependencies {
    /// What the server offers, from its handshake capabilities and mesh optimisation version.
    public struct Options: Sendable, Hashable {
        /// Ask for `.basis` textures (server capability `OBJECT_TEXTURE_BASISU_SUPPORT`).
        public var basisTextures: Bool
        /// Ask for `_optN` meshes (server capability `OPTIMISED_MESH_SUPPORT`).
        public var optimisedMeshes: Bool
        public var optimisedMeshVersion: Int
        public var includeLightmaps: Bool

        public init(basisTextures: Bool, optimisedMeshes: Bool, optimisedMeshVersion: Int, includeLightmaps: Bool = true) {
            self.basisTextures = basisTextures
            self.optimisedMeshes = optimisedMeshes
            self.optimisedMeshVersion = optimisedMeshVersion
            self.includeLightmaps = includeLightmaps
        }

        public init(handshake: ServerHandshake) {
            self.init(
                basisTextures: handshake.serverCapabilities.contains(.objectTextureBasisU),
                optimisedMeshes: handshake.serverCapabilities.contains(.optimisedMesh),
                optimisedMeshVersion: Int(handshake.meshOptimisationVersion)
            )
        }
    }

    /// Upstream `WorldObject::MIN_MODEL_LOD_LEVEL_IS_NEGATIVE_1`.
    static let minModelLODLevelIsNegative1: UInt32 = 1 << 13
    /// Upstream `WorldObject::SUMMONED_FLAG`.
    static let summonedFlag: UInt32 = 1 << 4
    /// Upstream `WorldMaterial::COLOUR_TEX_HAS_ALPHA_FLAG`.
    static let colourTexHasAlpha: UInt32 = 1
    /// Upstream `WorldMaterial::MIN_LOD_LEVEL_IS_NEGATIVE_1`.
    static let materialMinLODLevelIsNegative1: UInt32 = 2

    public static func minModelLODLevel(of ob: WorldObject) -> Int {
        ob.flags & minModelLODLevelIsNegative1 != 0 ? -1 : 0
    }

    public static func minLODLevel(of material: WorldMaterial) -> Int {
        material.flags & materialMinLODLevelIsNegative1 != 0 ? -1 : 0
    }

    /// Upstream `getLODLevel`: -1 (closest, where the object allows it) to 2 (furthest), from how
    /// big the object looks: its longest side over its distance. Rotation is ignored for the
    /// centre, as upstream does for scripted objects.
    public static func lodLevel(of ob: WorldObject, cameraPosition: SIMD3<Double>) -> Int {
        let offset = cameraPosition - lodCentre(of: ob)
        return lodLevel(of: ob, distance: (offset * offset).sum().squareRoot())
    }

    /// The point upstream measures an object's distance from when choosing its level of detail.
    public static func lodCentre(of ob: WorldObject) -> SIMD3<Double> {
        SIMD3<Double>((ob.boundsMin + ob.boundsMax) * 0.5 * ob.scale) + ob.position
    }

    /// The level of detail for an object seen from `distance` metres away.
    public static func lodLevel(of ob: WorldObject, distance: Double) -> Int {
        let extent = (ob.boundsMax - ob.boundsMin) * ob.scale
        var length = max(abs(extent.x), abs(extent.y), abs(extent.z))
        if ob.type == .voxelGroup { length *= 2 }
        if ob.flags & summonedFlag != 0 { length *= 4 }

        guard distance > 0 else { return -1 }
        let projected = Double(length) / distance
        if projected > 0.4 { return -1 }
        if projected > 0.16 { return 0 }
        if projected > 0.03 { return 1 }
        return 2
    }

    /// Upstream `appendDependencyURLs`, without Lua script resources. URLs come out in
    /// upstream's order, without repeats.
    public static func urls(for ob: WorldObject, lodLevel: Int, options: Options) -> [String] {
        var urls: [String] = []
        if !ob.modelURL.isEmpty {
            let minLevel = minModelLODLevel(of: ob)
            let level = min(max(lodLevel, minLevel), Int(ob.maxModelLODLevel))
            urls.append(AssetURLs.modelURL(base: ob.modelURL, minLODLevel: minLevel, lodLevel: level,
                                           optimised: options.optimisedMeshes, optimisedVersion: options.optimisedMeshVersion))
        }
        if options.includeLightmaps && !ob.lightmapURL.isEmpty {
            urls.append(AssetURLs.lightmapURL(base: ob.lightmapURL, lodLevel: lodLevel))
        }
        for material in ob.materials {
            let minLevel = minLODLevel(of: material)
            func texture(_ url: String, alpha: Bool) {
                guard AssetURLs.couldNameAResource(url) else { return }
                urls.append(AssetURLs.textureURL(base: url, minLODLevel: minLevel, lodLevel: lodLevel,
                                                 hasAlpha: alpha, basis: options.basisTextures))
            }
            texture(material.colourTextureURL, alpha: material.flags & colourTexHasAlpha != 0)
            texture(material.emissionTextureURL, alpha: false)
            texture(material.normalMapURL, alpha: false)
            texture(material.roughness.textureURL, alpha: false)
            texture(material.metallicFraction.textureURL, alpha: false)
            texture(material.opacity.textureURL, alpha: false)
        }
        if !ob.audioSourceURL.isEmpty {
            urls.append(ob.audioSourceURL)
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0).inserted }
    }
}

/// What sort of file a resource URL names, by its extension.
public enum ResourceKind: String, Sendable, Hashable, CaseIterable, CustomStringConvertible {
    /// `.bmesh`: decoded by `BatchedMesh`.
    case mesh
    /// `.basis`: transcoded by `BasisTexture`.
    case basisTexture
    /// `.ktx` / `.ktx2`: lightmaps and some animated textures. Read by `KTXTexture`.
    case ktxTexture
    /// jpg, png, gif, exr and so on: textures with no Basis version, textures on other sites, and
    /// EXR lightmaps. Decoded by `ImageTexture`.
    case imageTexture
    /// glb, gltf, obj, vox, stl, igmesh: models the server has not converted to `.bmesh`.
    case otherModel
    /// Voxel groups, sent inside the object rather than downloaded. Meshed by `VoxelMesh`.
    case voxels
    /// `.sog` Gaussian splats.
    case splat
    case audio
    case video
    case other

    public init(url: String) {
        let ext = url.split(separator: ".").last.map { $0.lowercased() } ?? ""
        switch ext {
        case "bmesh": self = .mesh
        case "basis": self = .basisTexture
        case "ktx", "ktx2": self = .ktxTexture
        // Upstream decodes exr (ImageDecoding::isSupportedImageExtension), and lightmaps are exr.
        case "jpg", "jpeg", "png", "gif", "tif", "tiff", "webp", "bmp", "heic", "exr": self = .imageTexture
        case "tga", "hdr": self = .other
        case "glb", "gltf", "obj", "vox", "stl", "igmesh", "subvox": self = .otherModel
        case "sog": self = .splat
        case "mp3", "wav", "ogg", "flac", "aac", "m4a": self = .audio
        case "mp4", "m4v", "mov", "webm": self = .video
        default: self = .other
        }
    }

    public var description: String {
        switch self {
        case .mesh: "Meshes (.bmesh)"
        case .basisTexture: "Textures (.basis)"
        case .ktxTexture: "KTX textures and lightmaps"
        case .imageTexture: "Image textures"
        case .otherModel: "Other models"
        case .voxels: "Voxel objects"
        case .splat: "Gaussian splats"
        case .audio: "Audio"
        case .video: "Video"
        case .other: "Other"
        }
    }

    /// Whether this client has a decoder for it yet.
    public var isDecodable: Bool {
        switch self {
        case .mesh, .basisTexture, .voxels, .ktxTexture, .imageTexture: true
        case .otherModel, .splat, .audio, .video, .other: false
        }
    }
}
