import simd

/// Plain float views of a decoded mesh, for building GPU buffers. These undo the quantisation
/// that upstream undoes in its vertex shaders.
extension BatchedMesh {
    public enum ValidationError: Error, Equatable, CustomStringConvertible {
        case invalid(String)

        public var description: String {
            switch self {
            case .invalid(let why): "bmesh: \(why)"
            }
        }
    }

    /// Upstream `checkValidAndSanitiseMesh` (the geometry part): batch ranges, index ranges and
    /// attribute bounds. Run this before handing the buffers to the GPU, since the file
    /// format itself does not stop an index from pointing past the last vertex.
    public func validate() throws {
        let vertSize = vertexSize
        guard vertSize != 0 else { throw ValidationError.invalid("vertex size is zero") }
        guard vertexData.count % vertSize == 0 else { throw ValidationError.invalid("vertex data is not a whole number of vertices") }
        guard indexData.count % indexType.size == 0 else { throw ValidationError.invalid("index data is not a whole number of indices") }
        let numIndices = indexCount
        guard numIndices % 3 == 0 else { throw ValidationError.invalid("index count is not a multiple of 3") }

        for batch in batches {
            guard batch.numIndices % 3 == 0 else { throw ValidationError.invalid("batch index count is not a multiple of 3") }
            guard UInt64(batch.indicesStart) + UInt64(batch.numIndices) <= UInt64(numIndices) else {
                throw ValidationError.invalid("batch index range is out of bounds")
            }
            guard batch.materialIndex < 10_000 else { throw ValidationError.invalid("too many materials referenced") }
        }

        let numVerts = vertexCount
        for i in 0..<numIndices where Int(index(i)) >= numVerts {
            throw ValidationError.invalid("vertex index \(index(i)) is out of bounds (\(numVerts) vertices)")
        }

        for a in attributes {
            guard a.offset + a.size <= vertSize else { throw ValidationError.invalid("vertex attribute \(a.type) is invalid") }
        }
    }

    /// Index `i`, widened to 32 bits.
    public func index(_ i: Int) -> UInt32 {
        indexType == .uint32 ? indexData.loadUInt32(at: i * 4) : UInt32(indexData.loadUInt16(at: i * 2))
    }

    public func indices() -> [UInt32] {
        (0..<indexCount).map(index)
    }

    /// Object-space positions. uint16 positions are mapped back into the bounding box.
    public func positions() -> [SIMD3<Float>] {
        guard let a = attribute(.position) else { return [] }
        switch a.componentType {
        case .uint16:
            let scale = (aabbMax - aabbMin) / 65535
            return map(a) { d, o in
                aabbMin + scale * SIMD3(Float(d.loadUInt16(at: o)), Float(d.loadUInt16(at: o + 2)), Float(d.loadUInt16(at: o + 4)))
            }
        case .half:
            return map(a) { d, o in SIMD3(d.half(at: o), d.half(at: o + 2), d.half(at: o + 4)) }
        default:
            return map(a) { d, o in SIMD3(d.float(at: o), d.float(at: o + 4), d.float(at: o + 8)) }
        }
    }

    /// Unit normals, or nil if the mesh has none.
    public func normals() -> [SIMD3<Float>]? {
        guard let a = attribute(.normal) else { return nil }
        switch a.componentType {
        case .packedNormal:
            return map(a) { d, o in Self.unpackNormal(d.loadUInt32(at: o)) }
        case .oct16:
            return map(a) { d, o in Self.decodeOct16(d.loadUInt16(at: o)) }
        case .half:
            return map(a) { d, o in simd_normalize(SIMD3(d.half(at: o), d.half(at: o + 2), d.half(at: o + 4))) }
        default:
            return map(a) { d, o in SIMD3(d.float(at: o), d.float(at: o + 4), d.float(at: o + 8)) }
        }
    }

    /// First texture coordinates, or nil if the mesh has none.
    public func uv0() -> [SIMD2<Float>]? { uvs(.uv0, scale: uv0Scale) }

