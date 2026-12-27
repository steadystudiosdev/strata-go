import Foundation
import simd

/// A glTF binary (`.glb`) or VRM file turned into a `BatchedMesh` with its skeleton,
/// animations and materials, as upstream glare-core `FormatDecoderGLTF::loadGLBFileFromData`
/// does, followed by the desktop client's `checkValidAndSanitiseMesh` and VRM rotation
/// (gui_client/ModelLoading.cpp). This is how someone's own avatar file becomes the `.bmesh`
/// that everyone else downloads.
///
/// Like upstream: only triangle primitives are read; buffers must be in the file (the GLB
/// binary chunk or data URIs); images are kept as the bytes the file holds.
public struct GLTFImport: Sendable {
    /// One glTF material, as upstream `GLTFResultMaterial`. Texture fields index `images`.
    public struct Material: Sendable, Equatable {
        public var name = ""
        /// Linear base colour factor.
        public var colour = SIMD3<Float>(1, 1, 1)
        public var alpha: Float = 1
        public var roughness: Float = 0.5
        public var metallic: Float = 0
        public var emissive = SIMD3<Float>(0, 0, 0)
        public var doubleSided = false
        public var colourTexture: Int?
        public var metallicRoughnessTexture: Int?
        public var emissiveTexture: Int?
        public var normalTexture: Int?
    }

    /// An image the file holds. `name` is upstream's base name for it (the image or buffer
    /// view name made safe, or "GLB_image"); `bytes` is nil for an image in another file.
    public struct Image: Sendable, Equatable {
        public var name: String
        public var fileExtension: String
        public var bytes: [UInt8]?
    }

    public enum ImportError: Error, Equatable, CustomStringConvertible {
        case invalid(String)
        public var description: String {
            switch self { case .invalid(let why): "glTF: \(why)" }
        }
    }

    /// The mesh, with no animation chunk: the skeleton is in `animation`.
    public var mesh: BatchedMesh
    public var animation: AnimationData
    public var materials: [Material]
    public var images: [Image]

    /// True for a VRM avatar (the file has VRM humanoid bones), which has been turned to face
    /// +z, as the desktop client does.
    public var isVRM: Bool { animation.vrmHumanBones != nil }

    public static func decodeGLB(_ bytes: [UInt8]) throws -> GLTFImport {
        var result = try GLTFLoader.loadGLB(bytes)
        try result.sanitise()
        if result.isVRM { result.rotateVRM() }
        return result
    }

    // MARK: - After loading

    /// Upstream `BatchedMesh::checkValidAndSanitiseMesh`: checks the geometry and joint indices,
    /// and fixes skin weights that are all zero or don't add up to one.
    mutating func sanitise() throws {
        do { try mesh.validate() } catch { throw ImportError.invalid("\(error)") }
        guard let weights = mesh.attribute(.weights) else {
            if mesh.attribute(.joints) != nil { _ = try checkedJoints() }
            return
        }
        _ = try checkedJoints()
        let fixed = mesh.weights() ?? []
        let stride = mesh.vertexSize
        for (i, w) in fixed.enumerated() where weights.componentType == .float {
            let o = i * stride + weights.offset
            for c in 0..<4 { mesh.vertexData.storeUInt32(w[c].bitPattern, at: o + c * 4) }
        }
    }

    private func checkedJoints() throws -> [SIMD4<UInt16>]? {
        do { return try mesh.joints(jointCount: animation.jointNodes.count) } catch { throw ImportError.invalid("joint index is out of bounds") }
    }

    /// Desktop `rotateVRMMesh`: VRM 0 models face -z, so turn them half way round the y axis.
    mutating func rotateVRM() {
        guard let pos = mesh.attribute(.position), pos.componentType == .float else { return }
        let stride = mesh.vertexSize
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for i in 0..<mesh.vertexCount {
            let o = i * stride + pos.offset
            let v = SIMD3(mesh.vertexData.float(at: o), mesh.vertexData.float(at: o + 4), mesh.vertexData.float(at: o + 8))
            let n = SIMD3(-v.x, v.y, -v.z)
            mesh.vertexData.storeUInt32(n.x.bitPattern, at: o)
            mesh.vertexData.storeUInt32(n.z.bitPattern, at: o + 8)
            lo = simd_min(lo, n)
            hi = simd_max(hi, n)
        }
        if let normal = mesh.attribute(.normal), normal.componentType == .packedNormal {
            for i in 0..<mesh.vertexCount {
                let o = i * stride + normal.offset
                let n = GLTFLoader.unpackNormal(mesh.vertexData.loadUInt32(at: o))
                mesh.vertexData.storeUInt32(GLTFLoader.packNormal(SIMD4(-n.x, n.y, -n.z, 0)), at: o)
            }
        }
        for i in animation.nodes.indices {
            animation.nodes[i].inverseBindMatrix.columns.3.x *= -1
            animation.nodes[i].inverseBindMatrix.columns.3.z *= -1
            let t = animation.nodes[i].translation
            animation.nodes[i].translation = SIMD4(-t.x, t.y, -t.z, 0)
        }
        mesh.aabbMin = lo
        mesh.aabbMax = hi
    }
}

// MARK: - Loading

/// The parsed glTF document (upstream `GLTFData`).
private struct GLTFLoader {
    struct Buffer { var data: [UInt8] }
    struct BufferView { var buffer = 0, byteLength = 0, byteOffset = 0, byteStride = 0, name = "" }
    struct Accessor { var bufferView = 0, byteOffset = 0, componentType = 0, count = 0, type = "" }
    struct Texture { var source = 0 }
    struct TextureRef { var index: Int }
    struct RawImage { var name = "", uri = "", bufferView = 0, mimeType = "" }
    struct Primitive { var attributes: [String: Int] = [:], indices: Int?, material = 0, mode = 4 }
    struct Node {
        var children: [Int] = []
        var name = ""
        var matrix = matrix_identity_float4x4
        var rotation = SIMD4<Float>(0, 0, 0, 1)
        var mesh: Int?
        var skin: Int?
        var scale = SIMD3<Float>(1, 1, 1)
        var translation = SIMD3<Float>(0, 0, 0)
    }
    struct RawMaterial {
        var name = "", alphaMode = "OPAQUE", doubleSided = false
        var specularGlossiness = false
        var diffuseFactor = SIMD4<Float>(1, 1, 1, 1), diffuseTexture: TextureRef?
        var glossinessFactor: Float = 1
        var baseColorFactor = SIMD4<Float>(1, 1, 1, 1), baseColorTexture: TextureRef?
        var metallicRoughnessTexture: TextureRef?
        var metallicFactor: Float = 1, roughnessFactor: Float = 1
        var emissiveTexture: TextureRef?, emissiveFactor = SIMD3<Float>(0, 0, 0), emissiveStrength: Float = 1
        var normalTexture: TextureRef?
    }
    enum Path { case translation, rotation, scale, weights }
    struct Channel { var sampler: Int, targetNode: Int, path: Path }
    enum Interpolation { case linear, step, cubicSpline }
    struct Sampler { var input: Int, output: Int, interpolation: Interpolation }
    struct Animation { var name = "", channels: [Channel] = [], samplers: [Sampler] = [] }
    struct Skin { var inverseBindMatrices = -1, joints: [Int] = [] }
    struct Present { var normal = false, colour = false, uv0 = false, joints = false, weights = false, tangent = false }

