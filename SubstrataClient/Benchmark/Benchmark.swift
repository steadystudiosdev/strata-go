import Foundation
import os

/// A test mode for measuring the 3D view on a device without anyone touching it.
///
/// Launched with `-SubstrataBench YES` (see `scripts/device-bench.sh`), the app connects,
/// turns objects on, opens the 3D View, waits for loading to settle, then measures frame times
/// with the camera still, then orbiting, then (with `-SubstrataBenchFly <seconds>`) flying
/// as a player would, writes a JSON report to its Documents folder and
/// quits. Every setting is a launch argument, which iOS puts in `UserDefaults`.
struct BenchmarkConfig: Sendable {
    /// Names the report file, `bench-<runID>.json`.
    var runID: String
    /// Free text copied into the report, such as the git commit.
    var label: String
    var host: String?
    var worldName: String?
    /// Start at this parcel (`-SubstrataBenchParcel 1400`), and this many metres above its
    /// visiting spot (`-SubstrataBenchHeight 30`), rather than at the world's start.
    var parcel: Int?
    var height: Double?
    /// Seconds to wait after the 3D view opens before checking that loading has settled.
    var warmup: Double
    /// Longest to wait, after the warmup, for models and textures to finish loading.
    var settleTimeout: Double
    /// Seconds measured with the camera still, then orbiting.
    var stillSeconds: Double
    var orbitSeconds: Double
    /// Seconds for one full turn of the orbit.
    var orbitPeriod: Double
    /// Seconds measured flying after the orbit (`-SubstrataBenchFly 20`), as a player would,
    /// starting this many metres up (`-SubstrataBenchFlyHeight`, 40 unless given). Zero, the
    /// default, leaves it out.
    var flySeconds: Double
    var flyHeight: Double
    /// The speed held, in m/s (`-SubstrataBenchFlySpeed`, 20 unless given), by letting go of
    /// forwards whenever we are faster. Flying speeds up for as long as forwards is held, so
    /// holding it for a whole run reached hundreds of metres a second and left the built-up
    /// area in three seconds. Zero holds forwards and run throughout, for that case: the
    /// whole scene leaving at once, as after a teleport.
    var flySpeed: Double
    /// Seconds for one full circle (`-SubstrataBenchFlyTurn`, 40 unless given), so the flight
    /// stays over the area it started from. Zero flies straight.
    var flyTurn: Double
    var cameraDistance: Float?
    var cameraPitch: Float?
    var maxObjects: Double?
    var drawDistance: Double?
    var shadows: Bool?
    var skyLight: Bool?
    /// Quit once the report is written, so the next run starts clean.
    var exitWhenDone: Bool

    /// The benchmark settings from the launch arguments, or nil when not benchmarking.
    static let current: BenchmarkConfig? = BenchmarkConfig(defaults: .standard)

    init?(defaults d: UserDefaults) {
        guard d.bool(forKey: "SubstrataBench") else { return nil }
        func double(_ key: String) -> Double? { d.object(forKey: key) == nil ? nil : d.double(forKey: key) }
        func bool(_ key: String) -> Bool? { d.object(forKey: key) == nil ? nil : d.bool(forKey: key) }
        func string(_ key: String) -> String? { d.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 } }
        runID = string("SubstrataBenchRunID") ?? "latest"
        label = string("SubstrataBenchLabel") ?? ""
        host = string("SubstrataBenchHost")
        worldName = string("SubstrataBenchWorld")
        parcel = double("SubstrataBenchParcel").map { Int($0) }
        height = double("SubstrataBenchHeight")
        warmup = double("SubstrataBenchWarmup") ?? 15
        settleTimeout = double("SubstrataBenchSettleTimeout") ?? 90
        stillSeconds = double("SubstrataBenchStill") ?? 10
        orbitSeconds = double("SubstrataBenchOrbit") ?? 20
        orbitPeriod = double("SubstrataBenchOrbitPeriod") ?? 20
        flySeconds = max(double("SubstrataBenchFly") ?? 0, 0)
        flyHeight = double("SubstrataBenchFlyHeight") ?? 40
        flySpeed = max(double("SubstrataBenchFlySpeed") ?? 20, 0)
        flyTurn = max(double("SubstrataBenchFlyTurn") ?? 40, 0)
        cameraDistance = double("SubstrataBenchCameraDistance").map(Float.init)
        cameraPitch = double("SubstrataBenchCameraPitch").map(Float.init)
        maxObjects = double("SubstrataBenchObjects")
        drawDistance = double("SubstrataBenchDistance")
        shadows = bool("SubstrataBenchShadows")
        skyLight = bool("SubstrataBenchSkyLight")
        exitWhenDone = bool("SubstrataBenchExit") ?? true
    }

    static func reportURL(runID: String, suffix: String = "json") -> URL {
        URL.documentsDirectory.appending(path: "bench-\(runID).\(suffix)")
    }
}

