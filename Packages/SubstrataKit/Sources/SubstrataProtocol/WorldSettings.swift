/// Per-world terrain, sun, fog, spawn and precipitation settings.
/// Wire format follows upstream `shared/WorldSettings.cpp` (serialisation version 9).
public struct WorldSettings: Hashable, Sendable {
    public struct TerrainSection: Hashable, Sendable {
        public var x: Int32
        public var y: Int32
        public var heightmapURL: String
        public var maskMapURL: String
        public var treeMaskMapURL: String

        public init(x: Int32, y: Int32, heightmapURL: String = "", maskMapURL: String = "", treeMaskMapURL: String = "") {
            self.x = x
            self.y = y
            self.heightmapURL = heightmapURL
            self.maskMapURL = maskMapURL
            self.treeMaskMapURL = treeMaskMapURL
        }
    }

    public struct Terrain: Hashable, Sendable {
        public var sections: [TerrainSection] = []
        /// Four entries each.
        public var detailColourMapURLs: [String] = Array(repeating: "", count: 4)
        public var detailHeightMapURLs: [String] = Array(repeating: "", count: 4)
        public var detailNormalMapURLs: [String] = Array(repeating: "", count: 4)
        public var sectionWidthMetres: Float = 8192
        public var heightScale: Float = 1
        public var waterZ: Float = -4
        public var defaultTerrainZ: Float = 0
        public var flags: UInt32 = 0

        public init() {}
    }

    public struct Fog: Hashable, Sendable {
        static let serialisationVersion: UInt32 = 1

        public var layer0A: Float = 0
        public var layer0ScaleHeight: Float = 1
        public var layer1A: Float = 0
        public var layer1ScaleHeight: Float = 1

        public init() {}
    }

    static let serialisationVersion: UInt32 = 9
    static let maxBufferSize = 131_072
    static let maxURLLength = 1_024
    static let maxSections = 4_096

    public var terrain = Terrain()
    /// Sun angles in radians.
    public var sunTheta: Float = .pi / 4
    public var sunPhi: Float = 1
    public var fog = Fog()
    public var flags: UInt32 = 0
    /// Set in `flags` when new arrivals start at `spawnPoint`.
    public static let useSpawnPointFlag: UInt32 = 1
    public var spawnPoint: SIMD3<Double> = .zero
    /// Set in `flags` when snow lies on everything that faces up. Independent of falling snow.
    public static let snowCoverFlag: UInt32 = 4
    /// Set in `flags` when the world has rain or snow (`precipitation`).
    public static let precipitationEnabledFlag: UInt32 = 2
    /// Rain, snow and the like. Each client draws it round its own camera, filling a cube of
    /// half-width `emitRadius` that moves with the camera. Upstream's default is light snow.
    public var precipitation: ParticleParams = .lightSnow
    /// Upstream `MAX_NUM_PRECIPITATION_PARTICLES`.
    public static let maxPrecipitationParticles = 200_000

    /// Whether the world has precipitation switched on.
    public var precipitationEnabled: Bool {
        get { flags & Self.precipitationEnabledFlag != 0 }
        set { flags = newValue ? flags | Self.precipitationEnabledFlag : flags & ~Self.precipitationEnabledFlag }
    }

    /// Whether snow lies on the ground and roofs.
    public var snowCover: Bool {
        get { flags & Self.snowCoverFlag != 0 }
        set { flags = newValue ? flags | Self.snowCoverFlag : flags & ~Self.snowCoverFlag }
    }

    public init() {}

    // MARK: - Decoding