    var buffers: [Buffer] = []
    var bufferViews: [BufferView] = []
    var accessors: [Accessor] = []
    var images: [RawImage] = []
    var textures: [Texture] = []
    var materials: [RawMaterial] = []
    var meshes: [[Primitive]] = []
    var nodes: [Node] = []
    var animations: [Animation] = []
    var skins: [Skin] = []
    var scenes: [[Int]] = []
    var scene = 0
    var vrmHumanBones: [String: Int]?
    var present = Present()

    static func fail(_ why: String) -> GLTFImport.ImportError { .invalid(why) }

    // MARK: GLB container

    static func loadGLB(_ bytes: [UInt8]) throws -> GLTFImport {
        func u32(_ o: Int) throws -> UInt32 {
            guard o >= 0, o + 4 <= bytes.count else { throw fail("unexpected end of file") }
            return bytes.loadUInt32(at: o)
        }
        guard try u32(0) == 0x4654_6C67 else { throw fail("Invalid magic number in header") }
        let jsonLength = Int(try u32(12))
        guard try u32(16) == 0x4E4F_534A else { throw fail("Expected JSON chunk type") }
        let jsonEnd = 20 + jsonLength
        guard jsonEnd <= bytes.count else { throw fail("JSON Chunk too large.") }
        // The BIN chunk should be 4-byte aligned, but some files don't align it.
        var binHeader = (jsonEnd + 3) & ~3
        let alignedIsBin = try binHeader + 8 <= bytes.count && u32(binHeader + 4) == 0x004E_4942
        if !alignedIsBin {
            binHeader = jsonEnd
            guard (try u32(binHeader + 4)) == 0x004E_4942 else { throw fail("Expected BIN chunk type") }
        }
        let binLength = Int(try u32(binHeader))
        guard binHeader + 8 + binLength <= bytes.count else { throw fail("Bin buf chunk too large.") }
        let bin = Array(bytes[(binHeader + 8) ..< (binHeader + 8 + binLength)])

        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: Data(bytes[20 ..< jsonEnd]), options: [.fragmentsAllowed])
        } catch {
            throw fail("invalid JSON")
        }
        var loader = GLTFLoader()
        try loader.parse(json, glbBuffer: bin)
        return try loader.build()
    }

    // MARK: JSON

    typealias Object = [String: Any]

    static func object(_ v: Any?, _ what: String) throws -> Object {
        guard let o = v as? Object else { throw fail("Expected \(what) to be an object.") }
        return o
    }
    static func array(_ v: Any?, _ what: String) throws -> [Any] {
        guard let a = v as? [Any] else { throw fail("Expected \(what) to be an array.") }
        return a
    }
    static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        return (v as? NSNumber)?.doubleValue
    }
    static func uint(_ v: Any?, _ what: String) throws -> Int {
        guard let d = number(v), d >= 0, d == d.rounded(), d < 1e15 else { throw fail("Expected \(what) to be a non-negative integer.") }
        return Int(d)
    }
    static func int(_ v: Any?, _ what: String) throws -> Int {
        guard let d = number(v), d == d.rounded(), abs(d) < 1e15 else { throw fail("Expected \(what) to be an integer.") }
        return Int(d)
    }
    static func uint(_ o: Object, _ key: String) throws -> Int {
        guard o[key] != nil else { throw fail("missing \(key)") }
        return try uint(o[key], key)
    }
    static func uint(_ o: Object, _ key: String, default d: Int) throws -> Int {
        try o[key] == nil ? d : uint(o[key], key)
    }
    static func int(_ o: Object, _ key: String, default d: Int) throws -> Int {
        try o[key] == nil ? d : int(o[key], key)
    }
    static func float(_ o: Object, _ key: String, default d: Float) throws -> Float {
        guard let v = o[key] else { return d }
        guard let n = number(v) else { throw fail("Expected \(key) to be a number.") }
        return Float(n)
    }
    static func string(_ o: Object, _ key: String) throws -> String {
        guard let s = o[key] as? String else { throw fail("Expected \(key) to be a string.") }
        return s
    }
    static func string(_ o: Object, _ key: String, default d: String) throws -> String {
        try o[key] == nil ? d : string(o, key)
    }
    static func floats(_ o: Object, _ key: String, count: Int) throws -> [Float]? {
        guard let v = o[key] else { return nil }
        let a = try array(v, key)
        guard a.count == count else { throw fail("Expected \(count) elements in \(key) array.") }
        return try a.map { guard let n = number($0) else { throw fail("Expected numbers in \(key).") }; return Float(n) }
    }
    static func texture(_ o: Object, _ key: String) throws -> TextureRef? {
        guard o[key] != nil else { return nil }
        let t = try object(o[key], key)
        let index = try uint(t, "index", default: Int.max)
        return index == Int.max ? nil : TextureRef(index: index)
    }

    mutating func parse(_ json: Any, glbBuffer: [UInt8]) throws {
        let root = try Self.object(json, "root")

        for b in try Self.array(root["buffers"] ?? [Any](), "buffers") {
            let node = try Self.object(b, "buffer")
            if node["uri"] != nil {
                let uri = try Self.string(node, "uri")
                guard uri.hasPrefix("data:") else { throw Self.fail("buffers in other files aren't supported") }
                let prefixes = ["data:application/octet-stream;base64,", "data:application/gltf-buffer;base64,"]
                guard let prefix = prefixes.first(where: { uri.hasPrefix($0) }) else {
                    throw Self.fail("Expected prefix \(prefixes[0]) or \(prefixes[1]) in URI")
                }
                buffers.append(Buffer(data: Self.base64(String(uri.dropFirst(prefix.count)))))
            } else {
                buffers.append(Buffer(data: glbBuffer))
            }
        }

        for v in try Self.array(root["bufferViews"] ?? [Any](), "bufferViews") {
            let node = try Self.object(v, "bufferView")
            bufferViews.append(BufferView(
                buffer: try Self.uint(node, "buffer"), byteLength: try Self.uint(node, "byteLength"),
                byteOffset: try Self.uint(node, "byteOffset", default: 0), byteStride: try Self.uint(node, "byteStride", default: 0),
                name: try Self.string(node, "name", default: "")))
        }

        for a in try Self.array(root["accessors"] ?? [Any](), "accessors") {
            let node = try Self.object(a, "accessor")
            accessors.append(Accessor(
                bufferView: try Self.uint(node, "bufferView", default: 0), byteOffset: try Self.uint(node, "byteOffset", default: 0),
                componentType: try Self.uint(node, "componentType"), count: try Self.uint(node, "count"),
                type: try Self.string(node, "type")))
        }

        for i in try Self.array(root["images"] ?? [Any](), "images") {
            let node = try Self.object(i, "image")
            var image = RawImage(name: try Self.string(node, "name", default: ""))
            if node["uri"] != nil {
                image.uri = try Self.string(node, "uri")
            } else {
                image.bufferView = try Self.uint(node, "bufferView")
                image.mimeType = try Self.string(node, "mimeType")
            }
            images.append(image)
        }

        for t in try Self.array(root["textures"] ?? [Any](), "textures") {
            let node = try Self.object(t, "texture")
            textures.append(Texture(source: try Self.uint(node, "source", default: 0)))
        }

        for m in try Self.array(root["materials"] ?? [Any](), "materials") {
            let node = try Self.object(m, "material")
            var mat = RawMaterial()
            mat.name = try Self.string(node, "name", default: "")
            mat.alphaMode = try Self.string(node, "alphaMode", default: "OPAQUE")
            if let d = node["doubleSided"] {
                guard let b = d as? Bool else { throw Self.fail("Expected doubleSided to be a boolean.") }
                mat.doubleSided = b
            }
            if node["extensions"] != nil {
                let ext = try Self.object(node["extensions"], "extensions")
                if ext["KHR_materials_pbrSpecularGlossiness"] != nil {
                    mat.specularGlossiness = true
                    let pbr = try Self.object(ext["KHR_materials_pbrSpecularGlossiness"], "KHR_materials_pbrSpecularGlossiness")
                    if let f = try Self.floats(pbr, "diffuseFactor", count: 4) { mat.diffuseFactor = SIMD4(f[0], f[1], f[2], f[3]) }
                    mat.diffuseTexture = try Self.texture(pbr, "diffuseTexture")
                    _ = try Self.floats(pbr, "specularFactor", count: 3)
                    mat.glossinessFactor = try Self.float(pbr, "glossinessFactor", default: 1)
                    _ = try Self.texture(pbr, "specularGlossinessTexture")
                }
                if ext["KHR_materials_emissive_strength"] != nil {
                    let strength = try Self.object(ext["KHR_materials_emissive_strength"], "KHR_materials_emissive_strength")
                    mat.emissiveStrength = try Self.float(strength, "emissiveStrength", default: 1)
                }
            }
            if node["pbrMetallicRoughness"] != nil {
                let pbr = try Self.object(node["pbrMetallicRoughness"], "pbrMetallicRoughness")
                mat.baseColorTexture = try Self.texture(pbr, "baseColorTexture")
                if let f = try Self.floats(pbr, "baseColorFactor", count: 4) { mat.baseColorFactor = SIMD4(f[0], f[1], f[2], f[3]) }
                mat.roughnessFactor = try Self.float(pbr, "roughnessFactor", default: 1)
                mat.metallicFactor = try Self.float(pbr, "metallicFactor", default: 1)
                mat.metallicRoughnessTexture = try Self.texture(pbr, "metallicRoughnessTexture")
            }
            mat.emissiveTexture = try Self.texture(node, "emissiveTexture")
            if let f = try Self.floats(node, "emissiveFactor", count: 3) { mat.emissiveFactor = SIMD3(f[0], f[1], f[2]) }
            mat.normalTexture = try Self.texture(node, "normalTexture")
            materials.append(mat)
        }

        // Primitives with no material use a default one, added after the file's own.
        var defaultUsed = false
        for m in try Self.array(root["meshes"] ?? [Any](), "meshes") {
            let node = try Self.object(m, "mesh")
            var primitives: [Primitive] = []
            for p in try Self.array(node["primitives"], "primitives") {
                let pn = try Self.object(p, "primitive")
                var primitive = Primitive()
                for (name, value) in try Self.object(pn["attributes"], "attributes") {
                    primitive.attributes[name] = try Self.uint(value, name)
                }
                primitive.indices = try pn["indices"] == nil ? nil : Self.uint(pn, "indices")
                primitive.material = try Self.uint(pn, "material", default: materials.count)
                primitive.mode = try Self.uint(pn, "mode", default: 4)
                defaultUsed = defaultUsed || primitive.material == materials.count
                primitives.append(primitive)
            }
            meshes.append(primitives)
        }
        if defaultUsed {
            var mat = RawMaterial()
            mat.name = "default"
            mat.baseColorFactor = SIMD4(0.5, 0.5, 0.5, 1)
            mat.metallicFactor = 0
            mat.roughnessFactor = 0.5
            materials.append(mat)
        }

        for n in try Self.array(root["nodes"] ?? [Any](), "nodes") {
            let node = try Self.object(n, "node")
            var out = Node()
            out.name = try Self.string(node, "name", default: "")
            if node["mesh"] != nil { out.mesh = try Self.uint(node, "mesh") }
            if node["skin"] != nil { out.skin = try Self.uint(node, "skin") }
            if node["children"] != nil {
                out.children = try Self.array(node["children"], "children").map { try Self.uint($0, "child") }
            }
            if let r = try Self.floats(node, "rotation", count: 4) { out.rotation = SIMD4(r[0], r[1], r[2], r[3]) }
            if let s = try Self.floats(node, "scale", count: 3) { out.scale = SIMD3(s[0], s[1], s[2]) }
            if let t = try Self.floats(node, "translation", count: 3) { out.translation = SIMD3(t[0], t[1], t[2]) }
            if let m = try Self.floats(node, "matrix", count: 16) {
                out.matrix = simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]),
                                                     SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
            }
            nodes.append(out)
        }

        for a in try Self.array(root["animations"] ?? [Any](), "animations") {
            let node = try Self.object(a, "animation")
            var anim = Animation(name: try Self.string(node, "name", default: ""))
            for c in try Self.array(node["channels"], "channels") {
                let cn = try Self.object(c, "channel")
                let sampler = try Self.int(cn["sampler"], "sampler")
                let target = try Self.object(cn["target"], "target")
                // "When node isn't defined, channel should be ignored."
                let targetNode = try Self.int(target, "node", default: -1)
                guard targetNode != -1 else { continue }
                let path: Path
                switch try Self.string(target, "path") {
                case "translation": path = .translation
                case "rotation": path = .rotation
                case "scale": path = .scale
                case "weights": path = .weights
                case let other: throw Self.fail("invalid channel target path: \(other)")
                }
                anim.channels.append(Channel(sampler: sampler, targetNode: targetNode, path: path))
            }
            for s in try Self.array(node["samplers"], "samplers") {
                let sn = try Self.object(s, "sampler")
                let interpolation: Interpolation
                switch try Self.string(sn, "interpolation", default: "LINEAR") {
                case "LINEAR": interpolation = .linear
                case "STEP": interpolation = .step
                case "CUBICSPLINE": interpolation = .cubicSpline
                case let other: throw Self.fail("invalid interpolation: \(other)")
                }
                anim.samplers.append(Sampler(input: try Self.uint(sn, "input"), output: try Self.uint(sn, "output"), interpolation: interpolation))
            }
            animations.append(anim)
        }

        for s in try Self.array(root["skins"] ?? [Any](), "skins") {
            let node = try Self.object(s, "skin")
            var skin = Skin()
            skin.inverseBindMatrices = try Self.int(node, "inverseBindMatrices", default: -1)
            skin.joints = try Self.array(node["joints"], "joints").map { try Self.int($0, "joint") }
            skins.append(skin)
        }

        for s in try Self.array(root["scenes"] ?? [Any](), "scenes") {
            let node = try Self.object(s, "scene")
            scenes.append(try node["nodes"] == nil ? [] : Self.array(node["nodes"], "nodes").map { try Self.uint($0, "node") })
        }
        if root["scene"] != nil { scene = try Self.uint(root["scene"], "scene") }

        if root["extensions"] != nil, let vrm = try Self.object(root["extensions"], "extensions")["VRM"] {
            var bones: [String: Int] = [:]
            let vrmNode = try Self.object(vrm, "VRM")
            if vrmNode["humanoid"] != nil {
                let humanoid = try Self.object(vrmNode["humanoid"], "humanoid")
                for b in try Self.array(humanoid["humanBones"], "humanBones") {
                    let bone = try Self.object(b, "humanBone")
                    let name = try Self.string(bone, "bone")
                    let index = try Self.int(bone["node"], "node")
                    if bones[name] == nil { bones[name] = index }
                }
            }
            vrmHumanBones = bones
        }

        if root["extensionsRequired"] != nil {
            for e in try Self.array(root["extensionsRequired"], "extensionsRequired") {
                guard let name = e as? String else { throw Self.fail("Expected extension name to be a string.") }
                guard name == "KHR_materials_pbrSpecularGlossiness" || name == "KHR_materials_emissive_strength" else {
                    throw Self.fail("Unsupported extension that file requires: '\(name)'")
                }
            }
        }
    }

    static func base64(_ s: String) -> [UInt8] {
        [UInt8](Data(base64Encoded: s, options: .ignoreUnknownCharacters) ?? Data())
    }

    // MARK: Accessors

    static let componentByte = 5120, componentUnsignedByte = 5121, componentShort = 5122
    static let componentUnsignedShort = 5123, componentUnsignedInt = 5125, componentFloat = 5126

    static func componentSize(_ t: Int) -> Int {
        switch t {
        case componentShort, componentUnsignedShort: 2
        case componentUnsignedInt, componentFloat: 4
        default: 1
        }
    }

    static func componentCount(_ type: String) throws -> Int {
        switch type {
        case "SCALAR": 1
        case "VEC2": 2
        case "VEC3": 3
        case "VEC4", "MAT2": 4
        case "MAT3": 9
        case "MAT4": 16
        default: throw fail("Unknown type '\(type)'")
        }
    }

    func accessor(_ i: Int) throws -> Accessor {
        guard i >= 0, i < accessors.count else { throw Self.fail("accessor_index out of bounds.") }
        return accessors[i]
    }

    /// Where an accessor's values are: the buffer, the offset of the first and the stride, with
    /// upstream's bounds checks (`checkAccessorBounds`).
    func locate(_ a: Accessor, components expected: Int? = nil) throws -> (data: [UInt8], offset: Int, stride: Int) {
        guard a.bufferView < bufferViews.count else { throw Self.fail("buffer_view_index out of bounds.") }
        let view = bufferViews[a.bufferView]
        guard view.buffer < buffers.count else { throw Self.fail("buffer_index out of bounds.") }
        let data = buffers[view.buffer].data
        let offset = a.byteOffset + view.byteOffset
        let valueSize = Self.componentSize(a.componentType) * (try Self.componentCount(a.type))
        let stride = view.byteStride != 0 ? view.byteStride : valueSize
        guard a.count <= 1_000_000_000 else { throw Self.fail("accessor_count is too large: \(a.count)") }
        guard offset <= 1 << 40, stride <= 1 << 30 else { throw Self.fail("accessor tried to read out of bounds.") }
        guard valueSize <= stride else { throw Self.fail("Invalid stride for buffer view: \(stride) B") }
        if a.count > 0, offset + stride * (a.count - 1) + valueSize > data.count {
            throw Self.fail("accessor tried to read out of bounds.")
        }
        if let expected, try Self.componentCount(a.type) != expected {
            throw Self.fail("Invalid num components (type) for accessor.")
        }
        return (data, offset, stride)
    }

    func attribute(_ p: Primitive, _ name: String) throws -> Accessor {
        guard let i = p.attributes[name] else { throw Self.fail("Expected \(name) attribute.") }
        guard i < accessors.count else { throw Self.fail("attribute \(name) out of bounds.") }
        return accessors[i]
    }

    // MARK: Building the mesh

    mutating func build() throws -> GLTFImport {
        for primitives in meshes {
            for p in primitives {
                present.normal = present.normal || p.attributes["NORMAL"] != nil
                present.colour = present.colour || p.attributes["COLOR_0"] != nil
                present.uv0 = present.uv0 || p.attributes["TEXCOORD_0"] != nil
                present.joints = present.joints || p.attributes["JOINTS_0"] != nil
                present.weights = present.weights || p.attributes["WEIGHTS_0"] != nil
                present.tangent = present.tangent || p.attributes["TANGENT"] != nil
            }
        }
        guard scene < scenes.count else { throw Self.fail("scene index out of bounds.") }
        let roots = scenes[scene]

        // Animations with no skin play through the skinning system, with a skin of their own.
        if !animations.isEmpty && skins.isEmpty { skins.append(Skin()) }
        if !animations.isEmpty || (!skins.isEmpty && !skins[0].joints.isEmpty) {
            present.joints = true
            present.weights = true
        }

        var totalIndices = 0, totalVerts = 0
        for r in roots {
            guard r < nodes.count else { throw Self.fail("scene root node index out of bounds.") }
            try countMesh(nodes[r], depth: 0, indices: &totalIndices, verts: &totalVerts)
        }

        var mesh = BatchedMesh()
        var attributes = [BatchedMesh.VertexAttribute(type: .position, componentType: .float, offset: 0)]
        if present.normal { attributes.append(.init(type: .normal, componentType: .packedNormal, offset: 0)) }
        if present.tangent { attributes.append(.init(type: .tangent, componentType: .packedNormal, offset: 0)) }
        if present.colour { attributes.append(.init(type: .colour, componentType: .float, offset: 0)) }
        if present.uv0 { attributes.append(.init(type: .uv0, componentType: .float, offset: 0)) }
        if present.joints { attributes.append(.init(type: .joints, componentType: .uint16, offset: 0)) }
        if present.weights { attributes.append(.init(type: .weights, componentType: .float, offset: 0)) }
        let layout = BatchedMesh.layout(attributes)
        for i in attributes.indices { attributes[i].offset = layout.offsets[i] }
        mesh.attributes = attributes
        guard totalVerts.multipliedReportingOverflow(by: layout.size).partialValue <= Int(BatchedMesh.maxVertexDataSize),
              totalVerts <= Int(BatchedMesh.maxVertexDataSize) else { throw Self.fail("too many vertices") }
        mesh.vertexData = [UInt8](repeating: 0, count: layout.size * totalVerts)

        var out = MeshWriter(mesh: mesh)
        out.indices.reserveCapacity(totalIndices)
        for r in roots {
            try processNode(r, parent: matrix_identity_float4x4, &out)
        }
        mesh = out.mesh

        // Indices: 16 bits when every vertex fits, as upstream `setIndexDataFromIndices`.
        if totalVerts < 32768 {
            mesh.indexType = .uint16
            mesh.indexData = [UInt8](repeating: 0, count: out.indices.count * 2)
            for (i, v) in out.indices.enumerated() { mesh.indexData.storeUInt16(UInt16(truncatingIfNeeded: v), at: i * 2) }
        } else {
            mesh.indexType = .uint32
            mesh.indexData = [UInt8](repeating: 0, count: out.indices.count * 4)
            for (i, v) in out.indices.enumerated() { mesh.indexData.storeUInt32(v, at: i * 4) }
        }

        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        let stride = layout.size
        for v in 0..<totalVerts {
            let o = v * stride
            let p = SIMD3(mesh.vertexData.float(at: o), mesh.vertexData.float(at: o + 4), mesh.vertexData.float(at: o + 8))
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        mesh.aabbMin = lo
        mesh.aabbMax = hi

        let outImages = try images.indices.map { try image($0) }
        let outMaterials = try materials.indices.map { try material($0) }
        let animation = try buildAnimation()
        return GLTFImport(mesh: mesh, animation: animation, materials: outMaterials, images: outImages)
    }

    func countMesh(_ node: Node, depth: Int, indices: inout Int, verts: inout Int) throws {
        guard depth <= 256 else { throw Self.fail("Exceeded max depth while computing mesh capacity") }
        if let m = node.mesh {
            guard m < meshes.count else { throw Self.fail("mesh_index out of bounds.") }
            for p in meshes[m] where p.mode == 4 {
                let count = try attribute(p, "POSITION").count
                indices += try p.indices == nil ? count : accessor(p.indices!).count
                verts += count
                guard verts <= 1 << 28, indices <= 1 << 28 else { throw Self.fail("too many vertices") }
            }
        }
        for c in node.children {
            guard c < nodes.count else { throw Self.fail("node child index out of bounds") }
            try countMesh(nodes[c], depth: depth + 1, indices: &indices, verts: &verts)
        }
    }

    struct MeshWriter {
        var mesh: BatchedMesh
        var indices: [UInt32] = []
        var vertex = 0
    }

    mutating func processNode(_ index: Int, parent: simd_float4x4, _ out: inout MeshWriter) throws {
        let node = nodes[index]
        let staticTransform = skins.isEmpty
        let trans = GLMatrix.translation(node.translation)
        let rot = GLMatrix.rotation(GLMatrix.normalise(node.rotation))
        let scale = GLMatrix.scale(node.scale)
        let nodeTransform = GLMatrix.mul(GLMatrix.mul(GLMatrix.mul(GLMatrix.mul(parent, node.matrix), trans), rot), scale)

        if let m = node.mesh {
            for p in meshes[m] where p.mode == 4 {
                // A mesh node with no skin in a skinned file is animated rigidly: it becomes a joint.
                var useJoint: UInt16 = 0
                if !skins.isEmpty && node.skin == nil {
                    useJoint = UInt16(truncatingIfNeeded: skins[skins.count - 1].joints.count)
                    skins[skins.count - 1].joints.append(index)
                }
                try processPrimitive(p, transform: staticTransform ? nodeTransform : matrix_identity_float4x4,
                                     transformNormals: staticTransform, useJoint: useJoint, &out)
            }
        }
        for c in node.children {
            guard c < nodes.count else { throw Self.fail("node child index out of bounds") }
            try processNode(c, parent: nodeTransform, &out)
        }
    }

    func processPrimitive(_ p: Primitive, transform: simd_float4x4, transformNormals: Bool, useJoint: UInt16, _ out: inout MeshWriter) throws {
        let posAccessor = try attribute(p, "POSITION")
        let count = posAccessor.count
        let base = out.vertex
        let stride = out.mesh.vertexSize

        // Indices.
        let indexStart = out.indices.count
        if let indicesIndex = p.indices {
            let a = try accessor(indicesIndex)
            let (data, offset, s) = try locate(a, components: 1)
            out.mesh.batches.append(.init(indicesStart: UInt32(indexStart), numIndices: UInt32(a.count), materialIndex: UInt32(truncatingIfNeeded: p.material)))
            let b = UInt32(truncatingIfNeeded: base)
            switch a.componentType {
            case Self.componentUnsignedByte:
                for z in 0..<a.count { out.indices.append(UInt32(data[offset + z * s]) &+ b) }
            case Self.componentUnsignedShort:
                for z in 0..<a.count { out.indices.append(UInt32(data.loadUInt16(at: offset + z * s)) &+ b) }
            case Self.componentUnsignedInt:
                for z in 0..<a.count { out.indices.append(data.loadUInt32(at: offset + z * s) &+ b) }
            default:
                throw Self.fail("Invalid index accessor component type")
            }
        } else {
            out.mesh.batches.append(.init(indicesStart: UInt32(indexStart), numIndices: UInt32(count), materialIndex: UInt32(truncatingIfNeeded: p.material)))
            for z in 0..<count { out.indices.append(UInt32(z + base)) }
        }
        let primitiveIndexCount = out.indices.count - indexStart

        func dest(_ type: BatchedMesh.AttributeType) -> Int { out.mesh.attribute(type)!.offset }
        func checkAligned(_ offset: Int, _ s: Int) throws {
            guard offset % 4 == 0 else { throw Self.fail("source offset_base not multiple of 4") }
            guard s % 4 == 0 else { throw Self.fail("source byte stride not multiple of 4") }
        }
        func floats(_ data: [UInt8], _ o: Int, _ n: Int) -> SIMD4<Float> {
            var v = SIMD4<Float>(0, 0, 0, 0)
            for c in 0..<n { v[c] = data.float(at: o + c * 4) }
            return v
        }

        // Positions.
        do {
            let (data, offset, s) = try locate(posAccessor, components: 3)
            guard posAccessor.componentType == Self.componentFloat else { throw Self.fail("Invalid POSITION component type") }
            try checkAligned(offset, s)
            let d = dest(.position)
            for z in 0..<count {
                var v = floats(data, offset + s * z, 3)
                v.w = 1
                let w = GLMatrix.mul(transform, v)
                let o = (base + z) * stride + d
                out.mesh.vertexData.storeUInt32(w.x.bitPattern, at: o)
                out.mesh.vertexData.storeUInt32(w.y.bitPattern, at: o + 4)
                out.mesh.vertexData.storeUInt32(w.z.bitPattern, at: o + 8)
            }
        }

        let normalTransform = transformNormals ? GLMatrix.upperLeftInverseTranspose(transform) : matrix_identity_float4x4

        // Normals.
        if p.attributes["NORMAL"] != nil {
            let a = try attribute(p, "NORMAL")
            let (data, offset, s) = try locate(a, components: 3)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            guard a.componentType == Self.componentFloat else { throw Self.fail("Invalid POSITION component type") }
            try checkAligned(offset, s)
            let d = dest(.normal)
            for z in 0..<count {
                let n = GLMatrix.normalise(GLMatrix.mul(normalTransform, floats(data, offset + s * z, 3)))
                out.mesh.vertexData.storeUInt32(Self.packNormal(n), at: (base + z) * stride + d)
            }
        } else if present.normal {
            // Faceted: each triangle's geometric normal on its corners.
            let d = dest(.normal), pd = dest(.position)
            for z in 0..<count { out.mesh.vertexData.storeUInt32(Self.packNormal(SIMD4(0, 0, 1, 0)), at: (base + z) * stride + d) }
            let totalVerts = out.mesh.vertexData.count / stride
            for t in 0 ..< primitiveIndexCount / 3 {
                let v = (0..<3).map { Int(out.indices[indexStart + t * 3 + $0]) }
                guard v.allSatisfy({ $0 < totalVerts }) else { throw Self.fail("vert index out of bounds") }
                let q = v.map { i -> SIMD4<Float> in
                    let o = i * stride + pd
                    return SIMD4(out.mesh.vertexData.float(at: o), out.mesh.vertexData.float(at: o + 4), out.mesh.vertexData.float(at: o + 8), 1)
                }
                let packed = Self.packNormal(GLMatrix.normalise(GLMatrix.cross(q[1] - q[0], q[2] - q[0])))
                for i in v { out.mesh.vertexData.storeUInt32(packed, at: i * stride + d) }
            }
        }

        // Tangents.
        if p.attributes["TANGENT"] != nil {
            let a = try attribute(p, "TANGENT")
            let (data, offset, s) = try locate(a, components: 4)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            try checkAligned(offset, s)
            guard a.componentType == Self.componentFloat else { throw Self.fail("Invalid TANGENT component type") }
            let d = dest(.tangent)
            for z in 0..<count {
                let t = floats(data, offset + s * z, 4)
                var w = GLMatrix.normalise(GLMatrix.mul(normalTransform, SIMD4(t.x, t.y, t.z, 0)))
                w.w = t.w
                out.mesh.vertexData.storeUInt32(Self.packNormalWithW(w), at: (base + z) * stride + d)
            }
        } else if present.tangent {
            let d = dest(.tangent)
            for z in 0..<count { out.mesh.vertexData.storeUInt32(Self.packNormalWithW(SIMD4(0, 0, 1, 1)), at: (base + z) * stride + d) }
        }

        // Colours (the first three components).
        if p.attributes["COLOR_0"] != nil {
            let a = try attribute(p, "COLOR_0")
            let (data, offset, s) = try locate(a)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            let n = try Self.componentCount(a.type)
            guard n == 3 || n == 4 else { throw Self.fail("Invalid num components (type) for accessor.") }
            let d = dest(.colour)
            try copy(a, data, offset, s, components: 3, to: d, base: base, stride: stride, &out,
                     float: true, byteScale: 1 / 255, shortScale: 1 / 65535, what: "COLOR_0")
        } else if present.colour {
            let d = dest(.colour)
            for z in 0..<count { for c in 0..<3 { out.mesh.vertexData.storeUInt32(Float(1).bitPattern, at: (base + z) * stride + d + c * 4) } }
        }

        // Texture coordinates.
        if p.attributes["TEXCOORD_0"] != nil {
            let a = try attribute(p, "TEXCOORD_0")
            let (data, offset, s) = try locate(a, components: 2)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            let d = dest(.uv0)
            try copy(a, data, offset, s, components: 2, to: d, base: base, stride: stride, &out,
                     float: true, byteScale: 1 / 255, shortScale: 1 / 65535, what: "TEXCOORD_0")
        }
        // (Missing coordinates stay zero.)

        // Joints.
        if p.attributes["JOINTS_0"] != nil {
            let a = try attribute(p, "JOINTS_0")
            let (data, offset, s) = try locate(a, components: 4)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            let d = dest(.joints)
            for z in 0..<count {
                let o = offset + s * z
                for c in 0..<4 {
                    let j: UInt16
                    switch a.componentType {
                    case Self.componentUnsignedByte: j = UInt16(data[o + c])
                    case Self.componentUnsignedShort: j = data.loadUInt16(at: o + c * 2)
                    default: throw Self.fail("Unhandled component type for JOINTS_0")
                    }
                    out.mesh.vertexData.storeUInt16(j, at: (base + z) * stride + d + c * 2)
                }
            }
        } else if present.joints {
            let d = dest(.joints)
            for z in 0..<count { for c in 0..<4 { out.mesh.vertexData.storeUInt16(useJoint, at: (base + z) * stride + d + c * 2) } }
        }

        // Weights.
        if p.attributes["WEIGHTS_0"] != nil {
            let a = try attribute(p, "WEIGHTS_0")
            let (data, offset, s) = try locate(a, components: 4)
            guard a.count == count else { throw Self.fail("invalid accessor.count") }
            let d = dest(.weights)
            try copy(a, data, offset, s, components: 4, to: d, base: base, stride: stride, &out,
                     float: true, byteScale: 1 / 255, shortScale: 1 / 65535, what: "weights")
        } else if present.weights {
            let d = dest(.weights)
            for z in 0..<count { out.mesh.vertexData.storeUInt32(Float(1).bitPattern, at: (base + z) * stride + d) }
        }

        out.vertex += count
    }

    /// Upstream `copyData`: each value converted to float and scaled.
    func copy(_ a: Accessor, _ data: [UInt8], _ offset: Int, _ s: Int, components n: Int, to d: Int, base: Int, stride: Int,
              _ out: inout MeshWriter, float: Bool, byteScale: Float, shortScale: Float, what: String) throws {
        for z in 0..<a.count {
            let o = offset + s * z
            for c in 0..<n {
                let v: Float
                switch a.componentType {
                case Self.componentFloat: v = data.float(at: o + c * 4) * 1
                case Self.componentUnsignedByte: v = Float(data[o + c]) * byteScale
                case Self.componentUnsignedShort: v = Float(data.loadUInt16(at: o + c * 2)) * shortScale
                default: throw Self.fail("Invalid \(what) component type")
                }
                out.mesh.vertexData.storeUInt32(v.bitPattern, at: (base + z) * stride + d + c * 4)
            }
        }
    }

    // MARK: Images and materials

    static func sanitise(_ s: String) -> String {
        String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
    }

    static func fileExtension(mimeType: String) throws -> String {
        switch mimeType {
        case "image/bmp": "bmp"
        case "image/gif": "gif"
        case "image/jpeg": "jpg"
        case "image/png": "png"
        case "image/svg+xml": "svg"
        case "image/tiff": "tif"
        case "image/webp": "webp"
        default: throw fail("Unknown MIME type for image.")
        }
    }

    func image(_ i: Int) throws -> GLTFImport.Image {
        let image = images[i]
        if image.uri.isEmpty {
            guard image.bufferView < bufferViews.count else { throw Self.fail("buffer_view_index out of bounds.") }
            let view = bufferViews[image.bufferView]
            guard view.buffer < buffers.count else { throw Self.fail("buffer_index out of bounds.") }
            let data = buffers[view.buffer].data
            guard view.byteLength > 0 else { throw Self.fail("Image buffer view too small.") }
            guard view.byteLength <= 1_000_000_000 else { throw Self.fail("Image byte_length too large.") }
            guard view.byteOffset < data.count else { throw Self.fail("Invalid byte_offset.") }
            guard view.byteOffset + view.byteLength <= data.count else { throw Self.fail("Image buffer view too large.") }
            // Texture file names are sometimes in the buffer view's name.
            var name = image.name
            if name.isEmpty {
                name = view.name
                if let dot = name.lastIndex(of: ".") { name = String(name[..<dot]) }
            }
            return GLTFImport.Image(name: name.isEmpty ? "GLB_image" : Self.sanitise(name),
                                    fileExtension: try Self.fileExtension(mimeType: image.mimeType),
                                    bytes: Array(data[view.byteOffset ..< view.byteOffset + view.byteLength]))
        }
        if image.uri.hasPrefix("data:") {
            let rest = image.uri.dropFirst(5)
            guard let semicolon = rest.firstIndex(of: ";") else { throw Self.fail("Failed to parse mime type from image URI") }
            let mime = String(rest[..<semicolon])
            guard rest[semicolon...].hasPrefix(";base64,") else { throw Self.fail("Failed to parse base64 encoding type string from image URI") }
            let encoded = String(rest[semicolon...].dropFirst(8))
            return GLTFImport.Image(name: image.name.isEmpty ? "GLB_image" : Self.sanitise(image.name),
                                    fileExtension: try Self.fileExtension(mimeType: mime), bytes: Self.base64(encoded))
        }
        // In another file, which we don't have.
        let file = image.uri.split(separator: "/").last.map(String.init) ?? image.uri
        let ext = file.split(separator: ".").count > 1 ? String(file.split(separator: ".").last!) : ""
        return GLTFImport.Image(name: file, fileExtension: ext, bytes: nil)
    }

    func imageIndex(_ t: TextureRef?) throws -> Int? {
        guard let t else { return nil }
        guard t.index < textures.count else { throw Self.fail("texture_index out of bounds.") }
        let source = textures[t.index].source
        guard source < images.count else { throw Self.fail("image_index out of bounds.") }
        return source
    }

    func material(_ i: Int) throws -> GLTFImport.Material {
        let m = materials[i]
        var out = GLTFImport.Material(name: m.name)
        out.colour = SIMD3(m.baseColorFactor.x, m.baseColorFactor.y, m.baseColorFactor.z)
        out.alpha = m.baseColorFactor.w
        out.colourTexture = try imageIndex(m.baseColorTexture)
        out.roughness = m.roughnessFactor
        out.metallic = m.metallicFactor
        out.metallicRoughnessTexture = try imageIndex(m.metallicRoughnessTexture)
        if m.specularGlossiness {
            out.colour = SIMD3(m.diffuseFactor.x, m.diffuseFactor.y, m.diffuseFactor.z)
            out.alpha = m.diffuseFactor.w
            if let t = try imageIndex(m.diffuseTexture) { out.colourTexture = t }
            out.roughness = powf(1 - m.glossinessFactor, 0.6666666)
        }
        out.emissive = m.emissiveFactor * m.emissiveStrength
        out.emissiveTexture = try imageIndex(m.emissiveTexture)
        out.normalTexture = try imageIndex(m.normalTexture)
        if m.alphaMode == "OPAQUE" { out.alpha = 1 }
        out.doubleSided = m.doubleSided
        return out
    }

    // MARK: Animation

    func buildAnimation() throws -> AnimationData {
        var anim = AnimationData()
        anim.nodes = nodes.map { n in
            AnimationData.Node(translation: SIMD4(n.translation, 0),
                               rotation: simd_quatf(ix: n.rotation.x, iy: n.rotation.y, iz: n.rotation.z, r: n.rotation.w),
                               scale: SIMD4(n.scale, 0), name: n.name, parentIndex: -1)
        }
        for (i, n) in nodes.enumerated() {
            for c in n.children {
                guard c < anim.nodes.count else { throw Self.fail("invalid child_index") }
                anim.nodes[c].parentIndex = i
            }
        }

        // Parents before children, by a depth-first walk from the roots.
        var stack = anim.nodes.indices.filter { anim.nodes[$0].parentIndex == -1 }
        var seen = Set<Int>()
        while let i = stack.popLast() {
            guard seen.insert(i).inserted else { throw Self.fail("Nodes are not a strict tree") }
            anim.sortedNodes.append(i)
            stack.append(contentsOf: nodes[i].children)
        }

        // Keyframe time and value lists, renumbered in order of first use.
        var newInput: [Int: Int] = [:], newOutput: [Int: Int] = [:]
        var inputOrder: [Int] = [], outputOrder: [Int] = []
        for a in animations {
            for c in a.channels {
                guard c.sampler >= 0, c.sampler < a.samplers.count else { throw Self.fail("invalid sampler index") }
                let s = a.samplers[c.sampler]
                guard s.input < accessors.count, s.output < accessors.count else { throw Self.fail("invalid anim sampler accessor index") }
                guard s.input < 1_000_000, s.output < 1_000_000 else { throw Self.fail("invalid animation input accessor") }
            }
        }
        for a in animations {
            for c in a.channels {
                let s = a.samplers[c.sampler]
                if newInput[s.input] == nil { newInput[s.input] = inputOrder.count; inputOrder.append(s.input) }
                if newOutput[s.output] == nil { newOutput[s.output] = outputOrder.count; outputOrder.append(s.output) }
            }
        }
        // Upstream sizes these one larger than it fills.
        anim.keyframeTimes = Array(repeating: AnimationData.KeyframeTimes(times: []), count: inputOrder.count + 1)
        anim.outputData = Array(repeating: [], count: outputOrder.count + 1)
        for old in inputOrder.sorted() {
            let a = try accessor(old)
            guard a.componentType == Self.componentFloat else { throw Self.fail("anim input component_type was not float") }
            guard a.type == "SCALAR" else { throw Self.fail("anim input type was not SCALAR") }
            let (data, offset, s) = try locate(a, components: 1)
            anim.keyframeTimes[newInput[old]!].times = (0..<a.count).map { data.float(at: offset + s * $0) }
        }
        for old in outputOrder.sorted() {
            let a = try accessor(old)
            guard a.componentType == Self.componentFloat else { throw Self.fail("anim output component_type was not float") }
            let (data, offset, s) = try locate(a)
            let n = try Self.componentCount(a.type)
            guard n == 1 || n == 3 || n == 4 else { throw Self.fail("Animation: num components must be 1, 3 or 4.") }
            anim.outputData[newOutput[old]!] = (0..<a.count).map { z in
                var v = SIMD4<Float>(0, 0, 0, 0)
                for c in 0..<n { v[c] = data.float(at: offset + s * z + c * 4) }
                return v
            }
        }

        for a in animations {
            var channels = [AnimationData.Channels](repeating: .init(), count: nodes.count)
            for c in a.channels {
                let s = a.samplers[c.sampler]
                guard s.interpolation != .cubicSpline else {
                    throw Self.fail("Only linear and step interpolation types supported currently for animations.")
                }
                let input = try accessor(s.input), output = try accessor(s.output)
                guard input.count == output.count else {
                    throw Self.fail("Animation: The number output of elements must equal the number of input elements.")
                }
                guard c.targetNode >= 0, c.targetNode < nodes.count else { throw Self.fail("channel.target_node is invalid.") }
                let i = Int32(newInput[s.input]!), o = Int32(newOutput[s.output]!)
                let components = try Self.componentCount(output.type)
                switch c.path {
                case .translation:
                    channels[c.targetNode].translationInput = i
                    channels[c.targetNode].translationOutput = o
                    guard components == 3 else { throw Self.fail("invalid number of components for animated translation") }
                case .rotation:
                    channels[c.targetNode].rotationInput = i
                    channels[c.targetNode].rotationOutput = o
                    guard components == 4 else { throw Self.fail("invalid number of components for animated rotation") }
                case .scale:
                    channels[c.targetNode].scaleInput = i
                    channels[c.targetNode].scaleOutput = o
                    guard components == 3 else { throw Self.fail("invalid number of components for animated scale") }
                case .weights:
                    break
                }
            }
            anim.animations.append(AnimationData.Animation(name: a.name, channels: channels))
        }

        // The last skin, if there are several.
        if let skin = skins.last {
            var ibms = [simd_float4x4](repeating: matrix_identity_float4x4, count: skin.joints.count)
            if skin.inverseBindMatrices >= 0 {
                let a = try accessor(skin.inverseBindMatrices)
                guard a.componentType == Self.componentFloat else { throw Self.fail("anim inverse_bind_matrices component_type was not float") }
                guard a.type == "MAT4" else { throw Self.fail("anim inverse_bind_matrices type was not MAT4") }
                let (data, offset, s) = try locate(a)
                guard a.count <= ibms.count else { throw Self.fail("accessor.count had invalid size") }
                for i in 0..<a.count {
                    let o = offset + s * i
                    func col(_ c: Int) -> SIMD4<Float> {
                        SIMD4(data.float(at: o + c * 16), data.float(at: o + c * 16 + 4), data.float(at: o + c * 16 + 8), data.float(at: o + c * 16 + 12))
                    }
                    ibms[i] = simd_float4x4(columns: (col(0), col(1), col(2), col(3)))
                }
            }
            for (i, node) in skin.joints.enumerated() {
                guard node >= 0, node < anim.nodes.count else { throw Self.fail("node_index was invalid") }
                anim.nodes[node].inverseBindMatrix = ibms[i]
            }
            anim.jointNodes = skin.joints
        }

        anim.vrmHumanBones = vrmHumanBones
        for a in anim.animations {
            do { try anim.check(a) } catch { throw Self.fail("\(error)") }
        }
        anim.build()
        return anim
    }

    // MARK: Packing

    /// C's `(int)` of a float on x86: out of range and NaN give INT_MIN.
    static func toInt(_ v: Float) -> Int32 {
        v.isFinite && v > -2_147_483_648 && v < 2_147_483_648 ? Int32(v) : Int32.min
    }

    /// Upstream `batchedMeshPackNormal`.
    static func packNormal(_ n: SIMD4<Float>) -> UInt32 {
        let s = n * 511
        let packed = (toInt(s.x) & 1023) | ((toInt(s.y) & 1023) << 10) | ((toInt(s.z) & 1023) << 20)
        return UInt32(bitPattern: packed)
    }

    /// Upstream `batchedMeshPackNormalWithW`.
    static func packNormalWithW(_ n: SIMD4<Float>) -> UInt32 {
        let s = n * 511
        let packed = (toInt(s.x) & 1023) | ((toInt(s.y) & 1023) << 10) | ((toInt(s.z) & 1023) << 20) | (toInt(n.w) &<< 30)
        return UInt32(bitPattern: packed)
    }

    /// Upstream `batchedMeshUnpackNormal` (not normalised).
    static func unpackNormal(_ p: UInt32) -> SIMD3<Float> {
        func signed10(_ bits: UInt32) -> Float { Float(Int32(bitPattern: (bits & 1023) << 22) >> 22) }
        return SIMD3(signed10(p), signed10(p >> 10), signed10(p >> 20)) * (1 / 511 as Float)
    }
}

