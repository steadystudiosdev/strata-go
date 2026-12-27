import Foundation
import simd
import SubstrataWorld
import SubstrataAssets

/// The motorbike's moving parts, as upstream `BikePhysics::update` poses them: the bars turn
/// with the steering, the wheels roll, the front wheel slides up its forks and the rear swing
/// arm and shock absorbers follow the springs. Each is a node of the bike's model, given a
/// transform after its own (upstream's `procedural_transform`).
///
/// This part is plain Swift; `BikePartsEntity` puts it on a RealityKit model.
public struct BikeParts: Sendable {
    /// The model, skinned, with its skeleton at rest.
    public let model: AvatarModel
    let rest: [AvatarModel.JointPose]
    /// Skeleton positions of the parts upstream moves (nil where the model has none).
    let steering: Int?, backArm: Int?, frontWheel: Int?, backWheel: Int?
    let upperPistons: [Int], lowerPistons: [Int]

    /// Upstream's model is scaled by this to the world, which its suspension numbers assume.
    static let worldToObjectScale: Float = 1 / 0.18

    /// Nil for a model without the bike's bones (upstream then leaves it still too).
    public init?(model: AvatarModel) {
        guard model.isSkinned, let animation = model.animation else { return nil }
        func joint(_ name: String) -> Int? {
            guard let node = animation.nodeIndex(named: name) else { return nil }
            return model.skeletonNodes.firstIndex(of: node)
        }
        steering = joint("Steering bone")
        backArm = joint("back arm bone")
        frontWheel = joint("Wheel-Front")
        backWheel = joint("Wheel-back")
        upperPistons = [joint("piston upper left"), joint("piston upper right")].compactMap { $0 }
        lowerPistons = [joint("piston lower left"), joint("piston lower right")].compactMap { $0 }
        guard steering != nil || frontWheel != nil || backWheel != nil else { return nil }
        self.model = model
        rest = model.restPoses
    }

    /// The state the parts follow, from the bike's motion.
    public struct State: Sendable, Equatable {
        /// Radians, right positive.
        public var steerAngle: Float
        /// How far each wheel has turned, radians, forwards positive.
        public var frontSpin: Float
        public var backSpin: Float
        /// Spring lengths, metres.
        public var frontSuspension: Float
        public var backSuspension: Float

        public init(steerAngle: Float = 0, frontSpin: Float = 0, backSpin: Float = 0, frontSuspension: Float = 0.29, backSuspension: Float = 0.23) {
            self.steerAngle = steerAngle
            self.frontSpin = frontSpin
            self.backSpin = backSpin
            self.frontSuspension = frontSuspension
            self.backSuspension = backSuspension
        }

        public init(_ bike: BikeMotion) {
            self.init(steerAngle: Float(bike.visibleSteerAngle),
                      frontSpin: Float(bike.wheels[0].spin.truncatingRemainder(dividingBy: 2 * .pi)),
                      backSpin: Float(bike.wheels[1].spin.truncatingRemainder(dividingBy: 2 * .pi)),
                      frontSuspension: Float(bike.wheels[0].length), backSuspension: Float(bike.wheels[1].length))
        }
    }

    /// The skeleton's poses for `state`.
    public func poses(_ state: State) -> [AvatarModel.JointPose] {
        var poses = rest
        func apply(_ joint: Int?, _ m: simd_float4x4) {
            guard let joint else { return }
            poses[joint] = AvatarModel.decompose(rest[joint].matrix * m)
        }
        // Upstream turns the bone by minus Jolt's steering angle, which is positive to the
        // left; ours is positive to the right, so the bone turns by plus it.
        apply(steering, Self.rotation(SIMD3(0, 1, 0), state.steerAngle))
        apply(backArm, Self.rotation(SIMD3(1, 0, 0), (state.backSuspension - 0.225) * 3))
        let slide = simd_normalize(SIMD3<Float>(0, 2.37, 1.87)) * -(Self.worldToObjectScale * (state.frontSuspension - 0.29))
        apply(frontWheel, Self.translation(slide) * Self.rotation(SIMD3(1, 0, 0), -state.frontSpin))
        apply(backWheel, Self.rotation(SIMD3(1, 0, 0), -state.backSpin))
        let upper = min(0.02, (state.backSuspension - 0.26) * 0.7)
        for j in upperPistons { apply(j, Self.rotation(SIMD3(1, 0, 0), upper)) }
        let stretch = 1 + (state.backSuspension - 0.23) * 0.7
        let offset = -(state.backSuspension - 0.23) * 0.7
        for j in lowerPistons {
            var scale = matrix_identity_float4x4
            scale.columns.1.y = stretch
            apply(j, scale * Self.translation(SIMD3(0, offset, 0)))
        }
        return poses
    }

