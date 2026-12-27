/// A value that can come from a constant or a texture (upstream `ScalarVal`).
public struct ScalarValue: Hashable, Sendable {
    public var value: Float
    public var textureURL: String

    public init(_ value: Float, textureURL: String = "") {
        self.value = value
        self.textureURL = textureURL
    }
}

/// The look of one part of a world object (upstream `WorldMaterial`, shared/WorldMaterial.cpp).
/// Colours are non-linear sRGB.
public struct WorldMaterial: Hashable, Sendable {
    public var colour: SIMD3<Float> = SIMD3(repeating: 0.85)
    public var colourTextureURL = ""
    public var emission: SIMD3<Float> = .zero
    public var emissionTextureURL = ""
    public var normalMapURL = ""
    public var roughness = ScalarValue(0.5)
    public var metallicFraction = ScalarValue(0)
    public var opacity = ScalarValue(1)
    /// Row-major 2x2 texture coordinate matrix (a, b, c, d).
    public var textureMatrix: SIMD4<Float> = SIMD4(1, 0, 0, -1)
    public var emissionLuminousFluxOrLuminance: Float = 0
    public var flags: UInt32 = 0

    public init() {}

    /// Upstream `WORLD_MATERIAL_SERIALISATION_VERSION`. Servers write this version, length-prefixed.
    static let serialisationVersion: UInt32 = 8

    public static func read(from r: inout BinaryReader) throws -> WorldMaterial {
        let start = r.offset
        let version = try r.readUInt32()
        // Version 8 added the length prefix. Earlier versions only appear in old files on
        // the server's disk; the server always sends version 8 or later.
        guard version >= 8 else {
            throw BinaryReaderError.invalidValue("WorldMaterial: unhandled version \(version)")
        }
        let size = Int(try r.readUInt32())
        guard (8...65536).contains(size) else {
            throw BinaryReaderError.invalidValue("WorldMaterial: bad size \(size)")
        }

        var m = WorldMaterial()
        m.colour = try r.readVec3f()
        m.colourTextureURL = try r.readString(maxLength: WorldObject.maxURLLength)
        m.emission = try r.readVec3f()
        m.emissionTextureURL = try r.readString(maxLength: WorldObject.maxURLLength)
        m.roughness = try readScalar(&r)
        m.metallicFraction = try readScalar(&r)
        m.opacity = try readScalar(&r)
        let a = try r.readFloat(), b = try r.readFloat(), c = try r.readFloat(), d = try r.readFloat()
        m.textureMatrix = SIMD4(a, b, c, d)
        m.emissionLuminousFluxOrLuminance = try r.readFloat()
        m.flags = try r.readUInt32()
        m.normalMapURL = try r.readString(maxLength: WorldObject.maxURLLength)

        // Skip fields added by newer servers.
        let read = r.offset - start
        if read < size { try r.skip(size - read) }
        return m
    }

    public func write(to w: inout BinaryWriter) {
        let start = w.bytes.count
        w.writeUInt32(Self.serialisationVersion)
        w.writeUInt32(0) // Size, filled in below.
        w.writeVec3f(colour)
        w.writeString(colourTextureURL)
        w.writeVec3f(emission)
        w.writeString(emissionTextureURL)
        Self.writeScalar(roughness, &w)
        Self.writeScalar(metallicFraction, &w)
        Self.writeScalar(opacity, &w)
        w.writeFloat(textureMatrix.x); w.writeFloat(textureMatrix.y)
        w.writeFloat(textureMatrix.z); w.writeFloat(textureMatrix.w)
        w.writeFloat(emissionLuminousFluxOrLuminance)
        w.writeUInt32(flags)
        w.writeString(normalMapURL)
        w.patchUInt32(UInt32(w.bytes.count - start), at: start + 4)
    }

    private static func readScalar(_ r: inout BinaryReader) throws -> ScalarValue {
        let value = try r.readFloat()
        let url = try r.readString(maxLength: WorldObject.maxURLLength)
        return ScalarValue(value, textureURL: url)
    }

    private static func writeScalar(_ s: ScalarValue, _ w: inout BinaryWriter) {
        w.writeFloat(s.value)
        w.writeString(s.textureURL)
    }
}
