import Foundation
import simd

/// One node's transform relative to its parent: translation, rotation, scale.
public struct NodeTransform: Sendable, Equatable {
    public var translation: SIMD3<Float>
    public var rotation: simd_quatf
    public var scale: SIMD3<Float>

    public init(translation: SIMD3<Float>, rotation: simd_quatf, scale: SIMD3<Float>) {
        self.translation = translation
        self.rotation = rotation
        self.scale = scale
    }

    /// Upstream builds the matrix as rotation columns times scale, then the translation.
    public var matrix: simd_float4x4 {
        let r = simd_float3x3(rotation)
        return simd_float4x4(columns: (
            SIMD4(r.columns.0 * scale.x, 0),
            SIMD4(r.columns.1 * scale.y, 0),
            SIMD4(r.columns.2 * scale.z, 0),
            SIMD4(translation, 1)
        ))
    }
}

/// Where a time falls in a list of keyframe times: between keyframes `i0` and `i1`, `fraction`
/// of the way along (upstream `AnimationKeyFrameLocation`).
public struct KeyframeLocation: Sendable, Equatable {
    public var i0: Int
    public var i1: Int
    public var fraction: Float
    public static let first = KeyframeLocation(i0: 0, i1: 0, fraction: 0)
}

extension AnimationData {
    /// Upstream `Maths::floatMod`: x mod y in [0, y).
    static func floatMod(_ x: Float, _ y: Float) -> Float {
        if x < 0 {
            let z = y - fmodf(-x, y)
            return z == y ? 0 : z
        }
        return fmodf(x, y)
    }