/// Frame times for one stretch of the benchmark.
struct FrameSummary: Codable, Sendable {
    var seconds: Double
    var frames: Int
    var fps: Double
    var meanMs: Double
    var p50Ms: Double
    var p90Ms: Double
    var p99Ms: Double
    var maxMs: Double
    /// Frames longer than 1.5 and 3 refresh intervals at 60 Hz.
    var over25Ms: Int
    var over50Ms: Int

    init(deltas: [Double]) {
        let ms = deltas.map { $0 * 1000 }.sorted()
        let total = deltas.reduce(0, +)
        func pct(_ p: Double) -> Double {
            ms.isEmpty ? 0 : ms[min(ms.count - 1, Int((Double(ms.count - 1) * p).rounded()))]
        }
        seconds = total
        frames = ms.count
        fps = total > 0 ? Double(ms.count) / total : 0
        meanMs = ms.isEmpty ? 0 : ms.reduce(0, +) / Double(ms.count)
        p50Ms = pct(0.5)
        p90Ms = pct(0.9)
        p99Ms = pct(0.99)
        maxMs = ms.last ?? 0
        over25Ms = ms.count(where: { $0 > 25 })
        over50Ms = ms.count(where: { $0 > 50 })
    }
}

struct BenchmarkReport: Codable, Sendable {
    /// What the renderer did on the main thread during one stretch: passes over the objects,
    /// instanced batch regroupings, and (as running totals since launch) batch builds and
    /// models put in and taken out of the scene.
    struct Work: Codable, Sendable {
        var updates = 0
        var slowestUpdateMs = 0.0
        var updateMs = 0.0
        var rebatches = 0
        var slowestRebatchMs = 0.0
        var rebatchMs = 0.0
        var batchBuilds = 0
        var attached = 0
        var released = 0
    }
    struct Renderer: Codable, Sendable {
        var objects, entities, loading, failed, meshes, triangles, textures, texturesLoading, textureFailures, lightmaps: Int
    }
    struct Settings: Codable, Sendable {
        var maxObjects: Double
        var drawDistance: Double
        var shadows: Bool
        var skyLight: Bool
        /// How far around the camera objects were loaded (`-SubstrataLoadDistance`).
        var loadDistance: Double?
        var cameraDistance: Float
        var cameraPitch: Float
        var orbitPeriod: Double
    }
    var runID: String
    var label: String
    var date: Date
    var device: String
    var systemVersion: String
    var host: String
    var settled: Bool
    var secondsToSettle: Double
    var thermalStateStart: String
    var thermalStateEnd: String
    var lowPowerMode: Bool
    var settings: Settings
    var rendererAtStart: Renderer
    var rendererAtEnd: Renderer
    /// Every renderer stat as Swift prints it, so stats added later show up without a change here.
    var rendererDescription: String
    var still: FrameSummary
    var orbit: FrameSummary
    var stillWork: Work
    var orbitWork: Work
    /// The flying stretch (`-SubstrataBenchFly`), how far it went along its path in metres, and
    /// the fewest and most objects shown on the way. Absent when it wasn't asked for.
    var fly: FrameSummary?
    var flyWork: Work?
    var flyMetres: Double?
    /// The speed asked for (0: forwards and run held throughout) and the highest reached, m/s.
    var flySpeed: Double?
    var flyTopSpeed: Double?
    var flyObjectsShownMin: Int?
    var flyObjectsShownMax: Int?
    /// Objects the server sent (all loaded, shown or not), when measuring began and at the end.
    var objectsLoadedAtStart: Int?
    var objectsLoadedAtEnd: Int?
    /// Merged far-away models (LOD chunks) the server sent, at the end. Zero when it sends none.
    var lodChunks: Int?
    /// The app's memory as iOS counts it against its limit (phys_footprint), in MB: when
    /// measuring began, at the end, and the highest since launch.
    var memoryAtStartMB: Double?
    var memoryAtEndMB: Double?
    var memoryPeakMB: Double?
    /// Each half second of the run, for spotting stalls and objects dropping out:
    /// [seconds since measuring began, fps, slowest ms, objects shown, objects loading, memory MB,
    /// our x, our y, objects wanted, far squares drawn, models attached and released since launch,
    /// objects held back, near squares kept as chunks for the object budget]. The place is there so two flights can be compared where they were, not
    /// when: one that stalls less gets further round in the same time.
    var timeline: [[Double]]
}

