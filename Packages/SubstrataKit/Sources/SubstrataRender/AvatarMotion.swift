import Foundation
import simd

/// Smooths an avatar's movement between transform updates, which arrive about ten times a
/// second (upstream sends one every 0.1 s). Upstream plays back a short history of snapshots;
/// this eases towards the latest one instead, which looks the same at walking speeds.
public struct AvatarMotion: Sendable, Equatable {
    /// Where the avatar's eyes are drawn now (Substrata, z up).
    public private(set) var position: SIMD3<Double>
    /// The way it faces now, radians around z.
    public private(set) var heading: Float
    public private(set) var targetPosition: SIMD3<Double>
    public private(set) var targetHeading: Float

    /// How quickly the drawn position closes the gap: after 1/rate seconds about 63% is closed.
    public static let rate: Double = 12
    /// A move further than this is a teleport, and is shown at once rather than glided through.
    public static let teleportDistance: Double = 20

    public init(position: SIMD3<Double>, heading: Float) {
        self.position = position
        self.heading = heading
        targetPosition = position
        targetHeading = heading
    }

    public mutating func setTarget(position: SIMD3<Double>, heading: Float) {
        targetPosition = position
        targetHeading = heading
        let gap = position - self.position
        if (gap * gap).sum() > Self.teleportDistance * Self.teleportDistance {
            self.position = position
            self.heading = heading
        }
    }

    /// Moves the drawn pose towards the target over `deltaTime` seconds.
    public mutating func step(_ deltaTime: Double) {
        guard deltaTime > 0 else { return }
        let k = 1 - exp(-deltaTime * Self.rate)
        position += (targetPosition - position) * k
        heading += Self.angleBetween(heading, targetHeading) * Float(k)
    }

    /// The shortest signed turn from `a` to `b`, in -π...π.
    public static func angleBetween(_ a: Float, _ b: Float) -> Float {
        var d = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        return d
    }
}

/// A steady colour per avatar name, for name tags, chat and the map. Upstream colours name
/// tags from an XXH64 hash of the name; this uses FNV-1a, so the colours differ from desktop.
public enum NameColour {
    /// sRGB, each 0...1.
    public static func rgb(for name: String) -> SIMD3<Float> {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return hsv(hue: Float(hash % 360) / 360, saturation: 0.65, value: 0.85)
    }

    static func hsv(hue: Float, saturation s: Float, value v: Float) -> SIMD3<Float> {
        let h = hue * 6
        let i = Int(h) % 6
        let f = h - Float(Int(h))
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return SIMD3(v, t, p)
        case 1: return SIMD3(q, v, p)
        case 2: return SIMD3(p, v, t)
        case 3: return SIMD3(p, q, v)
        case 4: return SIMD3(t, p, v)
        default: return SIMD3(v, p, q)
        }
    }
}