    /// Second texture coordinates (lightmaps), or nil if the mesh has none.
    public func uv1() -> [SIMD2<Float>]? { uvs(.uv1, scale: uv1Scale) }

    /// Vertex colours, or nil if the mesh has none.
    public func colours() -> [SIMD3<Float>]? {
        guard let a = attribute(.colour) else { return nil }
        switch a.componentType {
        case .half:
            return map(a) { d, o in SIMD3(d.half(at: o), d.half(at: o + 2), d.half(at: o + 4)) }
        case .uint8:
            return map(a) { d, o in SIMD3(Float(d[o]), Float(d[o + 1]), Float(d[o + 2])) / 255 }
        default:
            return map(a) { d, o in SIMD3(d.float(at: o), d.float(at: o + 4), d.float(at: o + 8)) }
        }
    }

    /// Each vertex's material index (LOD chunk meshes), or nil if the mesh has none.
    public func materialIndices() -> [UInt32]? {
        guard let a = attribute(.matIndex), a.componentType == .uint32 else { return nil }
        return map(a) { d, o in d.loadUInt32(at: o) }
    }

    private func uvs(_ type: AttributeType, scale: Float) -> [SIMD2<Float>]? {
        guard let a = attribute(type) else { return nil }
        switch a.componentType {
        case .uint16:
            return map(a) { d, o in SIMD2(Float(d.loadUInt16(at: o)), Float(d.loadUInt16(at: o + 2))) * scale }
        case .half:
            return map(a) { d, o in SIMD2(d.half(at: o), d.half(at: o + 2)) }
        default:
            return map(a) { d, o in SIMD2(d.float(at: o), d.float(at: o + 4)) }
        }
    }

    private func map<T>(_ a: VertexAttribute, _ read: ([UInt8], Int) -> T) -> [T] {
        let size = vertexSize
        return (0..<vertexCount).map { read(vertexData, $0 * size + a.offset) }
    }

    /// Each vertex's four skin joints (indices into the skeleton's joint list), or nil if the
    /// mesh isn't skinned. Upstream `checkValidAndSanitiseMesh` refuses an index of
    /// `jointCount` or more, as this does.
    public func joints(jointCount: Int) throws -> [SIMD4<UInt16>]? {
        guard let a = attribute(.joints) else { return nil }
        let joints: [SIMD4<UInt16>]
        switch a.componentType {
        case .uint8:
            joints = map(a) { d, o in SIMD4(UInt16(d[o]), UInt16(d[o + 1]), UInt16(d[o + 2]), UInt16(d[o + 3])) }
        case .uint16:
            joints = map(a) { d, o in SIMD4(d.loadUInt16(at: o), d.loadUInt16(at: o + 2), d.loadUInt16(at: o + 4), d.loadUInt16(at: o + 6)) }
        default:
            throw ValidationError.invalid("Invalid joint index component type: \(a.componentType)")
        }
        for j in joints where Int(j.max()) >= jointCount {
            throw ValidationError.invalid("Joint index is out of bounds")
        }
        return joints
    }

    /// Each vertex's four skin weights, or nil if the mesh isn't skinned. As upstream
    /// `checkValidAndSanitiseMesh`, a vertex with no weight goes wholly to its first joint, and
    /// float weights that don't add up to one are scaled so they do.
    public func weights() -> [SIMD4<Float>]? {
        guard let a = attribute(.weights) else { return nil }
        switch a.componentType {
        case .uint8:
            return map(a) { d, o in
                let w = SIMD4(Float(d[o]), Float(d[o + 1]), Float(d[o + 2]), Float(d[o + 3]))
                return w == .zero ? SIMD4(1, 0, 0, 0) : w / 255
            }
        case .uint16:
            return map(a) { d, o in
                let w = SIMD4(Float(d.loadUInt16(at: o)), Float(d.loadUInt16(at: o + 2)), Float(d.loadUInt16(at: o + 4)), Float(d.loadUInt16(at: o + 6)))
                return w == .zero ? SIMD4(1, 0, 0, 0) : w / 65535
            }
        default:
            return map(a) { d, o in
                var w = SIMD4(d.float(at: o), d.float(at: o + 4), d.float(at: o + 8), d.float(at: o + 12))
                let sum: Float = (w.x + w.y) + (w.z + w.w)
                if sum < 0.9999 || sum >= 1.0001 {
                    if abs(sum) < 1e-3 { w.x = 1 } else { w = w * (1 / sum) }
                }
                return w == .zero ? SIMD4(1, 0, 0, 0) : w
            }
        }
    }

