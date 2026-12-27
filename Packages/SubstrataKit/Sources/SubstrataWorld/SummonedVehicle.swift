import Foundation
import simd
import SubstrataProtocol

/// The vehicles anyone logged in can summon, as upstream `GUIClient::summonBike` and friends:
/// each a model the server lets anyone create with the summoned flag
/// (server/ObjectPermissions.cpp `userCanCreateSummonedObject`), with upstream's script,
/// materials, size and mass (resources/summoned_*_script.xml and *_mats.xml, bundled).
public enum SummonedVehicle: String, CaseIterable, Sendable, Identifiable {
    case car, bike, hoverCar, boat, jetSki, snowboard, hoverboard

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .car: "Car"
        case .bike: "Motorbike"
        case .hoverCar: "Hover car"
        case .boat: "Boat"
        case .jetSki: "Jet ski"
        case .snowboard: "Snowboard"
        case .hoverboard: "Hoverboard"
        }
    }

    /// Upstream `VehiclesShared`: the model the server makes it with. Servers only let anyone
    /// summon these six models (upstream `userCanCreateSummonedObject`), so a hoverboard goes
    /// up as a snowboard with a hovering script, and this app draws it with its own model
    /// (`drawnModelURL`). Other clients see a snowboard floating.
    public var modelURL: String {
        switch self {
        case .car: "deLorean2_0_glb_5923323464955550713.bmesh"
        case .bike: "optimized_dressed_fix7_offset4_glb_4474648345850208925.bmesh"
        case .hoverCar: "peugot_closed_glb_2887717763908023194.bmesh"
        case .boat: "poweryacht3_2_glb_17116251394697619807.bmesh"
        case .jetSki: "Jet_Ski_obj_3200017390617214853.bmesh"
        case .snowboard, .hoverboard: Self.snowboardModelURL
        }
    }

    static let snowboardModelURL = "_UB_2026_Black_Red_Snowboard_glb_13786249306117967103.bmesh"

    /// The model this app draws it with.
    public var drawnModelURL: String {
        self == .hoverboard ? Self.hoverboardModelURL : modelURL
    }

    /// The bundled hoverboard mesh's resource URL, named from its bytes as desktop names an
    /// upload (`ResourceNaming`; a test checks it). Remake both with
    /// Tools/Hoverboard/make_hoverboard.py.
    public static let hoverboardModelURL = "hoverboard_bmesh_2089831916284161357.bmesh"

    /// The bundled hoverboard mesh, which servers don't have: it goes into the resource cache
    /// under `hoverboardModelURL`, so it is drawn from there.
    public static var hoverboardModelFile: [UInt8]? {
        guard let url = Bundle.module.url(forResource: "hoverboard", withExtension: "bmesh", subdirectory: "Vehicles"),
              let data = try? Data(contentsOf: url) else { return nil }
        return [UInt8](data)
    }

    /// The hoverboard's own bounds, as `Tools/Hoverboard/make_hoverboard.py` prints them.
    static let hoverboardBounds = (min: SIMD3<Float>(-0.56, -0.056, -0.165), max: SIMD3<Float>(0.56, 0.077, 0.165))

    /// `ob` as this app draws it: a summoned snowboard whose script hovers is shown as a
    /// hoverboard. Anything else comes back unchanged. Cheap for other objects: one string
    /// comparison.
    public static func drawnLocally(_ ob: WorldObject) -> WorldObject {
        guard ob.modelURL == snowboardModelURL, VehicleScript.cached(ob.script)?.hovers == true else { return ob }
        var drawn = ob
        drawn.modelURL = hoverboardModelURL
        // One file, with no LOD levels.
        drawn.maxModelLODLevel = 0
        drawn.boundsMin = hoverboardBounds.min
        drawn.boundsMax = hoverboardBounds.max
        return drawn
    }

    var resourceName: String {
        switch self {
        case .car: "car"
        case .bike: "bike"
        case .hoverCar: "hovercar"
        case .boat: "boat"
        case .jetSki: "jet_ski"
        case .snowboard: "snowboard"
        case .hoverboard: "hoverboard"
        }
    }

    /// Model-space bounds, as upstream gives them.
    var bounds: (min: SIMD3<Float>, max: SIMD3<Float>) {
        switch self {
        case .car: (SIMD3(-1.3898703, -0.9157071, -2.365502), SIMD3(1.3898582, 0.8355373, 3.8338537))
        case .bike: (SIMD3(-2.432, -3.09, -4.352), SIMD3(2.431, 4.994, 2.432))
        case .hoverCar: (SIMD3(-1.053, -0.058, -2.163), SIMD3(1.053, 1.284, 2.225))
        case .boat: (SIMD3(-0.281, -0.165, -1.25), SIMD3(0.281, 0.25, 1.25))
        case .jetSki: (SIMD3(-1.167, -0.423, -0.122), SIMD3(1.087, 0.423, 0.641))
        case .snowboard: (SIMD3(-0.95142, -0.132507, -0.188208), SIMD3(0.950202, 0.131274, 0.186821))
        // The model the server holds: the snowboard's.
        case .hoverboard: (SIMD3(-0.95142, -0.132507, -0.188208), SIMD3(0.950202, 0.131274, 0.186821))
        }
    }

    var scale: SIMD3<Float> {
        switch self {
        case .bike: SIMD3(repeating: 0.18)
        case .boat: SIMD3(5.5, 4.2, 4.7)
        case .jetSki: SIMD3(repeating: 1.6)
        default: SIMD3(repeating: 1)
        }
    }

    var mass: Float {
        switch self {
        case .car: 1233
        case .bike: 200
        case .hoverCar: 1000
        case .boat: 5000
        case .jetSki: 265
        case .snowboard: 50
        case .hoverboard: 30
        }
    }

    var centreOfMassOffset: SIMD3<Float> {
        switch self {
        case .car: SIMD3(0, -0.3, 1)
        case .boat: SIMD3(0, -0.1, 0)
        case .jetSki: SIMD3(0, 0, -0.2)
        default: .zero
        }
    }

    /// How far in front of us it appears, and how high above our feet.
    var placement: (ahead: Double, up: Double) {
        switch self {
        case .bike: (2, 0.55)
        case .snowboard: (2, 0.25)
        // Floating at its hover height.
        case .hoverboard: (2, 0.2)
        case .hoverCar: (3, 0.0493)
        default: (3, 1.0493)
        }
    }

    /// Its script, from the bundle.
    public var script: String {
        Self.resource("summoned_\(resourceName)_script") ?? ""
    }

    /// Its materials, from the bundle.
    public var materials: [WorldMaterial] {
        guard let xml = Self.resource("\(resourceName)_mats") else { return [] }
        return VehicleScript.elements("material", in: xml).map(Self.material)
    }

    static func resource(_ name: String) -> String? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Vehicles") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Upstream `WorldMaterial::loadFromXMLElem`, with the flags the file saved.
    static func material(_ xml: String) -> WorldMaterial {
        var m = WorldMaterial()
        func text(_ name: String, in body: String = xml) -> String? {
            VehicleScript.element(name, in: body)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func colour(_ name: String) -> SIMD3<Float>? { VehicleScript.vector(name, in: xml).map(SIMD3<Float>.init) }
        func scalar(_ name: String, _ fallback: Float) -> ScalarValue {
            guard let body = VehicleScript.element(name, in: xml) else { return ScalarValue(fallback) }
            return ScalarValue(text("val", in: body).flatMap(Float.init) ?? fallback, textureURL: text("texture_url", in: body) ?? "")
        }
        m.colour = colour("colour_rgb") ?? SIMD3(repeating: 0.85)
        m.colourTextureURL = text("colour_texture_url") ?? ""
        m.emission = colour("emission_rgb") ?? .zero
        m.emissionTextureURL = text("emission_texture_url") ?? ""
        m.emissionLuminousFluxOrLuminance = text("emission_lum_flux_or_lum").flatMap(Float.init) ?? 0
        m.roughness = scalar("roughness", 0.5)
        m.metallicFraction = scalar("metallic_fraction", 0)
        m.normalMapURL = text("normal_map_url") ?? ""
        m.opacity = scalar("opacity", 1)
        if let t = text("tex_matrix") {
            let parts = t.split(whereSeparator: \.isWhitespace).compactMap { Float($0) }
            if parts.count == 4 { m.textureMatrix = SIMD4(parts[0], parts[1], parts[2], parts[3]) }
        }
        m.flags = text("flags").flatMap(UInt32.init) ?? 0
        return m
    }

    /// Whether `ob` is one of these that `creator` summoned before, which upstream moves to us
    /// rather than making another.
    public func isSummoned(_ ob: WorldObject, by creator: UserID) -> Bool {
        guard ob.creatorID == creator, let kind = VehicleScript(script: ob.script)?.kind else { return false }
        switch self {
        case .car: return kind == .car
        case .bike: return kind == .bike
        case .hoverCar: return kind == .hoverCar
        // Boats, jet skis and boards by their model too, as upstream.
        case .boat, .jetSki: return kind == .boat && ob.modelURL == modelURL
        // As we hold it: a hoverboard is drawn with its own model (`drawnLocally`).
        case .snowboard, .hoverboard: return kind == .snowboard && ob.modelURL == drawnModelURL
        }
    }

    /// Where it goes for someone with eyes at `eyes` looking along `heading` (radians from the
    /// x axis): ahead of them on the ground, side on, as upstream.
    public func transform(eyes: SIMD3<Double>, heading: Double) -> (position: SIMD3<Double>, axis: SIMD3<Float>, angle: Float) {
        let ahead = SIMD3(cos(heading), sin(heading), 0) * placement.ahead
        let position = eyes + ahead + SIMD3(0, 0, -1.67 + placement.up)
        let modelTurn = VehicleScript(script: script)?.modelToYForwards ?? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let q = (simd_quatd(angle: heading, axis: SIMD3(0, 0, 1)) * modelTurn).normalized
        let angle = q.angle
        let axis = simd_length(q.imag) > 1e-9 ? SIMD3<Float>(q.axis) : SIMD3<Float>(0, 0, 1)
        return (position, axis, Float(angle))
    }

    /// A new one to ask the server for, as upstream makes it.
    public func newObject(eyes: SIMD3<Double>, heading: Double) -> WorldObject {
        var ob = WorldObject(uid: UID(0)) // The server gives it a UID.
        ob.modelURL = modelURL
        ob.maxModelLODLevel = 2
        // Collidable, dynamic, summoned, kept out of LOD chunks.
        ob.flags = 1 << 0 | 1 << 3 | 1 << 4 | 1 << 9
        ob.materials = materials
        let t = transform(eyes: eyes, heading: heading)
        ob.position = t.position
        ob.axis = t.axis
        ob.angle = t.angle
        ob.scale = scale
        ob.boundsMin = bounds.min
        ob.boundsMax = bounds.max
        ob.centreOfMassOffset = centreOfMassOffset
        ob.script = script
        ob.mass = mass
        return ob
    }
}
