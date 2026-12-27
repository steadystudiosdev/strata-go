import simd
import Testing
import SubstrataProtocol
@testable import SubstrataWorld

@Suite("Tabletop area")
struct TabletopAreaTests {
    static func parcel(_ id: UInt32, x: Double, y: Double, width: Double, depth: Double) -> Parcel {
        var p = Parcel(id: ParcelID(id))
        p.vertices = [SIMD2(x, y), SIMD2(x + width, y), SIMD2(x + width, y + depth), SIMD2(x, y + depth)]
        return p
    }

    static let parcels: [ParcelID: Parcel] = [
        ParcelID(1): parcel(1, x: 0, y: 0, width: 20, depth: 30),
        ParcelID(2): parcel(2, x: 100, y: 0, width: 2, depth: 2),
    ]

    @Test func circlesTheParcelWeAreOn() {
        let area = TabletopArea.around(SIMD3(5, 5, 2), kind: .parcel, parcels: Self.parcels)
        #expect(area.parcel == ParcelID(1))
        #expect(area.centre == SIMD2(10, 15))
        // Half the diagonal of 20 by 30, and the margin.
        let corner = (10.0 * 10 + 15 * 15).squareRoot()
        #expect(abs(area.radius - (corner + TabletopArea.parcelMargin)) < 1e-9)
        for v in Self.parcels[ParcelID(1)]!.vertices { #expect(area.contains(v)) }
    }

    @Test func takesTheNearestParcelWhenOnNone() {
        let area = TabletopArea.around(SIMD3(90, 5, 0), kind: .parcel, parcels: Self.parcels)
        #expect(area.parcel == ParcelID(2))
        #expect(area.centre == SIMD2(101, 1))
        // A small parcel still makes a model big enough to see.
        #expect(area.radius == 8)
    }

    @Test func fallsBackToAPlainCircleFarFromParcels() {
        let area = TabletopArea.around(SIMD3(-500, -500, 0), kind: .parcel, parcels: Self.parcels)
        #expect(area.parcel == nil)
        #expect(area.centre == SIMD2(-500, -500))
        #expect(area.radius == TabletopArea.Kind.parcel.radius)
    }

    @Test func otherKindsCircleWhereWeAre() {
        for kind in [TabletopArea.Kind.neighbourhood, .district, .lifeSize] {
            let area = TabletopArea.around(SIMD3(5, 5, 2), kind: kind, parcels: Self.parcels)
            #expect(area.parcel == nil)
            #expect(area.centre == SIMD2(5, 5))
            #expect(area.radius == kind.radius)
        }
    }

    @Test func fitsTheTableButLifeSizeStaysWhole() {
        let table = TabletopArea(kind: .neighbourhood, centre: .zero, radius: 50)
        #expect(abs(table.scale(toFit: 0.25) - 0.005) < 1e-12)
        let life = TabletopArea(kind: .lifeSize, centre: .zero, radius: 80)
        #expect(life.scale(toFit: 0.25) == 1)
    }
}
