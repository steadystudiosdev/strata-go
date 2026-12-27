#if canImport(RealityKit)
import Foundation
import RealityKit
import simd

/// An `AvatarModel` in RealityKit: a mesh skinned to a skeleton, which RealityKit deforms on
/// the GPU, posed each frame through `ModelEntity.jointTransforms`.
@MainActor
enum SkinnedAvatar {
    static let skeletonID = "avatar-skeleton"

    /// RealityKit names joints by their path from the root, as USD does.
    static func jointNames(_ model: AvatarModel) -> [String] {
        var names: [String] = []
        names.reserveCapacity(model.skeletonNodes.count)
        for (i, node) in model.skeletonNodes.enumerated() {
            let own = "j\(node)"
            let parent = model.skeletonParents[i]
            names.append(parent == -1 ? own : names[parent] + "/" + own)
        }
        return names
    }

    static func transform(_ pose: AvatarModel.JointPose) -> Transform {
        Transform(scale: pose.scale, rotation: pose.rotation, translation: pose.translation)
    }

    /// The model's mesh: one part per material, each with its own vertices, skinned when the
    /// model has a skeleton.
    static func meshResource(_ model: AvatarModel) throws -> MeshResource {
        let mesh = model.mesh
        let skeleton: MeshResource.Skeleton? = model.isSkinned ? MeshResource.Skeleton(
            id: skeletonID,
            jointNames: jointNames(model),
            inverseBindPoseMatrices: model.skeletonInverseBindMatrices,
            restPoseTransforms: model.restPoses.map(transform),
            parentIndices: model.skeletonParents
        ) : nil
        let skinned = skeleton != nil
        var parts: [MeshResource.Part] = []
        var remap = [Int32](repeating: -1, count: mesh.vertexCount)
        for (p, part) in mesh.parts.enumerated() {
            var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = []
            var influences: [MeshJointInfluence] = []
            var indices: [UInt32] = []
            indices.reserveCapacity(part.indexCount)
            var used: [Int] = []
            for k in part.indexStart ..< part.indexStart + part.indexCount {
                let v = Int(mesh.indices[k])
                if remap[v] < 0 {
                    remap[v] = Int32(positions.count)
                    used.append(v)
                    positions.append(mesh.positions[v])
                    normals.append(mesh.normals[v])
                    uvs.append(mesh.uvs[v])
                    if skinned {
                        let j = model.influenceJoints[v], w = model.influenceWeights[v]
                        influences.append(MeshJointInfluence(jointIndex: Int(j.x), weight: w.x))
                        influences.append(MeshJointInfluence(jointIndex: Int(j.y), weight: w.y))
                        influences.append(MeshJointInfluence(jointIndex: Int(j.z), weight: w.z))
                        influences.append(MeshJointInfluence(jointIndex: Int(j.w), weight: w.w))
                    }
                }
                indices.append(UInt32(remap[v]))
            }
            for v in used { remap[v] = -1 }

            var out = MeshResource.Part(id: "part\(p)", materialIndex: part.materialIndex)
            out.positions = MeshBuffer(positions)
            out.normals = MeshBuffer(normals)
            out.textureCoordinates = MeshBuffer(uvs)
            out.triangleIndices = MeshBuffer(indices)
            if skinned {
                out.jointInfluences = MeshResource.JointInfluences(influences: MeshBuffer(influences), influencesPerVertex: 4)
                out.skeletonID = skeletonID
            }
            parts.append(out)
        }

        var contents = MeshResource.Contents()
        if let skeleton { contents.skeletons = [skeleton] }
        contents.models = [MeshResource.Model(id: "avatar", parts: parts)]
        contents.instances = [MeshResource.Instance(id: "avatar", model: "avatar")]
        return try MeshResource.generate(from: contents)
    }
}
#endif