enum BenchmarkLog {
    static let logger = Logger(subsystem: "SubstrataClient", category: "bench")

    /// To the unified log, and to stdout for `devicectl ... --console`.
    static func note(_ text: String) {
        logger.notice("\(text, privacy: .public)")
        print("[bench] \(text)")
    }
}

/// The app's memory use as iOS counts it towards killing the app (`phys_footprint`), and the
/// highest it has been, in MB.
enum MemoryFootprint {
    static func read() -> (current: Double, peak: Double)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let mb = 1024.0 * 1024.0
        return (Double(info.phys_footprint) / mb, Double(info.ledger_phys_footprint_peak) / mb)
    }
}

extension ProcessInfo.ThermalState {
    var name: String {
        switch self {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }
}

#if os(iOS)
import SubstrataAssets
import SubstrataProtocol
import SubstrataRender
import UIKit

extension BenchmarkReport.Renderer {
    init(_ s: WorldRenderer.Stats) {
        self.init(objects: s.objects, entities: s.entities, loading: s.loading, failed: s.failed,
                  meshes: s.meshes, triangles: s.triangles, textures: s.textures,
                  texturesLoading: s.texturesLoading, textureFailures: s.textureFailures, lightmaps: s.lightmaps)
    }
}

/// Drives the 3D view through the benchmark: settle, measure still, measure orbiting, report.
@MainActor
final class BenchmarkRunner {
    enum Phase { case warmup, still, orbit, fly, done }

    let config: BenchmarkConfig
    private unowned let scene: World3DScene
    private let host: String
    /// How many objects the server has sent, and how far around the camera they were asked for.
    private let objectsLoaded: () -> Int
    private let lodChunks: () -> Int
    private let loadDistance: Double?
    /// Where our avatar is in the world, for the flying stretch.
    private let position: () -> SIMD3<Double>
    private var orbitDeltas: [Double] = []
    private var orbitWork = BenchmarkReport.Work()
    private var flyFrom: SIMD3<Double>?
    private var flyShown: (min: Int, max: Int)?
    private var flyMetres = 0.0, flyTopSpeed = 0.0
    private var flyLast: SIMD3<Double>?
    private var objectsLoadedAtStart: Int?
    private var memoryAtStart: Double?
    private(set) var phase = Phase.warmup
    private var deltas: [Double] = []
    private var stillDeltas: [Double] = []
    private var stillWork = BenchmarkReport.Work()
    private var timeline: [[Double]] = []
    private var bucketTime = 0.0, bucketFrames = 0, bucketSlowest = 0.0, measuredTime = 0.0
    /// Seconds measured in the current stretch (still or orbit), kept as a running sum: adding
    /// up every frame's time again each frame showed in device profiles.
    private var stretchTime = 0.0
    private var settled = false
    private var secondsToSettle = 0.0
    private var thermalStart = ProcessInfo.processInfo.thermalState
    private var rendererAtStart = BenchmarkReport.Renderer(WorldRenderer.Stats())
    private var task: Task<Void, Never>?

    init(config: BenchmarkConfig, scene: World3DScene, host: String, loadDistance: Double? = nil,
         objectsLoaded: @escaping () -> Int = { 0 }, lodChunks: @escaping () -> Int = { 0 },
         position: @escaping () -> SIMD3<Double> = { .zero }) {
        self.config = config
        self.scene = scene
        self.host = host
        self.loadDistance = loadDistance
        self.objectsLoaded = objectsLoaded
        self.lodChunks = lodChunks
        self.position = position
    }

