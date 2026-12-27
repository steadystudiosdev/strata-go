import simd
import SubstrataProtocol

/// The round piece of the world shown in AR: on a table, scaled down, or around you at 1:1.
public struct TabletopArea: Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable, Identifiable {
        /// The parcel you are on (or the nearest one), on the table.
        case parcel
        /// The streets around you, on the table.
        case neighbourhood
        /// A wider district, on the table.
        case district
        /// Around you at full size, standing on the floor.
        case lifeSize

        public var id: String { rawValue }

        public var name: String {
            switch self {
            case .parcel: "Parcel"
            case .neighbourhood: "Neighbourhood"
            case .district: "District"
            case .lifeSize: "Life size"
            }
        }

        /// The radius in metres, for kinds that don't follow a parcel.
        public var radius: Double {
            switch self {
            case .parcel: 25
            case .neighbourhood: 60
            case .district: 150
            case .lifeSize: 50
            }
        }

        public var isLifeSize: Bool { self == .lifeSize }
    }

    public var kind: Kind
    /// The middle, in the world's x and y.
    public var centre: SIMD2<Double>
    /// Metres from the middle to the edge.
    public var radius: Double
    /// The parcel shown, for `.parcel`.
    public var parcel: ParcelID?

    public init(kind: Kind, centre: SIMD2<Double>, radius: Double, parcel: ParcelID? = nil) {
        self.kind = kind
        self.centre = centre
        self.radius = radius
        self.parcel = parcel
    }

    /// Room left round a parcel's corners, so the buildings on its edge show whole.
    public static let parcelMargin = 4.0
    /// How far to look for a parcel when standing on none.
    public static let parcelSearch = 60.0

    /// The area of `kind` around `point`. A parcel area is the parcel under `point`, or the
    /// nearest one within `parcelSearch`, circled with a little room; with none near it is a
    /// plain one of `Kind.parcel.radius`.
    public static func around(_ point: SIMD3<Double>, kind: Kind, parcels: [ParcelID: Parcel]) -> TabletopArea {
        let here = SIMD2(point.x, point.y)
        guard kind == .parcel else { return TabletopArea(kind: kind, centre: here, radius: kind.radius) }
        let valid = parcels.values.filter { $0.vertices.count >= 3 }
        var chosen: Parcel? = valid.first { $0.contains(here) }
        if chosen == nil {
            var best = parcelSearch
            for parcel in valid.sorted(by: { $0.id.value < $1.id.value }) {
                let d: Double = simd_distance(parcel.centre, here)
                if d <= best {
                    if chosen == nil || d < best { chosen = parcel }
                    best = d
                }
            }
        }
        guard let parcel = chosen else { return TabletopArea(kind: kind, centre: here, radius: kind.radius) }
        let centre = parcel.centre
        let corner = parcel.vertices.map { simd_distance($0, centre) }.max() ?? 0
        return TabletopArea(kind: kind, centre: centre, radius: max(corner + parcelMargin, 8), parcel: parcel.id)
    }

    /// The scale that fits the area in a circle of `tableRadius` metres: 1 at life size.
    public func scale(toFit tableRadius: Double) -> Double {
        guard !kind.isLifeSize, radius > 0 else { return 1 }
        return tableRadius / radius
    }

    /// How big the area is drawn on a table by default: 25 cm from the middle to the edge.
    public static let tableRadius = 0.25

    /// Whether `point` (the world's x and y) is inside the area.
    public func contains(_ point: SIMD2<Double>) -> Bool {
        simd_distance(point, centre) <= radius
    }
}
