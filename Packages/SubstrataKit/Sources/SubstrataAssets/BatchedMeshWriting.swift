import Foundation
import simd
import SubstrataProtocol

extension BatchedMesh {
    public enum EncodeError: Error, Equatable {
        case noVertices
    }

    /// The mesh as a `.bmesh` file (format version 3), as upstream `BatchedMesh::writeToOutStream`
    /// writes it without compression, followed by `animation` when it has a skeleton or
    /// animations. Every upstream reader takes this form; it is larger than a compressed one.
    public func encode(animation: AnimationData? = nil) throws -> [UInt8] {
        guard vertexCount > 0 else { throw EncodeError.noVertices }
        var w = BinaryWriter(reservingCapacity: Self.headerSize + indexData.count + vertexData.count + 1024)
        w.writeUInt32(Self.magicNumber)
        w.writeUInt32(Self.formatVersion)
        w.writeUInt32(UInt32(Self.headerSize))
        // Upstream sets "compress attributes together" in every version 3 file; it means
        // nothing without compression.
        w.writeUInt32(Self.flagCompressVertAttributesTogether)
        w.writeUInt32(UInt32(attributes.count))
        w.writeUInt32(UInt32(batches.count))
        w.writeUInt32(indexType.rawValue)
        w.writeUInt32(UInt32(indexData.count))
        w.writeUInt32(UInt32(vertexData.count))
        w.writeVec3f(aabbMin)
        w.writeVec3f(aabbMax)
        w.writeFloat(uv0Scale)
        w.writeFloat(uv1Scale)
        for a in attributes {
            w.writeUInt32(a.type.rawValue)
            w.writeUInt32(a.componentType.rawValue)
        }
        for b in batches {
            w.writeUInt32(b.indicesStart)
            w.writeUInt32(b.numIndices)
            w.writeUInt32(b.materialIndex)
        }
        w.writeBytes(indexData)
        w.writeBytes(vertexData)
        if let animation, !animation.animations.isEmpty || !animation.jointNodes.isEmpty {
            w.writeUInt32(Self.animationDataChunk)
            animation.write(to: &w)
        }
        return w.bytes
    }
}

extension AnimationData {
    /// Upstream `AnimationData::writeToStream` (version 4), with every value list written
    /// plainly rather than compressed, which its reader also takes.
    public func write(to w: inout BinaryWriter) {
        w.writeUInt32(Self.latestVersion)
        w.writeUInt32(UInt32(nodes.count))
        for n in nodes {
            let m = n.inverseBindMatrix
            for c in [m.columns.0, m.columns.1, m.columns.2, m.columns.3] { Self.write(c, &w) }
            Self.write(n.translation, &w)
            Self.write(n.rotation.vector, &w)
            Self.write(n.scale, &w)
            w.writeString(n.name)
            w.writeInt32(Int32(n.parentIndex))
        }
        w.writeUInt32(UInt32(sortedNodes.count))
        for i in sortedNodes { w.writeInt32(Int32(i)) }
        w.writeUInt32(UInt32(jointNodes.count))
        for i in jointNodes { w.writeInt32(Int32(i)) }
        w.writeUInt32(UInt32(keyframeTimes.count))
        for k in keyframeTimes {
            w.writeUInt32(UInt32(k.times.count))
            for t in k.times { w.writeFloat(t) }
        }
        w.writeUInt32(UInt32(outputData.count))
        for values in outputData {
            w.writeUInt32(Self.compressionNone)
            w.writeUInt32(UInt32(values.count))
            for v in values { Self.write(v, &w) }
        }
        w.writeUInt32(UInt32(animations.count))
        for a in animations {
            w.writeString(a.name)
            w.writeUInt32(UInt32(a.channels.count))
            for c in a.channels {
                for v in [c.translationInput, c.translationOutput, c.rotationInput, c.rotationOutput, c.scaleInput, c.scaleOutput] {
                    w.writeInt32(v)
                }
            }
        }
        if let bones = vrmHumanBones {
            w.writeUInt32(1)
            w.writeUInt32(UInt32(bones.count))
            // In name order, as upstream's std::map.
            for name in bones.keys.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
                w.writeString(name)
                w.writeInt32(Int32(truncatingIfNeeded: bones[name]!))
            }
        } else {
            w.writeUInt32(0)
        }
    }

    private static func write(_ v: SIMD4<Float>, _ w: inout BinaryWriter) {
        w.writeFloat(v.x)
        w.writeFloat(v.y)
        w.writeFloat(v.z)
        w.writeFloat(v.w)
    }
}