    public static func read(from reader: inout BinaryReader) throws -> WorldSettings {
        let version = try reader.readUInt32()
        let bufferSize = Int(try reader.readUInt32())
        guard bufferSize >= 8 else { throw BinaryReaderError.invalidValue("WorldSettings: buffer size \(bufferSize) too small") }
        guard bufferSize <= maxBufferSize else { throw BinaryReaderError.invalidValue("WorldSettings: buffer size \(bufferSize) too large") }

        // The rest of the record is read from its own buffer, so fields added by
        // newer servers are skipped cleanly.
        var r = BinaryReader(try reader.readBytes(bufferSize - 8))
        var s = WorldSettings()

        let sectionCount = Int(try r.readUInt32())
        guard sectionCount <= maxSections else { throw BinaryReaderError.invalidValue("WorldSettings: \(sectionCount) terrain sections is too many") }
        for _ in 0..<sectionCount {
            let x = try r.readInt32()
            let y = try r.readInt32()
            let heightmap = try r.readString(maxLength: maxURLLength)
            let mask = try r.readString(maxLength: maxURLLength)
            s.terrain.sections.append(TerrainSection(x: x, y: y, heightmapURL: heightmap, maskMapURL: mask))
        }
        for i in 0..<4 { s.terrain.detailColourMapURLs[i] = try r.readString(maxLength: maxURLLength) }
        for i in 0..<4 { s.terrain.detailHeightMapURLs[i] = try r.readString(maxLength: maxURLLength) }

        s.terrain.sectionWidthMetres = try r.readFloat()
        s.terrain.waterZ = try r.readFloat()
        s.terrain.flags = try r.readUInt32()

        if version >= 2 {
            s.terrain.defaultTerrainZ = try r.readFloat()
        }
        if version >= 3 {
            for i in 0..<sectionCount {
                s.terrain.sections[i].treeMaskMapURL = try r.readString(maxLength: maxURLLength)
            }
        }
        if version >= 4 {
            s.sunTheta = try r.readFloat()
            s.sunPhi = try r.readFloat()
        }
        if version >= 5 {
            s.terrain.heightScale = try r.readFloat()
        }
        if version >= 6 {
            s.fog = try readFog(from: &r)
        }
        if version >= 7 {
            s.flags = try r.readUInt32()
            s.spawnPoint = try r.readVec3d()
        }
        if version >= 8 {
            for i in 0..<4 { s.terrain.detailNormalMapURLs[i] = try r.readString(maxLength: maxURLLength) }
        }
        if version >= 9 {
            s.precipitation = try ParticleParams.read(from: &r, maxParticles: maxPrecipitationParticles)
        }
        return s
    }

    private static func readFog(from r: inout BinaryReader) throws -> Fog {
        let start = r.offset
        _ = try r.readUInt32() // version
        let bufferSize = Int(try r.readUInt32())
        guard bufferSize >= 8, bufferSize <= 10_000_000 else {
            throw BinaryReaderError.invalidValue("WorldSettings fog: bad buffer size \(bufferSize)")
        }
        var fog = Fog()
        fog.layer0A = try r.readFloat()
        fog.layer0ScaleHeight = try r.readFloat()
        fog.layer1A = try r.readFloat()
        fog.layer1ScaleHeight = try r.readFloat()
        let read = r.offset - start
        if read < bufferSize { try r.skip(bufferSize - read) }
        return fog
    }

    // MARK: - Encoding

    public func write(to writer: inout BinaryWriter) {
        var w = BinaryWriter(reservingCapacity: 1024)
        w.writeUInt32(Self.serialisationVersion)
        w.writeUInt32(0) // size, patched below

        w.writeUInt32(UInt32(terrain.sections.count))
        for section in terrain.sections {
            w.writeInt32(section.x)
            w.writeInt32(section.y)
            w.writeString(section.heightmapURL)
            w.writeString(section.maskMapURL)
        }
        for i in 0..<4 { w.writeString(terrain.detailColourMapURLs[i]) }
        for i in 0..<4 { w.writeString(terrain.detailHeightMapURLs[i]) }
        w.writeFloat(terrain.sectionWidthMetres)
        w.writeFloat(terrain.waterZ)
        w.writeUInt32(terrain.flags)
        w.writeFloat(terrain.defaultTerrainZ)
        for section in terrain.sections { w.writeString(section.treeMaskMapURL) }
        w.writeFloat(sunTheta)
        w.writeFloat(sunPhi)
        w.writeFloat(terrain.heightScale)

        let fogStart = w.count
        w.writeUInt32(Fog.serialisationVersion)
        w.writeUInt32(0)
        w.writeFloat(fog.layer0A)
        w.writeFloat(fog.layer0ScaleHeight)
        w.writeFloat(fog.layer1A)
        w.writeFloat(fog.layer1ScaleHeight)
        w.patchUInt32(UInt32(w.count - fogStart), at: fogStart + 4)

        w.writeUInt32(flags)
        w.writeVec3d(spawnPoint)
        for i in 0..<4 { w.writeString(terrain.detailNormalMapURLs[i]) }
        precipitation.write(to: &w)

        w.patchUInt32(UInt32(w.count), at: 4)
        writer.writeBytes(w.bytes)
    }
}