/// glare-core's matrix maths, with its order of operations, so results match it to the bit.
enum GLMatrix {
    /// `Matrix4f * Vec4f`: (x c0 + y c1) + (z c2 + w c3).
    static func mul(_ m: simd_float4x4, _ v: SIMD4<Float>) -> SIMD4<Float> {
        let a = m.columns.0 * v.x
        let b = m.columns.1 * v.y
        let c = m.columns.2 * v.z
        let d = m.columns.3 * v.w
        return (a + b) + (c + d)
    }

    /// `Matrix4f * Matrix4f`: each column ((b0 c.x + b1 c.y) + b2 c.z) + b3 c.w.
    static func mul(_ b: simd_float4x4, _ c: simd_float4x4) -> simd_float4x4 {
        func col(_ v: SIMD4<Float>) -> SIMD4<Float> {
            let p = b.columns.0 * v.x
            let q = b.columns.1 * v.y
            let r = b.columns.2 * v.z
            let s = b.columns.3 * v.w
            return ((p + q) + r) + s
        }
        return simd_float4x4(columns: (col(c.columns.0), col(c.columns.1), col(c.columns.2), col(c.columns.3)))
    }

    static func dot(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        let p = a * b
        return (p.x + p.y) + (p.z + p.w)
    }

    static func normalise(_ v: SIMD4<Float>) -> SIMD4<Float> {
        v / dot(v, v).squareRoot()
    }

