import simd
import SubstrataAssets

extension MeshData {
    /// A skinned object model posed as it is at the start of its first animation (or in its
    /// resting pose when it has none), with the pose baked into the vertices.
    ///
    /// A skinned mesh's vertices are only right once its skeleton moves them: an exported
    /// model often puts a scale on its root bones (0.01 from centimetres) and leaves the
    /// vertices 100 times too big. Upstream always draws such objects through the skeleton
    /// (and plays the animation); drawing the raw vertices made billboards hundreds of metres
    /// tall. Avatars keep their own skinning and don't come through here.
    /// Meshes without a usable skeleton are returned as they are.
    public static func posed(_ mesh: BatchedMesh) throws -> MeshData {
        var data = try MeshData(mesh)
        data.applyFirstPose(of: mesh)
        return data
    }

    mutating func applyFirstPose(of mesh: BatchedMesh) {
        guard mesh.animationData != nil, let animation = try? mesh.decodeAnimation(),
              !animation.jointNodes.isEmpty,
              let joints = try? mesh.joints(jointCount: animation.jointNodes.count),
              let weights = mesh.weights(),
              joints.count == vertexCount, weights.count == vertexCount else { return }
        let local = animation.sample(animation: 0, time: 0)
        let matrices = animation.jointMatrices(animation.objectTransforms(local))
        guard matrices.allSatisfy({ m in
            (0..<4).allSatisfy { c in (0..<4).allSatisfy { m[c][$0].isFinite } }
        }) else { return }
        applySkin(matrices: matrices, joints: joints, weights: weights)
    }

    /// Moves each vertex by its weighted joints, as upstream's vertex shader does.
    mutating func applySkin(matrices: [simd_float4x4], joints: [SIMD4<UInt16>], weights: [SIMD4<Float>]) {
        for v in positions.indices {
            let j = joints[v], w = weights[v]
            var m = matrices[Int(j.x)] * w.x
            m += matrices[Int(j.y)] * w.y
            m += matrices[Int(j.z)] * w.z
            m += matrices[Int(j.w)] * w.w
            let p = m * SIMD4(positions[v], 1)
            positions[v] = SIMD3(p.x, p.y, p.z)
            let n = m * SIMD4(normals[v], 0)
            let length = simd_length(SIMD3(n.x, n.y, n.z))
            if length > 1e-12, length.isFinite { normals[v] = SIMD3(n.x, n.y, n.z) / length }
        }
        (boundsMin, boundsMax) = Self.bounds(positions)
    }
}
