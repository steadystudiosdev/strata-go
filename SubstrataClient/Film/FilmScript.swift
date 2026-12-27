import Foundation
import SubstrataWorld

/// A shot for a promo video, played by the app so the camera moves smoothly with nobody
/// touching the phone: `-SubstrataFilm "go sub://substrata.info/joblank; stick 1; wait 8"`
/// (see `scripts/film.sh`). Steps are separated by `;` or new lines; `#` starts a comment.
///
///     go <sub link>          travel there and wait for it to load
///     settle [s]             wait for models and pictures to load, at most s (60)
///     wait <s>
///     clip <name> / cut      note the start and end of the part to keep, in the log
///     stick <f> [r] [ease]   hold the stick: forwards and right, -1 to 1, eased over seconds
///     run on|off
///     look <turn> [tilt] [ease]   turn right and tilt up, degrees a second
///     aim <heading> [tilt]   face a way at once: degrees from the x axis, and up
///     distance <m> [ease]    how far the camera is behind us
///     side <degrees>         riding: film from this far round, rather than from behind
///     view first|third
///     fly on|off             and `cruise <m/s>` keeps a speed while flying, `rise <-1 to 1>`
///     ride <vehicle>         summon it (car, bike, hoverCar, boat, jetSki, snowboard,
///                            hoverboard) and get on
///     leave
///     jump [charge s]        and `kickflip`, `backflip`, `spin`, `grab <s>`
///     gas on|off, brake on|off, wheelie on|off
///     emote <name> / emote stop
struct FilmScript: Equatable {
    enum Step: Equatable {
        case go(SubURL)
        case settle(Double)
        case wait(Double)
        case clip(String)
        case cut
        case stick(forwards: Double, right: Double, ease: Double)
        case run(Bool)
        case look(turn: Double, tilt: Double, ease: Double)
        case aim(heading: Double, tilt: Double?)
        case distance(Double, ease: Double)
        case side(Double)
        case firstPerson(Bool)
        case fly(Bool)
        case cruise(Double)
        case rise(Double)
        case ride(SummonedVehicle)
        case leave
        case jump(charge: Double)
        case kickflip
        case trick(SnowboardMotion.Trick)
        case grab(Double)
        case gas(Bool)
        case brake(Bool)
        case wheelie(Bool)
        case emote(String?)
    }

    struct Problem: Error, Equatable, CustomStringConvertible {
        var step: String
        var description: String { "film script: can't read \"\(step)\"" }
    }

    var steps: [Step]

    init(_ text: String) throws(Problem) {
        steps = []
        for line in text.split(whereSeparator: \.isNewline) where line.first != "#" {
            for part in line.split(separator: ";") {
                let words = part.split(separator: " ").map(String.init)
                guard !words.isEmpty else { continue }
                guard let step = Self.step(words[0], Array(words.dropFirst())) else {
                    throw Problem(step: words.joined(separator: " "))
                }
                steps.append(step)
            }
        }
    }

    /// One step, or nil when the word isn't known or its numbers don't read.
    private static func step(_ word: String, _ rest: [String]) -> Step? {
        let numbers = rest.map { Double($0) }
        /// Number `i`, `fallback` when left out, or nil when it isn't one.
        func number(_ i: Int, _ fallback: Double? = nil) -> Double? {
            guard i < numbers.count else { return fallback }
            return numbers[i].flatMap { $0.isFinite ? $0 : nil }
        }
        var on: Bool? { rest == ["on"] ? true : rest == ["off"] ? false : nil }
        switch word {
        case "go": return rest.first.flatMap { SubURL($0) }.map { .go($0) }
        case "settle": return number(0, 60).map { .settle($0) }
        case "wait": return number(0).map { .wait($0) }
        case "clip": return rest.isEmpty ? nil : .clip(rest.joined(separator: " "))
        case "cut": return .cut
        case "stick":
            guard let f = number(0), let r = number(1, 0), let e = number(2, 0.5) else { return nil }
            return .stick(forwards: f, right: r, ease: e)
        case "run": return on.map { .run($0) }
        case "look":
            guard let turn = number(0), let tilt = number(1, 0), let e = number(2, 0.8) else { return nil }
            return .look(turn: turn, tilt: tilt, ease: e)
        case "aim":
            guard let heading = number(0) else { return nil }
            guard rest.count > 1 else { return .aim(heading: heading, tilt: nil) }
            return number(1).map { .aim(heading: heading, tilt: $0) }
        case "distance":
            guard let d = number(0), let e = number(1, 1) else { return nil }
            return .distance(d, ease: e)
        case "side": return number(0).map { .side($0) }
        case "view": return rest == ["first"] ? .firstPerson(true) : rest == ["third"] ? .firstPerson(false) : nil
        case "fly": return on.map { .fly($0) }
        case "cruise": return number(0).map { .cruise($0) }
        case "rise": return number(0).map { .rise($0) }
        case "ride": return rest.first.flatMap { SummonedVehicle(rawValue: $0) }.map { .ride($0) }
        case "leave": return .leave
        case "jump": return number(0, 0).map { .jump(charge: $0) }
        case "kickflip": return .kickflip
        case "backflip": return .trick(.backflip)
        case "spin": return .trick(.spin360)
        case "grab": return number(0).map { .grab($0) }
        case "gas": return on.map { .gas($0) }
        case "brake": return on.map { .brake($0) }
        case "wheelie": return on.map { .wheelie($0) }
        case "emote":
            guard !rest.isEmpty else { return nil }
            return .emote(rest == ["stop"] ? nil : rest.joined(separator: " "))
        default: return nil
        }
    }

    /// The text after `-SubstrataFilm`. Read from the arguments themselves, because
    /// `UserDefaults` takes text with semicolons apart as a property list.
    static func argument(in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: "-SubstrataFilm"), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }
}

/// A value that moves smoothly to where it is asked to be, for a camera that starts and stops
/// gently.
struct Eased: Equatable {
    var value: Double
    private var target: Double
    private var seconds = 0.0

    init(_ value: Double) {
        self.value = value
        target = value
    }

    /// Goes to `target`, most of the way in `seconds`.
    mutating func go(to target: Double, over seconds: Double) {
        self.target = target
        self.seconds = seconds
        if seconds <= 0 { value = target }
    }

    mutating func step(_ dt: Double) {
        guard value != target else { return }
        value += (target - value) * (seconds > 0 ? 1 - exp(-3 * dt / seconds) : 1)
        if abs(target - value) < 1e-4 { value = target }
    }
}
