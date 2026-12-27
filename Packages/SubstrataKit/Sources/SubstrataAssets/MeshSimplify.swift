import simd
import CMeshopt

/// Coarser versions of a mesh, by meshoptimizer's simplifiers.
public enum MeshSimplify {
    /// The triangles of a coarser mesh made by merging nearby vertices (meshoptimizer's
    /// `meshopt_simplifySloppy`): it doesn't need the mesh to hang together, so it suits a
    /// pile of separate objects seen from far away. The indices returned point at the same
    /// vertices; many are no longer used.
    ///
    /// - `targetIndexCount`: how many indices to aim for.
    /// - `maxError`: how far a vertex may move, in the mesh's units. The result can have more
    ///   indices than the target when this stops it.
    public static func sloppy(positions: [SIMD3<Float>], indices: [UInt32], targetIndexCount: Int, maxError: Float) -> [UInt32] {
        guard !positions.isEmpty, indices.count >= 3, indices.count % 3 == 0,
              indices.allSatisfy({ Int($0) < positions.count }),
              positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return indices }
        let target = max(0, min(targetIndexCount, indices.count)) / 3 * 3
        var result = [UInt32](repeating: 0, count: indices.count)
        let stride = MemoryLayout<SIMD3<Float>>.stride
        let count = positions.withUnsafeBytes { raw -> Int in
            let floats = raw.bindMemory(to: Float.self).baseAddress
            // The error is given as a share of the mesh's size.
            let scale = meshopt_simplifyScale(floats, positions.count, stride)
            let relative = scale > 0 ? maxError / scale : 1
            return result.withUnsafeMutableBufferPointer { out in
                indices.withUnsafeBufferPointer { src in
                    meshopt_simplifySloppy(out.baseAddress, src.baseAddress, indices.count, floats, positions.count, stride,
                                           target, relative, nil)
                }
            }
        }
        result.removeLast(result.count - min(count, result.count))
        return result
    }
}
