#if os(iOS)
import Foundation
import SubstrataProtocol
import SubstrataWorld

/// Plays the `FilmScript` the app was launched with. It outlives the 3D view, which is made
/// again for each world travelled to; each new view hands itself over with `attach`.
@MainActor
final class FilmRunner {
    /// What the 3D view does for the script.
    struct Stage {
        let scene: World3DScene
        let session: WorldSession
        /// Walking, with no loading or login screen in the way.
        let isReady: @MainActor () -> Bool
        let go: @MainActor (SubURL) -> Void
        let board: @MainActor (UID) -> Void
        let leave: @MainActor () -> Void
    }

    /// Set when launched with a script; the buttons and name tags stay hidden throughout.
    static let shared: FilmRunner? = {
        guard let text = FilmScript.argument(in: CommandLine.arguments) else { return nil }
        do {
            return FilmRunner(try FilmScript(text))
        } catch {
            FilmRunner.log("\(error)")
            return nil
        }
    }()

    private let script: FilmScript
    private var stage: Stage?
    private var task: Task<Void, Never>?
    private var clip: String?

    // What the script holds, read each frame (`frame`).
    private var forwards = Eased(0), right = Eased(0)
    private var turn = Eased(0), tilt = Eased(0)
    private var distance: Eased?
    private var running = false
    private var rise = 0.0
    private var cruise: Double?

    private init(_ script: FilmScript) { self.script = script }

    private static func log(_ text: String) {
        BenchmarkLog.logger.notice("film: \(text, privacy: .public)")
        // To the millisecond, to find the clips in the recording.
        print("[film] \(String(format: "%.3f", Date.now.timeIntervalSince1970)) \(text)")
    }

    func attach(_ stage: Stage) {
        self.stage = stage
        guard task == nil else { return }
        task = Task { [weak self] in await self?.play() }
    }

    /// This frame's stick and look, as if from a game controller, and the camera's distance.
    func frame(_ delta: TimeInterval, scene: World3DScene) -> GameInput.Frame {
        forwards.step(delta); right.step(delta); turn.step(delta); tilt.step(delta)
        if distance != nil {
            distance!.step(delta)
            scene.distance = Float(distance!.value)
        }
        var frame = GameInput.Frame()
        frame.move = SIMD2(forwards.value, right.value)
        if let cruise, scene.flying, forwards.value > 0, let v = scene.player?.velocity {
            // Flying speeds up for as long as forwards is held. A touch of stick keeps the
            // speed and still steers it, so ease off to that as we get there.
            let speed = (v * v).sum().squareRoot()
            frame.move.x = speed > cruise * 1.1 ? 0 : min(max((cruise - speed) * 0.4, 0.01), 1)
        }
        // `World3DScene` turns 2.2 and tilts 1.6 radians a second at full look.
        frame.look = SIMD2(turn.value * .pi / 180 / 2.2, tilt.value * .pi / 180 / 1.6)
        frame.run = running
        frame.vertical = rise
        return frame
    }

    private func play() async {
        Self.log("loading")
        await ready(within: 180)
        for step in script.steps {
            guard !Task.isCancelled else { return }
            await run(step)
        }
        endClip()
        forwards.go(to: 0, over: 0.5); right.go(to: 0, over: 0.5)
        turn.go(to: 0, over: 0.5); tilt.go(to: 0, over: 0.5)
        Self.log("done")
    }

    private func run(_ step: FilmScript.Step) async {
        guard let stage else { return }
        let scene = stage.scene
        switch step {
        case .go(let link):
            stage.go(link)
            // A new world makes a new view; give it a moment to begin.
            await pause(1)
            await ready(within: 120)
            await settle(60)
        case .settle(let most): await settle(most)
        case .wait(let seconds): await pause(seconds)
        case .clip(let name):
            endClip()
            clip = name
            Self.log("clip \(name)")
        case .cut: endClip()
        case let .stick(f, r, ease):
            forwards.go(to: f, over: ease)
            right.go(to: r, over: ease)
        case .run(let on): running = on
        case let .look(t, up, ease):
            turn.go(to: t, over: ease)
            tilt.go(to: up, over: ease)
        case let .aim(heading, tilt):
            scene.yaw = Float(heading * .pi / 180 - .pi / 2)
            if let tilt { scene.pitch = Float(-tilt * .pi / 180) }
            scene.placeCamera()
        case let .distance(metres, ease):
            var d = distance ?? Eased(Double(scene.distance))
            d.go(to: metres, over: ease)
            distance = d
        case .side(let degrees): scene.filmSide = Float(degrees * .pi / 180)
        case .firstPerson(let on): scene.setFirstPerson(on)
        case .fly(let on): scene.setFlying(on)
        case .cruise(let speed): cruise = speed
        case .rise(let up): rise = up
        case .ride(let vehicle): await ride(vehicle)
        case .leave: stage.leave()
        case .jump(let charge):
            if scene.snowboard != nil {
                scene.boardJumpPressed()
                await pause(charge)
                scene.boardJumpReleased()
            } else {
                scene.jump()
            }
        case .kickflip: scene.boardJump(kickflip: true)
        case .trick(let trick): scene.boardTrick(trick)
        case .grab(let seconds):
            scene.boardGrab(true)
            await pause(seconds)
            scene.boardGrab(false)
        case .gas(let on): scene.gasHeld = on
        case .brake(let on): scene.brakeHeld = on
        case .wheelie(let on): scene.wheelieHeld = on
        case .emote(let name):
            guard let name else { return stage.session.stopGesture() }
            if let found = AvatarGesture.defaults.first(where: { $0.gesture.name.lowercased() == name.lowercased() }) {
                stage.session.performGesture(found.gesture)
            } else {
                Self.log("no emote \(name)")
            }
        }
    }

    /// Summons `vehicle` and gets on once it is here.
    private func ride(_ vehicle: SummonedVehicle) async {
        guard let stage else { return }
        guard stage.scene.summon(vehicle, session: stage.session) != .notLoggedIn else {
            return Self.log("log in to ride a \(vehicle.name.lowercased())")
        }
        for _ in 0..<40 {
            await pause(0.5)
            guard let uid = stage.session.summoned(vehicle), stage.scene.isDrawn(uid) else { continue }
            // A moment to land before we get on.
            await pause(1)
            stage.board(uid)
            return
        }
        Self.log("the \(vehicle.name.lowercased()) didn't come")
    }

    private func ready(within seconds: Double) async {
        let start = Date.now
        while Date.now.timeIntervalSince(start) < seconds, !Task.isCancelled {
            if stage?.isReady() == true { return }
            await pause(0.25)
        }
        Self.log("not ready after \(Int(seconds)) s, carrying on")
    }

    /// Waits until nothing has been loading for two seconds.
    private func settle(_ most: Double) async {
        let start = Date.now
        var quietSince: Date?
        while Date.now.timeIntervalSince(start) < most, !Task.isCancelled {
            if let s = stage?.scene.stats, s.objects > 0, s.loading == 0, s.texturesLoading == 0 {
                if Date.now.timeIntervalSince(quietSince ?? .now) >= 2 { break }
                if quietSince == nil { quietSince = .now }
            } else {
                quietSince = nil
            }
            await pause(0.25)
        }
        Self.log("settled after \(Int(Date.now.timeIntervalSince(start))) s")
    }

    private func endClip() {
        guard let clip else { return }
        Self.log("cut \(clip)")
        self.clip = nil
    }

    private func pause(_ seconds: Double) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(for: .seconds(seconds))
    }
}
#endif
