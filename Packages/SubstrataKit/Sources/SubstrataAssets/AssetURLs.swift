/// Which URL to ask the server for, for a model or texture at a level of detail. Servers keep
/// several versions of each resource, named by suffix: `_lod1`, `_lod2` for lower detail, `_optN`
/// for meshes optimised with meshoptimizer (version N), and `.basis` for GPU-ready textures.
///
/// Ports of upstream `URLUtils::makeOptimisedMeshURL`, `WorldObject::getLODModelURLForLevel`,
/// `WorldObject::getLODLevelForURL` and `getLODTextureURLForLevel` (shared/WorldMaterial.cpp).
public enum AssetURLs {
    /// Whether `url` could name a resource at all: something with an extension and no markup.
    /// Some objects in the main world carry leftovers where a texture's name should be
    /// (`<![CDATA[]]>`, ` 0`), which were asked for from the server again and again.
    public static func couldNameAResource(_ url: String) -> Bool {
        !url.isEmpty && url.contains(".") && !url.contains("<") && !url.contains(">")
    }

    /// Upstream `makeOptimisedMeshURL`. Optimised and LOD models are always `.bmesh`.
    public static func optimisedMeshURL(base: String, minLODLevel: Int, lodLevel: Int, optimised: Bool, optimisedVersion: Int) -> String {
        var url = removeDotAndExtension(base)
        if lodLevel > minLODLevel {
            url += "_lod\(min(lodLevel, 9))"
        }
        if optimised {
            url += "_opt\(optimisedVersion)"
        }
        return url + ".bmesh"
    }

    /// Upstream `getLODModelURLForLevel`. `minLODLevel` is -1 or 0, and `lodLevel` at least that.
    public static func modelURL(base: String, minLODLevel: Int, lodLevel: Int, optimised: Bool, optimisedVersion: Int) -> String {
        if lodLevel == minLODLevel && !optimised { return base }
        if base.hasPrefix("http:") || base.hasPrefix("https:") { return base }
        // Voxel files and Gaussian splats have no optimised or LOD versions.
        if hasExtension(base, "subvox") || hasExtension(base, "sog") { return base }
        return optimisedMeshURL(base: base, minLODLevel: minLODLevel, lodLevel: lodLevel, optimised: optimised, optimisedVersion: optimisedVersion)
    }

    /// Upstream `getLODLevelForURL`: the `_lodN` level in a model URL, or -1 for none.
    public static func lodLevel(ofModelURL url: String) -> Int {
        var base = removeDotAndExtension(url)
        let withoutNumerals = String(base.reversed().drop(while: { $0.isASCII && $0.isNumber }).reversed())
        if withoutNumerals.hasSuffix("_opt") {
            base = String(withoutNumerals.dropLast(4))
        }
        if base.hasSuffix("_lod0") { return 0 }
        if base.hasSuffix("_lod1") { return 1 }
        if base.hasSuffix("_lod2") { return 2 }
        return -1
    }

    /// Upstream `getLODTextureURLForLevel`. With `basis`, every level is a `.basis` file;
    /// without, LOD levels are jpg, or png when the texture has alpha, and gifs stay gifs.
    public static func textureURL(base: String, minLODLevel: Int, lodLevel: Int, hasAlpha: Bool, basis: Bool) -> String {
        // Videos and textures on other sites have no LOD versions.
        if hasExtension(base, "mp4") || base.hasPrefix("http:") || base.hasPrefix("https:") { return base }

        if lodLevel <= minLODLevel {
            return basis ? removeDotAndExtension(base) + ".basis" : base
        }
        if basis {
            // Upstream appends '0' + level as one character.
            let digit = Character(Unicode.Scalar(UInt8(truncatingIfNeeded: 48 + lodLevel)))
            return removeDotAndExtension(base) + "_lod" + String(digit) + ".basis"
        }
        let ext = hasExtension(base, "gif") ? "gif" : (hasAlpha ? "png" : "jpg")
        let level = min(max(lodLevel, 0), 2)
        return removeDotAndExtension(base) + "_lod\(level)." + ext
    }

    /// Upstream `WorldObject::getLODLightmapURLForLevel`: `_lod1` or `_lod2` before the
    /// extension, and the base URL for levels 0 and below.
    public static func lightmapURL(base: String, lodLevel: Int) -> String {
        guard lodLevel > 0 else { return base }
        let ext = base.lastIndex(of: ".").map { String(base[base.index(after: $0)...]) } ?? ""
        return removeDotAndExtension(base) + (lodLevel == 1 ? "_lod1." : "_lod2.") + ext
    }

    /// Upstream `removeDotAndExtension`: everything before the last dot.
    static func removeDotAndExtension(_ s: String) -> String {
        guard let dot = s.lastIndex(of: ".") else { return s }
        return String(s[..<dot])
    }

    /// Upstream `hasExtension`: ends with a dot and `ext`, ignoring ASCII case.
    static func hasExtension(_ s: String, _ ext: String) -> Bool {
        let file = Array(s.utf8), e = Array(ext.utf8)
        guard file.count >= e.count + 1, file[file.count - e.count - 1] == UInt8(ascii: ".") else { return false }
        func lower(_ c: UInt8) -> UInt8 { (65...90).contains(c) ? c + 32 : c }
        return zip(file.suffix(e.count), e).allSatisfy { lower($0) == lower($1) }
    }
}