    /// Upstream `batchedMeshUnpackNormal`, normalised.
    static func unpackNormal(_ p: UInt32) -> SIMD3<Float> {
        func signed10(_ bits: UInt32) -> Float { Float(Int32(bitPattern: (bits & 1023) << 22) >> 22) }
        let v = SIMD3(signed10(p), signed10(p >> 10), signed10(p >> 20)) * (1 / 511 as Float)
        let length = simd_length(v)
        return length > 0 ? v / length : v
    }

    /// Upstream `decodeNormalFromPositionW` and `oct_to_float32x3`: u in the high byte, v in the low.
    static func decodeOct16(_ bits: UInt16) -> SIMD3<Float> {
        let u = max(Float(Int8(bitPattern: UInt8(bits >> 8))) / 127, -1)
        let v = max(Float(Int8(bitPattern: UInt8(bits & 0xFF))) / 127, -1)
        var n = SIMD3(u, v, 1 - abs(u) - abs(v))
        if n.z < 0 {
            let x = (1 - abs(n.y)) * (n.x >= 0 ? 1 : -1)
            let y = (1 - abs(n.x)) * (n.y >= 0 ? 1 : -1)
            n.x = x
            n.y = y
        }
        return simd_normalize(n)
    }
}

/// IEEE half-precision conversion, without relying on `Float16` (missing on Intel Macs).
enum HalfFloat {
    /// Rounds to the nearest half, ties to even, as a C++ `(half)` or `_Float16` cast does.
    static func bits(from f: Float) -> UInt16 {
        let x = f.bitPattern
        let sign = UInt16(truncatingIfNeeded: (x >> 16) & 0x8000)
        let exponent = Int((x >> 23) & 0xFF)
        var mantissa = x & 0x7F_FFFF

        if exponent == 0xFF { return sign | 0x7C00 | (mantissa != 0 ? 0x200 : 0) } // Inf or NaN
        let e = exponent - 127 + 15
        if e >= 31 { return sign | 0x7C00 } // Too large: infinity.
        if e <= 0 {
            // Subnormal half (or zero).
            if e < -10 { return sign }
            mantissa |= 0x80_0000
            let shift = UInt32(14 - e)
            var h = mantissa >> shift
            let rest = mantissa & ((1 << shift) - 1)
            let halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && h & 1 != 0) { h += 1 }
            return sign | UInt16(h)
        }
        var h = UInt32(e) << 10 | (mantissa >> 13)
        let rest = mantissa & 0x1FFF
        if rest > 0x1000 || (rest == 0x1000 && h & 1 != 0) { h += 1 } // May carry into infinity, which is right.
        return sign | UInt16(h)
    }

    static func float(fromBits h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let exponent = Int((h >> 10) & 0x1F)
        let mantissa = UInt32(h & 0x3FF)
        if exponent == 0 { return sign * Float(mantissa) * 0x1p-24 }
        let signBit = UInt32(h & 0x8000) << 16
        if exponent == 31 { return Float(bitPattern: signBit | 0x7F80_0000 | mantissa << 13) }
        return Float(bitPattern: signBit | UInt32(exponent - 15 + 127) << 23 | mantissa << 13)
    }
}

extension Array where Element == UInt8 {
    func float(at i: Int) -> Float { Float(bitPattern: loadUInt32(at: i)) }
    func half(at i: Int) -> Float { HalfFloat.float(fromBits: loadUInt16(at: i)) }
}