    static func cross(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        let x = a.y * b.z - a.z * b.y
        let y = a.z * b.x - a.x * b.z
        let z = a.x * b.y - a.y * b.x
        return SIMD4(x, y, z, 0)
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }

    static func scale(_ s: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(diagonal: SIMD4(s, 1))
    }

    /// `Quat::toMatrix` for a unit quaternion (x, y, z, w).
    static func rotation(_ q: SIMD4<Float>) -> simd_float4x4 {
        let x = q.x, y = q.y, z = q.z, w = q.w
        let c0 = SIMD3(-(y * y + z * z), x * y + w * z, x * z - w * y) * 2
        let c1 = SIMD3(x * y - w * z, -(x * x + z * z), y * z + w * x) * 2
        let c2 = SIMD3(x * z + w * y, y * z - w * x, -(x * x + y * y)) * 2
        return simd_float4x4(columns: (SIMD4(SIMD3(1, 0, 0) + c0, 0), SIMD4(SIMD3(0, 1, 0) + c1, 0),
                                       SIMD4(SIMD3(0, 0, 1) + c2, 0), SIMD4(0, 0, 0, 1)))
    }

    /// `Matrix4f::getUpperLeftInverseTranspose`; identity for a singular matrix.
    static func upperLeftInverseTranspose(_ m: simd_float4x4) -> simd_float4x4 {
        let c0 = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)
        let c1 = SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z)
        let c2 = SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        func s201(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.z, v.x, v.y) }
        func s120(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.y, v.z, v.x) }
        let upper = (c0.x * c1.y * c2.z + c0.z * c1.x * c2.y) + c0.y * c1.z * c2.x
        let lower = (c0.z * c1.y * c2.x + c0.y * c1.x * c2.z) + c0.x * c1.z * c2.y
        let det = upper - lower
        guard det != 0 else { return matrix_identity_float4x4 }
        let n0 = s120(c1) * s201(c2) - s120(c2) * s201(c1)
        let n1 = s120(c2) * s201(c0) - s120(c0) * s201(c2)
        let n2 = s120(c0) * s201(c1) - s120(c1) * s201(c0)
        let r = 1 / det
        return simd_float4x4(columns: (SIMD4(n0 * r, 0), SIMD4(n1 * r, 0), SIMD4(n2 * r, 0), SIMD4(0, 0, 0, 1)))
    }
}
