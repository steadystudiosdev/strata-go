/// A particle emitter's description: how many particles, how they move and how they look.
/// Wire format follows upstream `shared/ParticleParams.cpp` (serialisation version 2).
///
/// Upstream uses it for world precipitation (rain and snow, `WorldSettings.precipitation`),
/// particle emitter objects and script bursts. Colours are non-linear sRGB in 0...1 and
/// luminance is in nits, as in `WorldMaterial`.
public struct ParticleParams: Hashable, Sendable {
    static let serialisationVersion: UInt32 = 2
    /// Upstream `ParticleParams::MAX_NUM_PARTICLES`, the limit for emitter objects and bursts.
    public static let maxParticles = 10_000
    static let maxURLLength = 1_000

    public var particleCount: Int32 = 1000
    /// Particles are born inside a ball of this radius round the emitter (a cube of this
    /// half-width for precipitation, which wraps round the camera).
    public var emitRadius: Float = 0.1
    /// Metres per second, Z up.
    public var velocity: SIMD3<Float> = SIMD3(0, 0, 2)
    /// Standard deviation of each particle's random velocity offset, per component.
    public var velocitySpread: Float = 0.5
    /// Upward force as a multiple of weight: 0 falls freely, 1 floats, above 1 rises.
    public var buoyancy: Float = 0
    /// Share of speed lost per second.
    public var drag: Float = 0.2
    /// Seconds. Each particle's life is drawn evenly from this range.
    public var minLife: Float = 1
    public var maxLife: Float = 3
    /// World-space radius at birth and at death, in metres.
    public var startRadius: Float = 0.05
    public var endRadius: Float = 0.2
    public var startAlbedo: SIMD3<Float> = SIMD3(repeating: 0.8)
    public var endAlbedo: SIMD3<Float> = SIMD3(repeating: 0.8)
    public var startAlpha: Float = 0
    public var endAlpha: Float = 0
    public var startEmissionColour: SIMD3<Float> = SIMD3(1, 0.73, 0.39)
    public var endEmissionColour: SIMD3<Float> = SIMD3(1, 0.35, 0.2)
    public var startLuminance: Float = 300_000
    public var endLuminance: Float = 0
    /// An image each particle is drawn as, in place of a soft round blob. Empty for none.
    public var textureURL: String = ""

    public init() {}

    /// Upstream's `WorldSettings` default precipitation: light snow falling at about 1 m/s,
    /// fading out at the end of its life.
    public static var lightSnow: ParticleParams {
        var p = ParticleParams()
        p.particleCount = 10_000
        p.emitRadius = 20
        p.velocity = SIMD3(0, 0, -1)
        p.velocitySpread = 0.3
        p.buoyancy = 0.9
        p.drag = 1
        p.minLife = 10
        p.maxLife = 20
        p.startRadius = 0.02
        p.endRadius = 0.02
        p.startAlbedo = SIMD3(repeating: 1)
        p.endAlbedo = SIMD3(repeating: 1)
        p.startAlpha = 0.9
        p.endAlpha = 0
        p.startEmissionColour = .zero
        p.endEmissionColour = .zero
        p.startLuminance = 0
        p.endLuminance = 0
        return p
    }

    /// Vertical acceleration in m/s², from gravity and buoyancy (upstream `verticalAcceleration`).
    public var verticalAcceleration: Float { 9.81 * (buoyancy - 1) }

    /// The speed a particle settles at under gravity and drag, m/s: zero when nothing slows it
    /// (upstream's terminal speed, 9.81 (1 - buoyancy) / drag).
    public var terminalFallSpeed: Float { drag > 0 ? -verticalAcceleration / drag : 0 }

    // MARK: - Ranges

    public enum InvalidValue: Error, Equatable { case notFinite(String) }

