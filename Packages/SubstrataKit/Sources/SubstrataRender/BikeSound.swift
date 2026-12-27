import Foundation
import SubstrataWorld

/// The motorbike's sound, as upstream `BikePhysics::update` mixes it: three recordings of an
/// engine (idling, mid revs, high revs) each played faster or slower to match the engine's
/// revs and faded between by them, plus a tyre squeal as loud as the wheels skid.
///
/// This part is plain Swift; `BikeSoundPlayer` plays it.
public enum BikeSound {
    /// The firing frequency each recording was made at, in Hz (upstream's, from a spectrum).
    static let sourceFrequencies: SIMD3<Float> = [43.0 / 2, 72, 122]

    /// How fast to play each recording (1 is as recorded) and how loud (0 to 1), low first.
    public struct Mix: Sendable, Equatable {
        public var rates: SIMD3<Float>
        public var gains: SIMD3<Float>
    }

    /// The engine's mix at `rpm`.
    public static func engine(rpm: Double) -> Mix {
        let f = Float(max(rpm, 0)) / 60
        let low = sourceFrequencies.x, mid = sourceFrequencies.y, high = sourceFrequencies.z
        let highIntensity = 0.9 * smoothStep(mid * 0.6, high, f)
        let lowIntensity = (1 - smoothStep(low, mid, f) * 0.8) * (1 - highIntensity)
        let midIntensity = (1 - lowIntensity) * (1 - highIntensity)
        // Intensity is amplitude squared.
        let gains = SIMD3(max(0, lowIntensity).squareRoot(), max(0, midIntensity).squareRoot(), max(0, highIntensity).squareRoot())
        return Mix(rates: SIMD3(repeating: f) / sourceFrequencies, gains: gains)
    }

    /// Upstream gives each wheel's squeal the volume min(3, skid speed), beside an engine at
    /// 2.5. Ours is one sound for both wheels, so they are added: 0 to 1, 1 at 6 m/s.
    public static func squeal(_ bike: BikeMotion) -> Float {
        let skid = bike.wheels.reduce(0) { $0 + ($1.touching ? min(3, $1.skid) : 0) }
        return Float(skid / 6)
    }

    static func smoothStep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

#if canImport(AVFoundation)
import AVFoundation
import OSLog

/// Plays `BikeSound` while we ride a bike: four looping recordings through AVAudioEngine,
/// the engine's three each through a varispeed (which changes pitch with speed, as upstream's
/// resampling does).
@MainActor
public final class BikeSoundPlayer {
    private let engine = AVAudioEngine()
    private var engines: [(player: AVAudioPlayerNode, speed: AVAudioUnitVarispeed)] = []
    private let squeal = AVAudioPlayerNode()
    /// Loudness of the whole engine, and of the squeal at its loudest, against upstream's
    /// 2.5 and 3 (a phone's speaker is close to the ear).
    static let engineVolume: Float = 0.45
    static let squealVolume: Float = 0.55
    private var started = false
    private var sinceRestart: TimeInterval = 0
    private static let log = Logger(subsystem: "SubstrataKit", category: "sound")

    /// Nil if the sounds can't be read.
    public init?() {
        let names = ["bike_engine_low", "bike_engine_mid", "bike_engine_high", "tyre_squeal"]
        var buffers: [AVAudioPCMBuffer] = []
        for name in names {
            guard let url = Bundle.module.url(forResource: name, withExtension: "mp3", subdirectory: "Sounds"),
                  let file = try? AVAudioFile(forReading: url),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buffer)) != nil else {
                Self.log.error("can't read sound \(name, privacy: .public)")
                return nil
            }
            buffers.append(buffer)
        }
        for buffer in buffers.prefix(3) {
            let player = AVAudioPlayerNode(), speed = AVAudioUnitVarispeed()
            engine.attach(player)
            engine.attach(speed)
            engine.connect(player, to: speed, format: buffer.format)
            engine.connect(speed, to: engine.mainMixerNode, format: buffer.format)
            player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            player.volume = 0
            engines.append((player, speed))
        }
        engine.attach(squeal)
        engine.connect(squeal, to: engine.mainMixerNode, format: buffers[3].format)
        squeal.scheduleBuffer(buffers[3], at: nil, options: .loops, completionHandler: nil)
        squeal.volume = 0
        engine.prepare()
    }

    /// Sets the mix for the bike as it is now. Starts the sound the first time, and again if
    /// the system stopped it (a call, the app going to the background).
    public func update(_ bike: BikeMotion, dt: TimeInterval) {
        if !engine.isRunning {
            sinceRestart += dt
            guard !started || sinceRestart > 1 else { return }
            sinceRestart = 0
            start()
            guard engine.isRunning else { return }
        }
        let mix = BikeSound.engine(rpm: bike.rpm)
        for (i, e) in engines.enumerated() {
            // Varispeed plays at a quarter to four times the recording's speed.
            e.speed.rate = min(max(mix.rates[i], 0.25), 4)
            e.player.volume = mix.gains[i] * Self.engineVolume
        }
        squeal.volume = min(1, BikeSound.squeal(bike)) * Self.squealVolume
    }

    private func start() {
        started = true
#if os(iOS) || os(visionOS)
        // Game sound: mixes with other audio and follows the silent switch.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        try? AVAudioSession.sharedInstance().setActive(true)
#endif
        do {
            try engine.start()
            for e in engines { e.player.play() }
            squeal.play()
        } catch {
            Self.log.error("bike sound didn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Silences it, when we get off.
    public func stop() {
        for e in engines { e.player.stop() }
        squeal.stop()
        engine.stop()
    }
}
#endif
