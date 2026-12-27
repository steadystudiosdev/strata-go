import Foundation
import simd

/// The part of upstream's Winter object scripts that moves an object:
///
///     def evalTranslation(float time, WinterEnv env) vec3 : vec3(0.28, 0.2, 1.65)
///     def evalRotation(float time, WinterEnv env) vec3 : vec3(0, 0, 1) * time
///
/// Upstream (`Scripting.cpp`, `evalObjectScript`) adds `evalTranslation`'s result to the
/// object's position, and takes `evalRotation`'s result as the rotation in place of the
/// object's own axis and angle: its length is the angle and its direction the axis.
///
/// Only single-expression bodies of arithmetic, `vec3` and the common maths functions are
/// understood. Anything else (Lua, XML, `let`, `if`, helper functions) gives nil, and the
/// object is placed as if it had no script.
public struct WinterScript: Sendable {
    public var translation: Expression?
    public var rotation: Expression?

    public init?(_ source: String) {
        guard source.contains("def ") else { return nil }
        translation = Self.body(of: "evalTranslation", in: source)
        rotation = Self.body(of: "evalRotation", in: source)
        if translation == nil && rotation == nil { return nil }
    }

    /// The parsed scripts, since many objects share one and placement asks often.
    public static func cached(_ source: String) -> WinterScript? {
        if source.isEmpty { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let known = cache[source] { return known.script }
        let script = WinterScript(source)
        cache[source] = Cached(script: script)
        return script
    }

    private struct Cached { var script: WinterScript? }
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Cached] = [:]

    public enum Value: Equatable, Sendable {
        case number(Float)
        case vector(SIMD3<Float>)
    }

    public indirect enum Expression: Equatable, Sendable {
        case literal(Float)
        case time
        case negate(Expression)
        case binary(Character, Expression, Expression)
        case call(String, [Expression])

        public var usesTime: Bool {
            switch self {
            case .literal: false
            case .time: true
            case .negate(let e): e.usesTime
            case .binary(_, let a, let b): a.usesTime || b.usesTime
            case .call(_, let args): args.contains { $0.usesTime }
            }
        }

        public func value(time: Float) -> Value? {
            switch self {
            case .literal(let x): return .number(x)
            case .time: return .number(time)
            case .negate(let e):
                switch e.value(time: time) {
                case .number(let x): return .number(-x)
                case .vector(let v): return .vector(-v)
                case nil: return nil
                }
            case .binary(let op, let a, let b):
                guard let x = a.value(time: time), let y = b.value(time: time) else { return nil }
                switch (x, y) {
                case (.number(let p), .number(let q)):
                    switch op {
                    case "+": return .number(p + q)
                    case "-": return .number(p - q)
                    case "*": return .number(p * q)
                    default: return .number(p / q)
                    }
                case (.vector(let p), .vector(let q)):
                    switch op {
                    case "+": return .vector(p + q)
                    case "-": return .vector(p - q)
                    case "*": return .vector(p * q)
                    default: return .vector(p / q)
                    }
                case (.vector(let p), .number(let q)):
                    switch op {
                    case "*": return .vector(p * q)
                    case "/": return .vector(p / q)
                    default: return nil
                    }
                case (.number(let p), .vector(let q)):
                    return op == "*" ? .vector(q * p) : nil
                }
            case .call(let name, let args):
                var numbers: [Float] = []
                for a in args {
                    guard case .number(let x) = a.value(time: time) else { return nil }
                    numbers.append(x)
                }
                switch (name, numbers.count) {
                case ("vec3", 3): return .vector(SIMD3(numbers[0], numbers[1], numbers[2]))
                case ("vec3", 1): return .vector(SIMD3(repeating: numbers[0]))
                case ("sin", 1): return .number(sin(numbers[0]))
                case ("cos", 1): return .number(cos(numbers[0]))
                case ("tan", 1): return .number(tan(numbers[0]))
                case ("abs", 1): return .number(abs(numbers[0]))
                case ("sqrt", 1): return .number(numbers[0].squareRoot())
                case ("floor", 1): return .number(numbers[0].rounded(.down))
                case ("ceil", 1): return .number(numbers[0].rounded(.up))
                case ("exp", 1): return .number(exp(numbers[0]))
                case ("log", 1): return .number(log(numbers[0]))
                case ("toFloat", 1): return .number(numbers[0])
                case ("pow", 2): return .number(pow(numbers[0], numbers[1]))
                case ("min", 2): return .number(min(numbers[0], numbers[1]))
                case ("max", 2): return .number(max(numbers[0], numbers[1]))
                case ("mod", 2), ("fmod", 2): return .number(fmod(numbers[0], numbers[1]))
                default: return nil
                }
            }
        }

        public func vector(time: Float) -> SIMD3<Float>? {
            guard case .vector(let v) = value(time: time), v.x.isFinite, v.y.isFinite, v.z.isFinite else { return nil }
            return v
        }
    }

    /// What a script that does not depend on time does to its object, in Substrata space.
    /// Scripts that use `time` move every frame, which is not drawn yet, so they give nil
    /// for the part that moves.
    public var fixedTranslation: SIMD3<Float>? {
        guard let translation, !translation.usesTime else { return nil }
        return translation.vector(time: 0)
    }

    /// Upstream: the angle is the vector's length, and a zero vector means no rotation.
    public var fixedRotation: simd_quatf? {
        guard let rotation, !rotation.usesTime, let v = rotation.vector(time: 0) else { return nil }
        let angle = simd_length(v)
        guard angle.isFinite, angle > 0 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatf(angle: angle, axis: v / angle)
    }