    /// Finds the keyframes around `time` (already wrapped into the animation's length), as
    /// glare-core OpenGLEngine's ComputeAnimatedObJointMatricesTask does.
    static func locate(_ k: KeyframeTimes, time: Float, animationLength: Float) -> KeyframeLocation {
        let count = k.times.count
        if k.equallySpaced, let last = k.times.last, last == animationLength {
            let t0 = k.times[0]
            guard time >= t0 else { return .first }
            let sinceStart = time - t0
            var index = Int(sinceStart * k.recipSpacing)
            let fraction = (sinceStart - Float(index) * k.spacing) * k.recipSpacing
            if index >= count { index = 0 }
            var next = index + 1
            if next >= count { next = 0 }
            return KeyframeLocation(i0: index, i1: next, fraction: fraction)
        }
        guard count >= 2 else { return .first }
        // The first time greater than `time` (std::upper_bound).
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if k.times[mid] > time { hi = mid } else { lo = mid + 1 }
        }
        let index = lo - 1
        let next = min(lo, count - 1)
        guard index >= 0 else { return .first }
        let indexTime = k.times[index]
        var fraction = (time - indexTime) / (k.times[next] - indexTime)
        if !(fraction >= 0 && fraction <= 1) { fraction = 0 } // Also catches NaN, as upstream.
        return KeyframeLocation(i0: index, i1: next, fraction: fraction)
    }

    /// Upstream `Maths::lerp`: a(1 - t) + bt.
    static func lerp(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
        let wa: SIMD4<Float> = a * (1 - t)
        return wa + b * t
    }

    static func lerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        let wa: SIMD3<Float> = a * (1 - t)
        return wa + b * t
    }

    /// Quaternion lerp the short way round, then normalise (upstream `Quatf::nlerp`).
    static func nlerp(_ a: simd_quatf, _ b: simd_quatf, _ t: Float) -> simd_quatf {
        var bv: SIMD4<Float> = b.vector
        if simd_dot(a.vector, bv) < 0 { bv = -bv }
        return simd_quatf(vector: simd_normalize(lerp(a.vector, bv, t)))
    }

    /// Each node's transform relative to its parent at `time` seconds into animation `index`,
    /// blended `transition` (0...1) of the way to animation `next` when given. Nodes an
    /// animation doesn't move keep their resting transforms.
    public func sample(animation index: Int, time: Float, next: Int? = nil, transition: Float = 0) -> [NodeTransform] {
        var result: [NodeTransform] = nodes.map(Self.rest)
        guard !animations.isEmpty else { return result }
        let a = min(max(index, 0), animations.count - 1)
        let b = min(max(next ?? a, 0), animations.count - 1)
        let poseA = transition < 1 ? sampleOne(a, time: time) : nil
        let poseB = transition > 0 ? sampleOne(b, time: time) : nil
        for i in result.indices {
            let restT = result[i].translation, restS = result[i].scale, restR = result[i].rotation
            let ta = poseA?.t[i] ?? restT, tb = poseB?.t[i] ?? restT
            let ra = poseA?.r[i] ?? restR, rb = poseB?.r[i] ?? restR
            let sa = poseA?.s[i] ?? restS, sb = poseB?.s[i] ?? restS
            let translation: SIMD3<Float> = Self.lerp(ta, tb, transition)
            let scale: SIMD3<Float> = Self.lerp(sa, sb, transition)
            result[i] = NodeTransform(translation: translation, rotation: Self.nlerp(ra, rb, transition), scale: scale)
        }
        return result
    }

    /// A node's resting transform.
    public static func rest(_ node: Node) -> NodeTransform {
        let t: SIMD3<Float> = SIMD3(node.translation.x, node.translation.y, node.translation.z)
        let s: SIMD3<Float> = SIMD3(node.scale.x, node.scale.y, node.scale.z)
        return NodeTransform(translation: t, rotation: node.rotation, scale: s)
    }

    /// One animation's sampled translations, rotations and scales; nil where not animated.
    private func sampleOne(_ index: Int, time: Float) -> (t: [SIMD3<Float>?], r: [simd_quatf?], s: [SIMD3<Float>?]) {
        let animation = animations[index]
        let length = animation.length
        let wrapped = length > 0 ? Self.floatMod(time, length) : 0
        var locations: [Int: KeyframeLocation] = [:]
        for input in animation.usedInputAccessors {
            locations[input] = Self.locate(keyframeTimes[input], time: wrapped, animationLength: length)
        }
        var t = [SIMD3<Float>?](repeating: nil, count: nodes.count)
        var r = [simd_quatf?](repeating: nil, count: nodes.count)
        var s = [SIMD3<Float>?](repeating: nil, count: nodes.count)
        for node in nodes.indices where node < animation.channels.count {
            let c = animation.channels[node]
            if c.translationInput >= 0, let loc = locations[Int(c.translationInput)] {
                let values = outputData[Int(c.translationOutput)]
                let v: SIMD4<Float> = Self.lerp(values[loc.i0], values[loc.i1], loc.fraction)
                t[node] = SIMD3(v.x, v.y, v.z)
            }
            if c.rotationInput >= 0, let loc = locations[Int(c.rotationInput)] {
                let values = outputData[Int(c.rotationOutput)]
                r[node] = Self.nlerp(simd_quatf(vector: values[loc.i0]), simd_quatf(vector: values[loc.i1]), loc.fraction)
            }
            if c.scaleInput >= 0, let loc = locations[Int(c.scaleInput)] {
                let values = outputData[Int(c.scaleOutput)]
                let v: SIMD4<Float> = Self.lerp(values[loc.i0], values[loc.i1], loc.fraction)
                s[node] = SIMD3(v.x, v.y, v.z)
            }
        }
        return (t, r, s)
    }

    /// Each node's transform to object space: parents' transforms, then the node's retargeting
    /// adjustment, then its own (upstream's `node_hierarchical_to_object`).
    public func objectTransforms(_ local: [NodeTransform]) -> [simd_float4x4] {
        var result = [simd_float4x4](repeating: matrix_identity_float4x4, count: nodes.count)
        for i in sortedNodes {
            let trs = local[i].matrix
            let parent = nodes[i].parentIndex
            result[i] = parent == -1 ? trs : result[parent] * nodes[i].retargetAdjustment * trs
        }
        return result
    }

    /// The skinning matrices, one per joint: object transform times inverse bind matrix.
    public func jointMatrices(_ objectTransforms: [simd_float4x4]) -> [simd_float4x4] {
        jointNodes.map { objectTransforms[$0] * nodes[$0].inverseBindMatrix }
    }
}