    /// How the handlebars have moved from rest, in the model's space, for `state`: what a
    /// rider's hands on the grips move by. Nil for a bike without a steering bone.
    public func steeringTurn(_ state: State) -> simd_float4x4? {
        guard let steering else { return nil }
        let posed = model.modelSpace(poses(state))[steering]
        let rested = model.modelSpace(rest)[steering]
        return posed * rested.inverse
    }

    static func rotation(_ axis: SIMD3<Float>, _ angle: Float) -> simd_float4x4 {
        simd_float4x4(simd_quatf(angle: angle, axis: axis))
    }

    static func translation(_ t: SIMD3<Float>) -> simd_float4x4 {
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(t, 1)
        return m
    }
}

#if canImport(RealityKit)
import RealityKit
import OSLog

/// Puts a bike's moving parts on the entity the world renderer draws it with: its mesh is
/// swapped for the same mesh skinned to the bike's bones (keeping the renderer's materials),
/// and the bones are posed each frame.
@MainActor
public final class BikePartsEntity {
    public let parts: BikeParts
    let mesh: MeshResource
    /// The entity we last put the mesh on, and the mesh it had.
    private weak var target: ModelEntity?
    static let log = Logger(subsystem: "SubstrataKit", category: "bike")
    private var original: ModelComponent?

    public init(parts: BikeParts) throws {
        self.parts = parts
        mesh = try SkinnedAvatar.meshResource(parts.model)
    }

    /// Loads the bike model at `url` and finds its parts; nil if it has none.
    public static func load(url: String, loader: ResourceLoader) async -> BikePartsEntity? {
        let bytes: [UInt8]
        do {
            bytes = try await loader.data(for: url, urgent: true)
        } catch {
            log.error("bike parts: \(url, privacy: .public) didn't download: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let found = await Task.detached { () -> (BikeParts?, String) in
            do {
                let model = try AvatarModel(meshBytes: bytes, animations: [])
                guard model.isSkinned else { return (nil, "not skinned") }
                guard let parts = BikeParts(model: model) else {
                    let names = model.skeletonNodes.compactMap { model.animation?.nodes[$0].name }.prefix(40)
                    return (nil, "no bike bones; has \(names.joined(separator: ", "))")
                }
                return (parts, "steering \(parts.steering != nil), wheels \(parts.frontWheel != nil)/\(parts.backWheel != nil)")
            } catch {
                return (nil, "didn't decode: \(error)")
            }
        }.value
        log.notice("bike parts \(url, privacy: .public): \(found.1, privacy: .public)")
        guard let parts = found.0 else { return nil }
        do {
            return try BikePartsEntity(parts: parts)
        } catch {
            log.error("bike parts mesh failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Poses the parts on the renderer's entity for the bike (which may change as it
    /// reloads), drawing it with `target.materials` while it carries our mesh.
    public func pose(_ state: BikeParts.State, on target: (entity: ModelEntity, materials: [any RealityKit.Material])?) {
        guard let target else { return }
        let entity = target.entity
        if self.target !== entity || entity.model?.mesh !== mesh {
            release()
            guard let model = entity.model else { return }
            original = model
            var materials = target.materials
            if materials.count < parts.model.mesh.materialCount, let last = materials.last {
                materials += Array(repeating: last, count: parts.model.mesh.materialCount - materials.count)
            }
            guard !materials.isEmpty else { return }
            entity.model = ModelComponent(mesh: mesh, materials: materials)
            self.target = entity
            Self.log.notice("bike parts on \(entity.name, privacy: .public)")
        }
        entity.jointTransforms = parts.poses(state).map(SkinnedAvatar.transform)
    }

    /// Gives the entity its own mesh back.
    public func release() {
        if let target, let original, target.model?.mesh === mesh {
            // Its own mesh and materials, as they were when we got on (a bike is drawn in
            // full before it can be ridden, so no pictures arrive meanwhile).
            target.model = original
        }
        target = nil
        original = nil
    }
}
#endif
