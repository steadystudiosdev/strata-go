import CMeshopt
import SubstrataProtocol
import simd

/// A skeleton and its animations: a port of glare-core graphics/AnimationData.cpp
/// (`readFromStream`, `checkDataIsValid` and `build`). Avatars' `.bmesh` files carry one after
/// their geometry (`BatchedMesh.animationData`), and each shared movement or gesture animation
/// is a `.subanim` file holding one.
///
/// Node transforms follow glTF: each node has a translation, rotation and scale relative to its
/// parent, and an animation channel replaces one of the three with values sampled over time.
public struct AnimationData: Sendable, Equatable {
    /// A node of the skeleton (upstream `AnimationNodeData`).
    public struct Node: Sendable, Equatable {
        /// From the glTF skin: object space to this joint's space in the bind pose.
        public var inverseBindMatrix: simd_float4x4
        /// The node's resting transform relative to its parent.
        public var translation: SIMD4<Float>
        public var rotation: simd_quatf
        public var scale: SIMD4<Float>
        public var name: String
        /// -1 for a root.
        public var parentIndex: Int
        /// Set by retargeting an animation made for another skeleton onto this one: applied
        /// between the parent's transform and this node's own. Identity otherwise.
        public var retargetAdjustment: simd_float4x4 = matrix_identity_float4x4