    /// Whether the script moves or turns its object as time passes.
    public var changesWithTime: Bool {
        (translation?.usesTime ?? false) || (rotation?.usesTime ?? false)
    }

    /// The offset `evalTranslation` gives at `time` (upstream's global time, modulo an hour).
    /// Without a time, only a script that does not depend on it has an answer.
    public func translation(at time: Float?) -> SIMD3<Float>? {
        guard let translation else { return nil }
        if !translation.usesTime { return translation.vector(time: 0) }
        return time.flatMap { translation.vector(time: $0) }
    }

    /// The rotation `evalRotation` gives at `time`, as `translation(at:)`.
    public func rotation(at time: Float?) -> simd_quatf? {
        guard let rotation else { return nil }
        guard let v = rotation.usesTime ? time.flatMap({ rotation.vector(time: $0) }) : rotation.vector(time: 0) else { return nil }
        let angle = simd_length(v)
        guard angle.isFinite, angle > 0 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatf(angle: angle, axis: v / angle)
    }

    /// Upstream's script clock: the server's global time, modulo an hour (`Scripting.cpp`).
    public static func scriptTime(globalTime: Double) -> Float {
        let t = globalTime.truncatingRemainder(dividingBy: 3600)
        return Float(t < 0 ? t + 3600 : t)
    }

    // MARK: Parsing

    private static func body(of function: String, in source: String) -> Expression? {
        var tokens = tokenise(source)[...]
        while let at = tokens.firstIndex(of: .word("def")) {
            tokens = tokens[(at + 1)...]
            guard tokens.first == .word(function) else { continue }
            // (float time, WinterEnv env) vec3 :
            guard let colon = tokens.firstIndex(of: .symbol(":")) else { return nil }
            let header = tokens[tokens.index(after: tokens.startIndex)..<colon]
            guard header.first == .symbol("("), header.contains(.word("time")), header.last == .word("vec3") else { return nil }
            var rest = tokens[(colon + 1)...]
            if let next = rest.firstIndex(of: .word("def")) { rest = rest[..<next] }
            var parser = Parser(tokens: rest)
            guard let e = parser.sum(), parser.tokens.isEmpty else { return nil }
            return e
        }
        return nil
    }

    private enum Token: Equatable {
        case number(Float)
        case word(String)
        case symbol(Character)
    }

    private static func tokenise(_ source: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(source)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c == "#" { // comment to the end of the line
                while i < chars.count, chars[i] != "\n" { i += 1 }
                continue
            }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var j = i
                while j < chars.count, chars[j].isNumber || chars[j] == "." { j += 1 }
                if j < chars.count, chars[j] == "e" || chars[j] == "E" {
                    var k = j + 1
                    if k < chars.count, chars[k] == "-" || chars[k] == "+" { k += 1 }
                    if k < chars.count, chars[k].isNumber {
                        while k < chars.count, chars[k].isNumber { k += 1 }
                        j = k
                    }
                }
                tokens.append(Float(String(chars[i..<j])).map(Token.number) ?? .symbol("?"))
                if j < chars.count, chars[j] == "f" { j += 1 } // 1.0f
                i = j
                continue
            }
            if c.isLetter || c == "_" {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
                tokens.append(.word(String(chars[i..<j])))
                i = j
                continue
            }
            tokens.append(.symbol(c))
            i += 1
        }
        return tokens
    }

    private struct Parser {
        var tokens: ArraySlice<Token>

        mutating func take(_ symbol: Character) -> Bool {
            guard tokens.first == .symbol(symbol) else { return false }
            tokens.removeFirst()
            return true
        }

        mutating func sum() -> Expression? {
            guard var left = product() else { return nil }
            while true {
                if take("+") {
                    guard let right = product() else { return nil }
                    left = .binary("+", left, right)
                } else if take("-") {
                    guard let right = product() else { return nil }
                    left = .binary("-", left, right)
                } else { return left }
            }
        }

        mutating func product() -> Expression? {
            guard var left = unary() else { return nil }
            while true {
                if take("*") {
                    guard let right = unary() else { return nil }
                    left = .binary("*", left, right)
                } else if take("/") {
                    guard let right = unary() else { return nil }
                    left = .binary("/", left, right)
                } else { return left }
            }
        }

        mutating func unary() -> Expression? {
            if take("-") { return unary().map(Expression.negate) }
            guard let first = tokens.popFirst() else { return nil }
            switch first {
            case .number(let x): return .literal(x)
            case .symbol("("):
                guard let e = sum(), take(")") else { return nil }
                return e
            case .word("time"): return .time
            case .word("pi") where tokens.first != .symbol("("): return .literal(.pi)
            case .word("env"):
                // env.instance_index is 0 and env.num_instances is 1 for a lone object.
                guard take("."), case .word(let field)? = tokens.popFirst() else { return nil }
                switch field {
                case "instance_index": return .literal(0)
                case "num_instances": return .literal(1)
                default: return nil
                }
            case .word(let name):
                guard take("(") else { return nil }
                var args: [Expression] = []
                if !take(")") {
                    repeat {
                        guard let a = sum() else { return nil }
                        args.append(a)
                    } while take(",")
                    guard take(")") else { return nil }
                }
                return .call(name, args)
            default: return nil
            }
        }
    }
}
