import Foundation
import simd
import SubstrataProtocol

/// What an object's XML script says about riding it, as upstream `Scripting::parseXMLScript`
/// reads `<boat>`, `<hover_car>`, `<bike>`, `<car>` and `<snowboard>`: where its seats are, and
/// which way its model faces.
public struct VehicleScript: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case boat, hoverCar = "hover_car", bike, car, snowboard
    }

    public var kind: Kind
    /// Model space to a space where the vehicle faces +y with +z up (upstream
    /// `model_to_y_forwards_rot_2 * model_to_y_forwards_rot_1`).
    public var modelToYForwards: simd_quatd
    /// Each seat's position in model space, without scale. Seat 0 drives. A snowboard's one
    /// seat is the middle of its bindings, where the rider stands.
    public var seats: [SIMD3<Double>]
    /// Where each seat's rider holds on (handlebars), in model space, without scale: either
    /// hand may have none, and then that arm rests.
    public var handHolds: [HandHolds]
    /// Boats: the propeller, which pushes only under water, in model space.
    public var propellerPoint = SIMD3<Double>(0, 0.2, -6.2)
    public var thrustForce = 40_000.0
    /// Snowboards (upstream `SnowboardScriptSettings` defaults).
    public var pushAcceleration = 3.0
    public var brakeAcceleration = 8.0
    public var turnRate = 1.6
    /// How fast a board leaves the ground when it jumps, m/s.
    public var jumpSpeed = 3.0
    /// The speed at which a snowboarder is fully crouched, m/s.
    public var fastSpeed = 14.0
    /// Where a snowboarder's ankles go, in model space, if the script says (upstream
    /// `left_foot_point_os`): in the bindings.
    public var footPoints = HandHolds()
    /// Hoverboards: a snowboard script with `<hover_height>`, how high the board's origin
    /// floats above the ground, metres (0: a board on the snow). Our own addition; upstream
    /// readers skip it and ride it as a snowboard.
    public var hoverHeight = 0.0
    /// Cars (upstream `CarScriptSettings` defaults).
    public var maxSteeringAngle = 0.78525
    public var engineMaxTorque = 500.0
    public var engineMaxRPM = 6000.0
    public var maxBrakeTorque = 1500.0
    public var rearWheelRadius = 0.42
    public var longitudinalFriction = 1.0
    public var lateralFriction = 1.0
    /// Cars: bumper to bumper along the way it faces, from the convex hull, if the script gives one.
    public var length: Double?

    /// `VehicleScript(script:)`, parsed once per distinct script, for callers that ask every
    /// frame (others' vehicles and their riders).
    public static func cached(_ script: String) -> VehicleScript? {
        if script.isEmpty { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let known = cache[script] { return known.script }
        let parsed = VehicleScript(script: script)
        cache[script] = Cached(script: parsed)
        return parsed
    }

    private struct Cached { var script: VehicleScript? }
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Cached] = [:]

    /// Reads `script`, or nil when it describes no vehicle (or isn't XML).
    public init?(script: String) {
        let text = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("<") else { return nil }
        guard let kind = Kind.allCases.first(where: { Self.element($0.rawValue, in: text) != nil }),
              let body = Self.element(kind.rawValue, in: text) else { return nil }
        self.kind = kind
        // Upstream's car defaults turn a y-up model facing -z; the others default to none.
        let defaultRot1 = kind == .car ? simd_quatd(angle: .pi / 2, axis: SIMD3(1, 0, 0)) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let defaultRot2 = kind == .car ? simd_quatd(angle: .pi, axis: SIMD3(0, 0, 1)) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let rot1 = Self.vector("model_to_y_forwards_rot_1", in: body).map(Self.rotation) ?? defaultRot1
        let rot2 = Self.vector("model_to_y_forwards_rot_2", in: body).map(Self.rotation) ?? defaultRot2
        modelToYForwards = rot2 * rot1
        let seatBodies = Self.elements("seat", in: body).filter { Self.vector("seat_position", in: $0) != nil }
        seats = seatBodies.compactMap { Self.vector("seat_position", in: $0) }
        handHolds = seatBodies.map {
            HandHolds(left: Self.vector("left_hand_hold_point_os", in: $0), right: Self.vector("right_hand_hold_point_os", in: $0))
        }
        if kind == .snowboard, seats.isEmpty {
            seats = [.zero]
            handHolds = [HandHolds()]
        }
        guard !seats.isEmpty else { return nil }
        if kind == .snowboard {
            if let v = Self.number("push_acceleration", in: body), v >= 0, v <= 20 { pushAcceleration = v }
            if let v = Self.number("brake_acceleration", in: body), v >= 0, v <= 30 { brakeAcceleration = v }
            if let v = Self.number("turn_rate", in: body), v >= 0, v <= 6 { turnRate = v }
            if let v = Self.number("hover_height", in: body), v > 0, v <= 2 { hoverHeight = v }
            if let v = Self.number("jump_speed", in: body), v >= 0, v <= 20 { jumpSpeed = v }
            if let v = Self.number("fast_speed", in: body), v > 0, v <= 200 { fastSpeed = v }
            if let seat = seatBodies.first {
                footPoints = HandHolds(left: Self.vector("left_foot_point_os", in: seat), right: Self.vector("right_foot_point_os", in: seat))
            }
        }
        if kind == .car {
            func setting(_ name: String, _ range: ClosedRange<Double>) -> Double? {
                Self.number(name, in: body).flatMap { range.contains($0) ? $0 : nil }
            }
            maxSteeringAngle = setting("max_steering_angle", 0 ... 1.5) ?? maxSteeringAngle
            engineMaxTorque = setting("engine_max_torque", 0 ... 100_000) ?? engineMaxTorque
            engineMaxRPM = setting("engine_max_RPM", 100 ... 30_000) ?? engineMaxRPM
            maxBrakeTorque = setting("max_brake_torque", 0 ... 100_000) ?? maxBrakeTorque
            rearWheelRadius = setting("rear_wheel_radius", 0.05 ... 5) ?? rearWheelRadius
            longitudinalFriction = setting("longitudinal_friction_factor", 0 ... 100) ?? longitudinalFriction
            lateralFriction = setting("lateral_friction_factor", 0 ... 100) ?? lateralFriction
            let points = Self.element("convex_hull_points", in: body).map { Self.elements("point", in: $0) } ?? []
            let along = points.compactMap { Self.vector("p", in: "<p>\($0)</p>") }.map { (rot2 * rot1).act($0).y }
            if let lo = along.min(), let hi = along.max(), hi - lo > 0.5 { length = hi - lo }
        }
        if kind == .boat {
            if let p = Self.vector("propellor_point_os", in: body) { propellerPoint = p }
            if let f = Self.number("thrust_force", in: body) { thrustForce = f }
        }
    }

    /// A snowboard that floats over the ground.
    public var hovers: Bool { kind == .snowboard && hoverHeight > 0 }

    public init(kind: Kind, modelToYForwards: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), seats: [SIMD3<Double>]) {
        self.kind = kind
        self.modelToYForwards = modelToYForwards
        self.seats = seats
        handHolds = seats.map { _ in HandHolds() }
    }

    public struct HandHolds: Equatable, Sendable {
        public var left: SIMD3<Double>?
        public var right: SIMD3<Double>?
        public init(left: SIMD3<Double>? = nil, right: SIMD3<Double>? = nil) {
            self.left = left
            self.right = right
        }
    }

    /// Where a seat's rider holds on, in the world, for the vehicle at `position` turned by
    /// `rotation` (no scale), as upstream `ob_to_world * left_hand_hold_point_os`.
    public func handHolds(_ seat: Int, position: SIMD3<Double>, rotation: simd_quatd) -> HandHolds {
        guard seat >= 0, seat < handHolds.count else { return HandHolds() }
        let h = handHolds[seat]
        return HandHolds(left: h.left.map { position + rotation.act($0) }, right: h.right.map { position + rotation.act($0) })
    }

    /// From seat space (sitting at the origin, facing +y, +z up) to the world, for a vehicle
    /// placed at `position` turned by `rotation` (no scale), as upstream
    /// `getSeatToWorldTransformNoScale`.
    public func seatToWorld(_ seat: Int, position: SIMD3<Double>, rotation: simd_quatd) -> (position: SIMD3<Double>, rotation: simd_quatd) {
        let p = seats[min(max(seat, 0), seats.count - 1)]
        // A snowboarder stands across the board, as upstream: a quarter turn about z, so the
        // rider faces the board's -x edge with its nose (board +y) to their right.
        let across = kind == .snowboard ? simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1)) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        return (position + rotation.act(p), rotation * modelToYForwards.inverse * across)
    }

    /// A model-space point as a seat's rider sees it: x to their right, y to their front, z
    /// up, metres from the seat.
    public func inSeat(_ seat: Int, _ point: SIMD3<Double>) -> SIMD3<Double> {
        let (p, q) = seatToWorld(seat, position: .zero, rotation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
        return q.inverse.act(point - p)
    }

    /// Upstream reads a rotation as an axis whose length is the angle.
    static func rotation(_ v: SIMD3<Double>) -> simd_quatd {
        let angle = simd_length(v)
        return angle < 1e-4 ? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) : simd_quatd(angle: angle, axis: v / angle)
    }

    // MARK: A little XML

    /// The text inside the first `<name>…</name>`.
    static func element(_ name: String, in text: String) -> String? {
        elements(name, in: text).first
    }

    static func elements(_ name: String, in text: String) -> [String] {
        var found: [String] = []
        var rest = text[...]
        while true {
            // `<name>` or `<name attributes…>`, not `<name_longer>`.
            guard let start = rest.range(of: "<\(name)") else { break }
            let after = rest[start.upperBound...]
            guard let next = after.first, next == ">" || next == " " || next == "\n" || next == "\t",
                  let tagEnd = after.range(of: ">") else {
                rest = after
                continue
            }
            guard let close = rest[tagEnd.upperBound...].range(of: "</\(name)>") else { break }
            found.append(String(rest[tagEnd.upperBound ..< close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return found
    }

    static func number(_ name: String, in text: String) -> Double? {
        element(name, in: text).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    static func vector(_ name: String, in text: String) -> SIMD3<Double>? {
        guard let inner = element(name, in: text) else { return nil }
        let parts = inner.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "," || $0 == "\r" }).compactMap { Double($0) }
        guard parts.count == 3, parts.allSatisfy(\.isFinite) else { return nil }
        return SIMD3(parts[0], parts[1], parts[2])
    }
}

extension WorldObject {
    /// Upstream `WorldObject::DYNAMIC_FLAG`: moved by physics, which vehicles need to be.
    public var isDynamic: Bool { flags & (1 << 3) != 0 }

    /// The object's rotation as a quaternion.
    public var orientation: simd_quatd {
        let a = SIMD3<Double>(axis)
        let length = simd_length(a)
        guard length > 1e-9, angle.isFinite else { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        return simd_quatd(angle: Double(angle), axis: a / length)
    }
}