        public init(inverseBindMatrix: simd_float4x4 = matrix_identity_float4x4, translation: SIMD4<Float> = .zero,
                    rotation: simd_quatf = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), scale: SIMD4<Float> = SIMD4(1, 1, 1, 0),
                    name: String = "", parentIndex: Int = -1) {
            self.inverseBindMatrix = inverseBindMatrix
            self.translation = translation
            self.rotation = rotation
            self.scale = scale
            self.name = name
            self.parentIndex = parentIndex
        }
    }

    /// Which keyframe times and values animate one node (upstream `PerAnimationNodeData`).
    /// Each is an index into `keyframeTimes` or `outputData`, or -1 when that part isn't animated.
    public struct Channels: Sendable, Equatable {
        public var translationInput: Int32 = -1
        public var translationOutput: Int32 = -1
        public var rotationInput: Int32 = -1
        public var rotationOutput: Int32 = -1
        public var scaleInput: Int32 = -1
        public var scaleOutput: Int32 = -1

        public init() {}

        var inputs: [Int32] { [translationInput, rotationInput, scaleInput] }
    }

    /// One animation, such as "Idle" or "Walking" (upstream `AnimationDatum`).
    public struct Animation: Sendable, Equatable {
        public var name: String
        /// One per node, in node order.
        public var channels: [Channels]
        /// Seconds: the last keyframe time of any channel (upstream `anim_len`, set by `build`).
        public var length: Float = 0
        /// The keyframe time lists this animation uses, ascending.
        public var usedInputAccessors: [Int] = []
    }

    /// A list of keyframe times, with upstream's check for equal spacing (`KeyFrameTimeInfo`),
    /// which lets a player find the current frame without searching.
    public struct KeyframeTimes: Sendable, Equatable {
        public var times: [Float]
        public var equallySpaced = false
        public var spacing: Float = 0
        public var recipSpacing: Float = 0

        public init(times: [Float]) { self.times = times }
    }

    public var nodes: [Node] = []
    /// Node indices with every parent before its children.
    public var sortedNodes: [Int] = []
    /// The skin's joints: a vertex's joint index n means node `jointNodes[n]`.
    public var jointNodes: [Int] = []
    public var keyframeTimes: [KeyframeTimes] = []
    /// Translations, rotations (x, y, z, w) or scales, one list per output accessor.
    public var outputData: [[SIMD4<Float>]] = []
    public var animations: [Animation] = []
    /// VRM avatars name their human bones (bone name to node index). Nil for other models.
    public var vrmHumanBones: [String: Int]?

    public init() {}

    public enum DecodeError: Error, Equatable, CustomStringConvertible {
        case invalid(String)
        public var description: String {
            switch self { case .invalid(let why): "animation data: \(why)" }
        }
    }

    /// Upstream `ANIMATION_DATA_VERSION`.
    static let latestVersion: UInt32 = 4
    static let compressionNone: UInt32 = 0
    static let compressionQuatMeshoptZstd: UInt32 = 1

    public func animationIndex(named name: String) -> Int? { animations.firstIndex { $0.name == name } }
    public func nodeIndex(named name: String) -> Int? { nodes.firstIndex { $0.name == name } }

    // MARK: - Reading

    /// Reads a `.subanim` file: "SUBA", then animation data holding exactly one animation
    /// (upstream gui_client/AnimationManager.cpp `loadAnimFromStream`).
    public static func decodeSubanim(_ bytes: [UInt8]) throws -> AnimationData {
        guard bytes.count >= 4, bytes[0..<4] == [0x53, 0x55, 0x42, 0x41] else {
            throw DecodeError.invalid("not a .subanim file (no SUBA magic)")
        }
        var r = BinaryReader(bytes, offset: 4)
        let data = try read(from: &r)
        guard data.animations.count == 1 else {
            throw DecodeError.invalid(".subanim file must have exactly one animation in it.")
        }
        return data
    }

    /// Upstream `AnimationData::readFromStream`, versions 1 to 4.
    public static func read(from r: inout BinaryReader) throws -> AnimationData {
        let version = try r.readUInt32()
        guard version <= latestVersion else { throw DecodeError.invalid("Invalid animation data version: \(version)") }
        if version <= 3 {
            try r.skip(64) // skeleton_root_transform, unused.
        }

        var d = AnimationData()
        let nodeCount = try count(&r, max: 100_000, "num nodes")
        d.nodes.reserveCapacity(nodeCount)
        for _ in 0..<nodeCount { d.nodes.append(try readNode(&r)) }

        d.sortedNodes = try readInts(&r)
        d.jointNodes = try readInts(&r)

        if version >= 2 {
            let n = try count(&r, max: 100_000, "num")
            for _ in 0..<n {
                d.keyframeTimes.append(KeyframeTimes(times: try readFloats(&r)))
            }
            let outputs = try count(&r, max: 100_000, "num")
            for _ in 0..<outputs {
                d.outputData.append(version <= 3 ? try readVec4s(&r) : try readOutput(&r))
            }
        }

        let animationCount = try count(&r, max: 10_000, "num anims")
        for _ in 0..<animationCount {
            let name = try r.readString(maxLength: 10_000)
            let channelCount = try count(&r, max: 100_000, "num")
            var channels: [Channels] = []
            channels.reserveCapacity(channelCount)
            for _ in 0..<channelCount {
                var c = Channels()
                c.translationInput = try r.readInt32()
                c.translationOutput = try r.readInt32()
                c.rotationInput = try r.readInt32()
                c.rotationOutput = try r.readInt32()
                c.scaleInput = try r.readInt32()
                c.scaleOutput = try r.readInt32()
                channels.append(c)
            }
            if version == 1 {
                // Each animation carried its own times and values; append them to the shared
                // lists and offset its accessors to match.
                let timesOffset = Int32(d.keyframeTimes.count), outputOffset = Int32(d.outputData.count)
                let n = try count(&r, max: 100_000, "num")
                for _ in 0..<n { d.keyframeTimes.append(KeyframeTimes(times: try readFloats(&r))) }
                let m = try count(&r, max: 100_000, "num")
                for _ in 0..<m { d.outputData.append(try readVec4s(&r)) }
                for i in channels.indices {
                    func offset(_ v: inout Int32, _ by: Int32) { if v != -1 { v += by } }
                    offset(&channels[i].translationInput, timesOffset)
                    offset(&channels[i].rotationInput, timesOffset)
                    offset(&channels[i].scaleInput, timesOffset)
                    offset(&channels[i].translationOutput, outputOffset)
                    offset(&channels[i].rotationOutput, outputOffset)
                    offset(&channels[i].scaleOutput, outputOffset)
                }
            }
            let animation = Animation(name: name, channels: channels)
            try d.check(animation)
            d.animations.append(animation)
        }

        if version >= 3 {
            let present = try r.readUInt32()
            if present == 1 {
                var bones: [String: Int] = [:]
                let n = try r.readUInt32()
                for _ in 0..<n {
                    let bone = try r.readString(maxLength: 10_000)
                    // Not bounds-checked here, as upstream: checked where used.
                    bones[bone] = Int(try r.readInt32())
                }
                d.vrmHumanBones = bones
            }
        }

        try d.checkValid()
        d.build()
        for animation in d.animations where animation.channels.count < d.nodes.count {
            throw DecodeError.invalid("per_anim_node_data[a].size() was not >= nodes.size()")
        }
        return d
    }

    private static func count(_ r: inout BinaryReader, max: Int, _ what: String) throws -> Int {
        let n = try r.readUInt32()
        guard n <= max else { throw DecodeError.invalid("invalid \(what): \(n)") }
        return Int(n)
    }

    private static func readMatrix(_ r: inout BinaryReader) throws -> simd_float4x4 {
        // glare-core Matrix4f is column-major.
        var columns: [SIMD4<Float>] = []
        for _ in 0..<4 { columns.append(try readVec4(&r)) }
        return simd_float4x4(columns: (columns[0], columns[1], columns[2], columns[3]))
    }

    private static func readVec4(_ r: inout BinaryReader) throws -> SIMD4<Float> {
        SIMD4(try r.readFloat(), try r.readFloat(), try r.readFloat(), try r.readFloat())
    }

    private static func readNode(_ r: inout BinaryReader) throws -> Node {
        let inverseBind = try readMatrix(&r)
        let translation = try readVec4(&r)
        let q = try readVec4(&r)
        let scale = try readVec4(&r)
        let name = try r.readString(maxLength: 10_000)
        let parent = Int(try r.readInt32())
        return Node(inverseBindMatrix: inverseBind, translation: translation, rotation: simd_quatf(vector: q),
                    scale: scale, name: name, parentIndex: parent)
    }

    private static func readInts(_ r: inout BinaryReader) throws -> [Int] {
        let n = try count(&r, max: 100_000, "num")
        var result: [Int] = []
        result.reserveCapacity(n)
        for _ in 0..<n { result.append(Int(try r.readInt32())) }
        return result
    }

    private static func readFloats(_ r: inout BinaryReader) throws -> [Float] {
        let n = try count(&r, max: 100_000, "vec_size")
        var result: [Float] = []
        result.reserveCapacity(n)
        for _ in 0..<n { result.append(try r.readFloat()) }
        return result
    }

    private static func readVec4s(_ r: inout BinaryReader) throws -> [SIMD4<Float>] {
        let n = try count(&r, max: 100_000, "vec_size")
        var result: [SIMD4<Float>] = []
        result.reserveCapacity(n)
        for _ in 0..<n { result.append(try readVec4(&r)) }
        return result
    }

    /// A version 4 output list: plain, or quaternions filtered, meshopt-encoded and zstd-compressed.
    private static func readOutput(_ r: inout BinaryReader) throws -> [SIMD4<Float>] {
        let compression = try r.readUInt32()
        let n = try count(&r, max: 100_000, "vec_size")
        switch compression {
        case compressionNone:
            var result: [SIMD4<Float>] = []
            result.reserveCapacity(n)
            for _ in 0..<n { result.append(try readVec4(&r)) }
            return result

        case compressionQuatMeshoptZstd:
            let compressedSize = Int(try r.readUInt32())
            guard compressedSize <= r.remaining else {
                throw DecodeError.invalid("Compressed data extends past end of stream (file truncated?)")
            }
            let decompressed = try Zstd.decompress(try r.readBytes(compressedSize), maxOutput: 1_000_000)
            let stride = 4 * MemoryLayout<Int16>.size
            var decoded = [UInt8](repeating: 0, count: n * stride)
            let result = decoded.withUnsafeMutableBufferPointer { d in
                decompressed.withUnsafeBufferPointer { s in
                    meshopt_decodeVertexBuffer(d.baseAddress, n, stride, s.baseAddress, s.count)
                }
            }
            guard result == 0 else { throw DecodeError.invalid("meshopt_decodeVertexBuffer failed.") }
            var shorts = [Int16](repeating: 0, count: n * 4)
            for i in shorts.indices {
                shorts[i] = Int16(bitPattern: UInt16(decoded[2 * i]) | UInt16(decoded[2 * i + 1]) << 8)
            }
            decodeFilterQuat(&shorts, count: n)
            let k: Float = 1 / 32767
            var values: [SIMD4<Float>] = []
            values.reserveCapacity(n)
            for i in 0..<n {
                let x = Float(shorts[4 * i]), y = Float(shorts[4 * i + 1])
                let z = Float(shorts[4 * i + 2]), w = Float(shorts[4 * i + 3])
                values.append(SIMD4<Float>(x, y, z, w) * k)
            }
            return values

        default:
            throw DecodeError.invalid("Unknown compression type \(compression)")
        }
    }

    /// meshoptimizer's scalar `decodeFilterQuat`, in Swift so every platform gives the same
    /// bits (the SIMD versions differ by platform; the fixtures use the scalar one).
    static func decodeFilterQuat(_ data: inout [Int16], count: Int) {
        let scale: Float = 1 / Float(2).squareRoot()
        for i in 0..<count {
            let sf = Int32(data[i * 4 + 3]) | 3
            let ss = scale / Float(sf)
            let x = Float(data[i * 4 + 0]) * ss
            let y = Float(data[i * 4 + 1]) * ss
            let z = Float(data[i * 4 + 2]) * ss
            let ww: Float = 1 - x * x - y * y - z * z
            let w: Float = (ww >= 0 ? ww : 0).squareRoot()
            // Rounded, then C's int(float), which truncates towards zero.
            func rounded(_ v: Float) -> Int32 {
                let half: Float = v >= 0 ? 0.5 : -0.5
                let scaled: Float = v * 32767
                return Int32(scaled + half)
            }
            let xf = rounded(x), yf = rounded(y), zf = rounded(z)
            let wScaled: Float = w * 32767
            let wf = Int32(wScaled + 0.5)
            let qc = Int(data[i * 4 + 3] & 3)
            data[i * 4 + ((qc + 1) & 3)] = Int16(truncatingIfNeeded: xf)
            data[i * 4 + ((qc + 2) & 3)] = Int16(truncatingIfNeeded: yf)
            data[i * 4 + ((qc + 3) & 3)] = Int16(truncatingIfNeeded: zf)
            data[i * 4 + ((qc + 0) & 3)] = Int16(truncatingIfNeeded: wf)
        }
    }

    // MARK: - Checks and build

    /// Upstream `AnimationDatum::checkData`.
    func check(_ animation: Animation) throws {
        let times = keyframeTimes.count, outputs = outputData.count
        func require(_ ok: Bool, _ why: String) throws { if !ok { throw DecodeError.invalid(why) } }
        for c in animation.channels {
            for input in c.inputs { try require(input >= -1 && Int(input) < times, "invalid input accessor index") }
            for output in [c.translationOutput, c.rotationOutput, c.scaleOutput] {
                try require(output >= -1 && Int(output) < outputs, "invalid output accessor index")
            }
            for (input, output) in [(c.translationInput, c.translationOutput), (c.rotationInput, c.rotationOutput), (c.scaleInput, c.scaleOutput)] where input >= 0 {
                try require(!keyframeTimes[Int(input)].times.isEmpty, "invalid num keyframes")
                try require(output >= 0, "invalid output_accessor, must be >= 0 for >= 0 input accessor.")
                try require(keyframeTimes[Int(input)].times.count == outputData[Int(output)].count, "num keyframes != output_data size")
            }
        }
    }

    /// Upstream `checkDataIsValid` (the animations were checked as they were read).
    func checkValid() throws {
        func require(_ ok: Bool, _ why: String) throws { if !ok { throw DecodeError.invalid(why) } }
        for i in sortedNodes { try require(i >= 0 && i < nodes.count, "invalid sorted_nodes index") }
        for i in jointNodes { try require(i >= 0 && i < nodes.count, "invalid joint_nodes index") }
        for (i, node) in nodes.enumerated() {
            try require(node.parentIndex >= -1 && node.parentIndex < nodes.count && node.parentIndex != i, "invalid parent_index index")
        }
        try require(sortedNodes.count == nodes.count, "sorted_nodes.size() != nodes.size()")
        var position = [Int](repeating: -1, count: nodes.count)
        for (i, node) in sortedNodes.enumerated() {
            try require(position[node] == -1, "node appears twice in sorted_nodes")
            position[node] = i
        }
        for (i, node) in sortedNodes.enumerated() {
            let parent = nodes[node].parentIndex
            guard parent != -1 else { continue }
            try require(position[parent] != -1, "Parent is not in sorted nodes")
            try require(position[parent] <= i, "Parent is after in sorted nodes")
        }
    }

    /// Upstream `build`: each animation's length and used inputs, and which keyframe time
    /// lists are equally spaced.
    mutating func build() {
        for a in animations.indices {
            var length: Float = 0
            var used = Set<Int>()
            for c in animations[a].channels {
                for input in c.inputs where input != -1 {
                    length = max(length, keyframeTimes[Int(input)].times.last!)
                    used.insert(Int(input))
                }
            }
            animations[a].length = length
            animations[a].usedInputAccessors = used.sorted()
        }
        for i in keyframeTimes.indices {
            let times = keyframeTimes[i].times
            guard times.count >= 2 else {
                keyframeTimes[i].equallySpaced = false
                continue
            }
            let t0 = times[0], tBack = times[times.count - 1]
            let gap = (tBack - t0) / Float(times.count - 1)
            var equal = true
            for (z, t) in times.enumerated() {
                let expected = t0 + Float(z) * gap
                let diff = abs(t - expected)
                if diff.isNaN || diff > 1e-3 { equal = false; break }
            }
            keyframeTimes[i].equallySpaced = equal
            if equal {
                keyframeTimes[i].spacing = gap
                keyframeTimes[i].recipSpacing = Float(times.count - 1) / (tBack - t0)
            }
        }
    }
}

extension BatchedMesh {
    /// The skeleton and animations in `animationData`, decoded, or nil if the mesh has none.
    public func decodeAnimation() throws -> AnimationData? {
        guard let animationData else { return nil }
        var r = BinaryReader(animationData)
        return try AnimationData.read(from: &r)
    }
}