    func start() {
        if let v = config.maxObjects { scene.budget.objects = v }
        if let v = config.drawDistance { scene.budget.distance = v }
        if let v = config.shadows { scene.lighting.shadows = v }
        if let v = config.skyLight { scene.lighting.skyLightOn = v }
        useBenchmarkCamera()
        BenchmarkLog.note("warming up for \(config.warmup) s")
        task = Task { [weak self] in
            guard let self else { return }
            let clock = ContinuousClock(), began = clock.now
            try? await Task.sleep(for: .seconds(self.config.warmup))
            let deadline = clock.now + .seconds(self.config.settleTimeout)
            // Settled: nothing loading for two checks in a row.
            var quiet = 0
            while clock.now < deadline, quiet < 2 {
                let s = self.scene.stats
                quiet = (s.objects > 0 && s.loading == 0 && s.texturesLoading == 0) ? quiet + 1 : 0
                try? await Task.sleep(for: .seconds(1))
            }
            self.settled = quiet >= 2
            self.secondsToSettle = (clock.now - began) / .seconds(1)
            self.rendererAtStart = .init(self.scene.stats)
            self.thermalStart = ProcessInfo.processInfo.thermalState
            self.objectsLoadedAtStart = self.objectsLoaded()
            self.memoryAtStart = MemoryFootprint.read()?.current
            BenchmarkLog.note("\(self.settled ? "settled" : "not settled") after \(Int(self.secondsToSettle)) s; measuring still for \(self.config.stillSeconds) s")
            self.writeMarker("measuring")
            _ = self.scene.takeTimings()
            // Again, in case anything moved the camera meanwhile (someone touching the phone).
            self.useBenchmarkCamera()
            self.phase = .still
        }
    }

    /// The orbit camera at the benchmark's distance and tilt (60 m and 0.45 unless given),
    /// never the walking camera: a run once measured from 5 m behind the avatar after the
    /// phone had been touched, and wasn't comparable with any other.
    private func useBenchmarkCamera() {
        if scene.player != nil { scene.stopWalking() }
        scene.distance = config.cameraDistance ?? World3DScene.benchmarkCameraDistance
        scene.pitch = config.cameraPitch ?? World3DScene.benchmarkCameraPitch
        scene.placeCamera()
    }

    /// Called for every rendered frame.
    func frame(_ delta: Double) {
        switch phase {
        case .warmup, .done: return
        case .still, .orbit, .fly: break
        }
        deltas.append(delta)
        measuredTime += delta
        stretchTime += delta
        bucketTime += delta
        bucketFrames += 1
        bucketSlowest = max(bucketSlowest, delta)
        if bucketTime >= 0.5 {
            timeline.append([measuredTime, Double(bucketFrames) / bucketTime, bucketSlowest * 1000,
                             Double(scene.stats.entities), Double(scene.stats.loading),
                             MemoryFootprint.read()?.current ?? 0, position().x, position().y,
                             Double(scene.stats.objects), Double(scene.stats.chunksDrawn),
                             Double(scene.stats.attached), Double(scene.stats.released),
                             Double(scene.stats.objectsHeldBack), Double(scene.stats.chunksKeptForBudget)])
            bucketTime = 0; bucketFrames = 0; bucketSlowest = 0
        }
        if phase == .orbit {
            scene.yaw += Float(delta * 2 * .pi / config.orbitPeriod)
            scene.placeCamera()
        }
        let elapsed = stretchTime
        if phase == .still, elapsed >= config.stillSeconds {
            stillDeltas = deltas
            stillWork = scene.takeTimings()
            deltas = []
            stretchTime = 0
            phase = .orbit
            BenchmarkLog.note("measuring orbit for \(config.orbitSeconds) s")
        } else if phase == .orbit, elapsed >= config.orbitSeconds {
            orbitDeltas = deltas
            orbitWork = scene.takeTimings()
            if config.flySeconds > 0 {
                deltas = []
                stretchTime = 0
                startFlying()
            } else {
                phase = .done
                finish()
            }
        } else if phase == .fly {
            let shown = scene.stats.entities
            flyShown = (min(flyShown?.min ?? shown, shown), max(flyShown?.max ?? shown, shown))
            if let p = scene.player {
                // Along the path, which a circle brings back to where it began.
                if let last = flyLast {
                    let gap = p.position - last
                    flyMetres += (gap * gap).sum().squareRoot()
                }
                flyLast = p.position
                let speed = (p.velocity * p.velocity).sum().squareRoot()
                flyTopSpeed = max(flyTopSpeed, speed)
                if config.flySpeed > 0 { scene.walkInput = SIMD2(speed < config.flySpeed ? 1 : 0, 0) }
            }
            if config.flyTurn > 0 {
                scene.yaw += Float(delta * 2 * .pi / config.flyTurn)
            }
            if elapsed >= config.flySeconds {
                phase = .done
                finish()
            }
        }
    }