    /// Upstream `clampToRanges`: every value into its allowed range. Throws when a value isn't
    /// finite, as there is nothing sensible to clamp it to.
    public mutating func clampToRanges(maxParticles: Int = ParticleParams.maxParticles) throws {
        func c(_ x: Float, _ lo: Float, _ hi: Float, _ name: String) throws -> Float {
            guard x.isFinite else { throw InvalidValue.notFinite(name) }
            return min(max(x, lo), hi)
        }
        func c(_ v: SIMD3<Float>, _ lo: Float, _ hi: Float, _ name: String) throws -> SIMD3<Float> {
            SIMD3(try c(v.x, lo, hi, name), try c(v.y, lo, hi, name), try c(v.z, lo, hi, name))
        }
        particleCount = min(max(particleCount, 1), Int32(clamping: maxParticles))
        emitRadius = try c(emitRadius, 0, 100, "emit_radius")
        velocity = try c(velocity, -1000, 1000, "velocity")
        velocitySpread = try c(velocitySpread, 0, 1000, "velocity_spread")
        buoyancy = try c(buoyancy, 0, 2, "buoyancy")
        drag = try c(drag, 0, 100, "drag")
        minLife = try c(minLife, 0.01, 60, "min_life")
        maxLife = try c(maxLife, 0.01, 60, "max_life")
        startRadius = try c(startRadius, 0, 100, "start_radius")
        endRadius = try c(endRadius, 0, 100, "end_radius")
        startAlbedo = try c(startAlbedo, 0, 1, "start_albedo")
        endAlbedo = try c(endAlbedo, 0, 1, "end_albedo")
        startAlpha = try c(startAlpha, 0, 1, "start_alpha")
        endAlpha = try c(endAlpha, 0, 1, "end_alpha")
        startEmissionColour = try c(startEmissionColour, 0, 1, "start_emission_colour")
        endEmissionColour = try c(endEmissionColour, 0, 1, "end_emission_colour")
        startLuminance = try c(startLuminance, 0, 1e8, "start_luminance")
        endLuminance = try c(endLuminance, 0, 1e8, "end_luminance")
    }

    // MARK: - Wire format

    /// Reads a record and clamps it (upstream `readFromStream`). Fields added by newer
    /// versions are skipped by the length prefix.
    public static func read(from r: inout BinaryReader, maxParticles: Int = ParticleParams.maxParticles) throws -> ParticleParams {
        let start = r.offset
        let version = try r.readUInt32()
        let bufferSize = Int(try r.readUInt32())
        guard bufferSize >= 8, bufferSize <= 65_536 else {
            throw BinaryReaderError.invalidValue("ParticleParams: bad buffer size \(bufferSize)")
        }
        var p = ParticleParams()
        p.particleCount = try r.readInt32()
        p.emitRadius = try r.readFloat()
        p.velocity = try r.readVec3f()
        p.velocitySpread = try r.readFloat()
        p.buoyancy = try r.readFloat()
        p.drag = try r.readFloat()
        p.minLife = try r.readFloat()
        p.maxLife = try r.readFloat()
        p.startRadius = try r.readFloat()
        p.endRadius = try r.readFloat()
        p.startAlbedo = try r.readVec3f()
        p.endAlbedo = try r.readVec3f()
        p.startAlpha = try r.readFloat()
        p.endAlpha = try r.readFloat()
        p.startEmissionColour = try r.readVec3f()
        p.endEmissionColour = try r.readVec3f()
        p.startLuminance = try r.readFloat()
        p.endLuminance = try r.readFloat()
        p.textureURL = version >= 2 ? try r.readString(maxLength: maxURLLength) : ""
        let read = r.offset - start
        guard read <= bufferSize else { throw BinaryReaderError.invalidValue("ParticleParams: buffer size \(bufferSize) too small") }
        try r.skip(bufferSize - read)
        do {
            try p.clampToRanges(maxParticles: maxParticles)
        } catch {
            throw BinaryReaderError.invalidValue("ParticleParams: \(error)")
        }
        return p
    }

    public func write(to w: inout BinaryWriter) {
        let start = w.count
        w.writeUInt32(Self.serialisationVersion)
        w.writeUInt32(0) // size, patched below
        w.writeInt32(particleCount)
        w.writeFloat(emitRadius)
        w.writeVec3f(velocity)
        w.writeFloat(velocitySpread)
        w.writeFloat(buoyancy)
        w.writeFloat(drag)
        w.writeFloat(minLife)
        w.writeFloat(maxLife)
        w.writeFloat(startRadius)
        w.writeFloat(endRadius)
        w.writeVec3f(startAlbedo)
        w.writeVec3f(endAlbedo)
        w.writeFloat(startAlpha)
        w.writeFloat(endAlpha)
        w.writeVec3f(startEmissionColour)
        w.writeVec3f(endEmissionColour)
        w.writeFloat(startLuminance)
        w.writeFloat(endLuminance)
        w.writeString(textureURL)
        w.patchUInt32(UInt32(w.count - start), at: start + 4)
    }
}