    /// Flies as a player does: the walking camera behind our avatar, flying on, forwards
    /// held (and let go to keep to the speed asked for). The 3D view's own frame step moves it, so the objects around are asked for,
    /// chosen, loaded and let go exactly as in play.
    private func startFlying() {
        var from = position()
        from.z += config.flyHeight
        flyFrom = from
        scene.startWalking(at: from)
        scene.setFlying(true)
        scene.walkInput = SIMD2(1, 0)
        scene.running = config.flySpeed == 0
        phase = .fly
        BenchmarkLog.note("measuring flying for \(config.flySeconds) s from \(from) at \(config.flySpeed == 0 ? "full speed" : "\(config.flySpeed) m/s")")
    }

    private func finish() {
        let info = ProcessInfo.processInfo
        let memory = MemoryFootprint.read()
        let flying = flyFrom != nil
        var report = BenchmarkReport(
            runID: config.runID, label: config.label, date: .now,
            device: Self.modelIdentifier, systemVersion: UIDevice.current.systemVersion, host: host,
            settled: settled, secondsToSettle: secondsToSettle,
            thermalStateStart: thermalStart.name, thermalStateEnd: info.thermalState.name,
            lowPowerMode: info.isLowPowerModeEnabled,
            settings: .init(maxObjects: scene.budget.objects, drawDistance: scene.budget.distance,
                            shadows: scene.lighting.shadows, skyLight: scene.lighting.skyLightOn,
                            loadDistance: loadDistance, cameraDistance: scene.distance, cameraPitch: scene.pitch, orbitPeriod: config.orbitPeriod),
            rendererAtStart: rendererAtStart, rendererAtEnd: .init(scene.stats),
            rendererDescription: String(describing: scene.stats) + " " + scene.avatarMemory,
            still: FrameSummary(deltas: stillDeltas), orbit: FrameSummary(deltas: orbitDeltas),
            stillWork: stillWork, orbitWork: orbitWork,
            objectsLoadedAtStart: objectsLoadedAtStart, objectsLoadedAtEnd: objectsLoaded(), lodChunks: lodChunks(),
            memoryAtStartMB: memoryAtStart, memoryAtEndMB: memory?.current, memoryPeakMB: memory?.peak,
            timeline: timeline)
        if flying {
            report.fly = FrameSummary(deltas: deltas)
            report.flyWork = scene.takeTimings()
            report.flyMetres = flyMetres
            report.flySpeed = config.flySpeed
            report.flyTopSpeed = flyTopSpeed
            report.flyObjectsShownMin = flyShown?.min
            report.flyObjectsShownMax = flyShown?.max
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // Before the report, which the script waits for: what each shown object is and how it
        // is placed, to compare objects that look wrong with the desktop client.
        try? Data(scene.objectReport().utf8).write(to: BenchmarkConfig.reportURL(runID: config.runID, suffix: "objects.tsv"), options: .atomic)
        try? Data(scene.nearbyReport().utf8).write(to: BenchmarkConfig.reportURL(runID: config.runID, suffix: "nearby.tsv"), options: .atomic)
        do {
            let data = try encoder.encode(report)
            try data.write(to: BenchmarkConfig.reportURL(runID: config.runID), options: .atomic)
            BenchmarkLog.note(String(format: "done: still %.1f fps (p99 %.1f ms), orbit %.1f fps (p99 %.1f ms)",
                                     report.still.fps, report.still.p99Ms, report.orbit.fps, report.orbit.p99Ms))
            if let fly = report.fly, let work = report.flyWork {
                BenchmarkLog.note(String(format: "flying: %.1f fps (p99 %.1f ms, slowest %.1f ms, %d frames over 50 ms) over %.0f m, top speed %.0f m/s; objects shown %d to %d; %d put in, %d taken out; slowest update %.1f ms, slowest rebatch %.1f ms",
                                         fly.fps, fly.p99Ms, fly.maxMs, fly.over50Ms, report.flyMetres ?? 0, flyTopSpeed,
                                         report.flyObjectsShownMin ?? 0, report.flyObjectsShownMax ?? 0,
                                         work.attached - orbitWork.attached, work.released - orbitWork.released, work.slowestUpdateMs, work.slowestRebatchMs))
            }
            BenchmarkLog.note("report: \(String(decoding: data, as: UTF8.self))")
        } catch {
            BenchmarkLog.note("could not write the report: \(error)")
        }
        if config.exitWhenDone {
            // Give the log a moment to flush.
            Task {
                try? await Task.sleep(for: .seconds(1))
                exit(0)
            }
        }
    }

    private func writeMarker(_ name: String) {
        try? Data(name.utf8).write(to: BenchmarkConfig.reportURL(runID: config.runID, suffix: name))
    }

    private var dumpedWorld = false

    /// Writes what the server says about the world's terrain, water and fog next to the
    /// report, and the terrain's own files (height maps, mask maps, detail maps), so they can
    /// be looked at off the device. `world.txt` is written at once, and again with each
    /// file's size once the files are in.
    func dumpWorld(settings: WorldSettings, loader: ResourceLoader) {
        guard !dumpedWorld else { return }
        dumpedWorld = true
        let runID = config.runID
        let t = settings.terrain
        var lines = [
            "sun theta \(settings.sunTheta) phi \(settings.sunPhi)",
            "flags \(settings.flags) spawn \(settings.spawnPoint.x),\(settings.spawnPoint.y),\(settings.spawnPoint.z)",
            "fog layer0 A \(settings.fog.layer0A) scaleHeight \(settings.fog.layer0ScaleHeight) layer1 A \(settings.fog.layer1A) scaleHeight \(settings.fog.layer1ScaleHeight)",
            "terrain sectionWidth \(t.sectionWidthMetres) heightScale \(t.heightScale) waterZ \(t.waterZ) defaultZ \(t.defaultTerrainZ) flags \(t.flags)",
        ]
        var urls: [String] = []
        for section in t.sections {
            lines.append("section \(section.x),\(section.y) height [\(section.heightmapURL)] mask [\(section.maskMapURL)] trees [\(section.treeMaskMapURL)]")
            urls += [section.heightmapURL, section.maskMapURL, section.treeMaskMapURL]
        }
        for i in 0..<4 {
            lines.append("detail \(i) colour [\(t.detailColourMapURLs[i])] height [\(t.detailHeightMapURLs[i])] normal [\(t.detailNormalMapURLs[i])]")
            urls += [t.detailColourMapURLs[i], t.detailHeightMapURLs[i], t.detailNormalMapURLs[i]]
        }
        var seen = Set<String>()
        urls = urls.filter { !$0.isEmpty && seen.insert($0).inserted }
        let worldURL = BenchmarkConfig.reportURL(runID: runID, suffix: "world.txt")
        try? Data((lines + ["files pending"]).joined(separator: "\n").utf8).write(to: worldURL, options: .atomic)
        let spec = lines, files = urls
        Task {
            var lines = spec
            let urls = files
            for (i, url) in urls.enumerated() {
                // The file's own name, kept to characters that are safe in a path.
                let safe = String(url.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" ? $0 : "_" }.suffix(80))
                let name = "terrain-\(i)-\(safe)"
                do {
                    let bytes = try await loader.data(for: url)
                    try Data(bytes).write(to: BenchmarkConfig.reportURL(runID: runID, suffix: name), options: .atomic)
                    let head = bytes.prefix(8).map { String(format: "%02x", $0) }.joined()
                    lines.append("file \(name) bytes \(bytes.count) head \(head) url [\(url)]")
                } catch {
                    lines.append("missing [\(url)]: \(error)")
                }
                try? Data((lines + [i + 1 == urls.count ? "files done" : "files pending"]).joined(separator: "\n").utf8).write(to: worldURL, options: .atomic)
            }
            if urls.isEmpty {
                try? Data((lines + ["files done"]).joined(separator: "\n").utf8).write(to: worldURL, options: .atomic)
            }
        }
    }

    private static var modelIdentifier: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
#endif
