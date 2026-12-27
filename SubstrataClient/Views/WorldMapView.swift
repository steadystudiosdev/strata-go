import SwiftUI
import SubstrataProtocol
import SubstrataWorld

/// A top-down map of the world: the website's overhead image, parcels as outlines and, if turned
/// on, objects as dots. Looks down the z axis with x to the east and y to the north. Drag to move
/// around (which loads the objects there), pinch to zoom, tap a parcel to see who owns it.
struct WorldMapView: View {
    @EnvironmentObject private var session: WorldSession

    /// Points per metre.
    @State private var zoom: Double = 0.5
    @State private var zoomAtGestureStart: Double?
    /// The drag in progress, in points.
    @State private var dragOffset: CGSize = .zero
    @State private var selectedParcel: ParcelID?
    @StateObject private var tiles = MapTileLoader()
    @AppStorage("map.showOverhead") private var showOverhead = true
    @AppStorage("map.showMyParcels") private var showMyParcels = true
    /// The object layer: off by default, and separate from whether objects load, since the
    /// 3D view always loads them.
    @AppStorage("map.drawObjects") private var drawsObjects = false

    private static let zoomRange = 0.01...20.0
    /// Counts the session's world and avatar changes, so the map redraws with them.
    @State private var worldTick = 0

    var body: some View {
        // Reading the revision makes the map redraw when objects or parcels change.
        let _ = worldTick
        let _ = tiles.revision
        let world = session.world
        let centre = currentCentre
        let showObjects = drawsObjects && session.loadsObjects
        let overhead = showOverhead && hasOverheadImage
        let me = showMyParcels ? session.loggedInUser?.userID : nil

        GeometryReader { geo in
            let wanted = overhead ? wantedTiles(centre: centre, size: geo.size) : []
            Canvas { context, size in
                let map = MapTransform(centre: centre, zoom: zoom, size: size)
                if overhead { drawTiles(map: map, in: &context) }
                drawParcels(world, map: map, highlightingFor: me, in: &context)
                if showObjects { drawObjects(world, map: map, in: &context) }
                drawAvatars(world, map: map, in: &context)
                drawCamera(map: map, showLoadArea: showObjects, in: &context)
            }
            .onChange(of: wanted, initial: true) {
                tiles.request(wanted, host: tileHost)
            }
            .background(Color(white: 0.08))
            .contentShape(Rectangle())
            .gesture(panGesture)
            .simultaneousGesture(zoomGesture)
            .onTapGesture(coordinateSpace: .local) { point in
                let map = MapTransform(centre: centre, zoom: zoom, size: geo.size)
                selectedParcel = world.parcel(at: map.world(point))?.id
            }
        }
        .overlay(alignment: .topLeading) { statusBadge(world) }
        .overlay(alignment: .bottom) {
            if let id = selectedParcel, let parcel = world.parcels[id] {
                ParcelCard(parcel: parcel, access: session.loggedInUser.map { parcel.access(for: $0.userID) }) { selectedParcel = nil }
                    .padding()
            }
        }
        .overlay {
            if world.parcels.isEmpty && world.objects.isEmpty {
                ContentUnavailableView(
                    emptyTitle,
                    systemImage: "map",
                    description: Text("Parcels appear here once you connect.")
                )
            }
        }
        .toolbar {
            ToolbarItemGroup {
                Menu("Layers", systemImage: "square.3.layers.3d") {
                    Toggle("Show Objects", isOn: $drawsObjects)
                    Toggle("Overhead Image", isOn: $showOverhead)
                        .disabled(!hasOverheadImage)
                    Toggle(session.loggedInUser == nil ? "My Parcels (log in first)" : "My Parcels", isOn: $showMyParcels)
                }
                Button("Zoom to All Parcels", systemImage: "arrow.up.left.and.arrow.down.right") { fitParcels(world) }
                    .disabled(world.parcelBounds == nil)
                Button("Back to Start", systemImage: "location") {
                    session.moveCamera(to: WorldSession.startPosition)
                }
            }
        }
        .onReceive(session.worldChanges) { worldTick &+= 1 }
        .onReceive(session.avatarChanges) { worldTick &+= 1 }
        .onChange(of: drawsObjects, initial: true) { _, on in
            // Showing them means loading them; hiding them leaves loading to the 3D view.
            if on { session.setLoadsObjects(true) }
        }
        .navigationTitle("World Map")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// The overhead images are of the main world only, served by its website.
    private var hasOverheadImage: Bool {
        session.worldName.trimmingCharacters(in: .whitespaces).isEmpty && !tileHost.isEmpty
    }

    private var tileHost: String {
        let connected = session.connectedHost
        return connected.isEmpty ? session.host.trimmingCharacters(in: .whitespaces) : connected
    }

    /// Tiles to download for what is on screen: the sharpest level, and one two levels out
    /// to show while the sharp ones load.
    private func wantedTiles(centre: SIMD2<Double>, size: CGSize) -> [MapTile] {
        let visible = MapTransform(centre: centre, zoom: zoom, size: size).visibleWorldRect
        let z = MapTile.zoomLevel(pointsPerMetre: zoom)
        var result = MapTile.tiles(covering: visible, z: z)
        if z >= 2 { result += MapTile.tiles(covering: visible, z: z - 2) }
        return result
    }

    private var emptyTitle: String {
        session.state == .connected ? "Loading the world…" : "Not connected"
    }

    // MARK: - Gestures

    /// The middle of the map in world x and y, including any drag in progress.
    private var currentCentre: SIMD2<Double> {
        SIMD2(session.cameraPosition.x - dragOffset.width / zoom,
              session.cameraPosition.y + dragOffset.height / zoom)
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { dragOffset = $0.translation }
            .onEnded { _ in
                let centre = currentCentre
                dragOffset = .zero
                session.moveCamera(to: SIMD3(centre.x, centre.y, session.cameraPosition.z))
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomAtGestureStart ?? zoom
                zoomAtGestureStart = start
                zoom = (start * value.magnification).clamped(to: Self.zoomRange)
            }
            .onEnded { _ in zoomAtGestureStart = nil }
    }

    private func fitParcels(_ world: WorldState) {
        guard let bounds = world.parcelBounds else { return }
        let middle = (bounds.min + bounds.max) / 2
        let span = max(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y, 1)
        // Assume a map about 400 points across; close enough for a debug view.
        zoom = (400 / span).clamped(to: Self.zoomRange)
        session.moveCamera(to: SIMD3(middle.x, middle.y, session.cameraPosition.z))
    }

    // MARK: - Drawing

    /// Overhead image tiles, coarse levels first so sharper ones draw over them.
    private func drawTiles(map: MapTransform, in context: inout GraphicsContext) {
        let visible = map.visibleWorldRect
        let top = MapTile.zoomLevel(pointsPerMetre: zoom)
        for z in MapTile.zoomLevels where z <= top {
            for tile in MapTile.tiles(covering: visible, z: z) {
                guard let image = tiles.image(for: tile) else { continue }
                let r = tile.worldRect
                let topLeft = map.screen(SIMD2(r.minX, r.maxY))
                let side = r.width * zoom
                // A little overlap hides hairline seams between tiles.
                context.draw(image, in: CGRect(x: topLeft.x, y: topLeft.y, width: side, height: side).insetBy(dx: -0.5, dy: -0.5))
            }
        }
    }

    /// Parcel outlines. With `user`, parcels they own are neon green and parcels they may build
    /// on are a lighter green.
    private func drawParcels(_ world: WorldState, map: MapTransform, highlightingFor user: UserID?, in context: inout GraphicsContext) {
        let visible = map.visibleWorldRect
        var outlines = Path()
        var owned = Path()
        var buildable = Path()
        var selected = Path()
        for parcel in world.parcels.values {
            guard parcel.vertices.count == 4, map.intersects(parcel.vertices, visible) else { continue }
            var path = Path()
            path.addLines(parcel.vertices.map(map.screen))
            path.closeSubpath()
            if parcel.id == selectedParcel {
                selected.addPath(path)
                continue
            }
            switch user.map({ parcel.access(for: $0) }) ?? .visitor {
            case .owner: owned.addPath(path)
            case .build: buildable.addPath(path)
            case .visitor: outlines.addPath(path)
            }
        }
        context.fill(outlines, with: .color(.teal.opacity(0.12)))
        context.stroke(outlines, with: .color(.teal.opacity(0.7)), lineWidth: 1)
        context.fill(buildable, with: .color(Self.buildGreen.opacity(0.25)))
        context.stroke(buildable, with: .color(Self.buildGreen), lineWidth: 2)
        context.fill(owned, with: .color(Self.neonGreen.opacity(0.3)))
        context.stroke(owned, with: .color(Self.neonGreen), lineWidth: 2.5)
        context.fill(selected, with: .color(.yellow.opacity(0.3)))
        context.stroke(selected, with: .color(.yellow), lineWidth: 2)
    }

    private func drawObjects(_ world: WorldState, map: MapTransform, in context: inout GraphicsContext) {
        let visible = map.visibleWorldRect
        let radius = max(1.5, min(4, 0.5 * zoom))
        var dots: [Color: Path] = [:]
        for ob in world.objects.values {
            let p = SIMD2(ob.position.x, ob.position.y)
            guard visible.contains(CGPoint(x: p.x, y: p.y)) else { continue }
            let s = map.screen(p)
            dots[Self.colour(for: ob.type), default: Path()]
                .addEllipse(in: CGRect(x: s.x - radius, y: s.y - radius, width: radius * 2, height: radius * 2))
        }
        for (colour, path) in dots {
            context.fill(path, with: .color(colour))
        }
    }

    /// Everyone else here, as a dot with a name: bots yellow, people red. Our own avatar is the
    /// cross in the middle.
    private func drawAvatars(_ world: WorldState, map: MapTransform, in context: inout GraphicsContext) {
        let visible = map.visibleWorldRect.insetBy(dx: -20 / zoom, dy: -20 / zoom)
        for avatar in world.otherAvatars() {
            let p = SIMD2(avatar.position.x, avatar.position.y)
            guard visible.contains(CGPoint(x: p.x, y: p.y)) else { continue }
            let s = map.screen(p)
            let colour: Color = avatar.isChatBot ? .yellow : .red
            let dot = CGRect(x: s.x - 5, y: s.y - 5, width: 10, height: 10)
            context.fill(Path(ellipseIn: dot), with: .color(colour))
            context.stroke(Path(ellipseIn: dot), with: .color(.white), lineWidth: 1.5)
            let label = Text(avatar.displayName)
                .font(.caption2.bold())
                .foregroundStyle(.white)
            context.draw(label, at: CGPoint(x: s.x, y: s.y - 8), anchor: .bottom)
        }
    }

    /// The camera, and the square around it that objects are loaded for.
    private func drawCamera(map: MapTransform, showLoadArea: Bool, in context: inout GraphicsContext) {
        let c = map.screen(map.centre)
        if showLoadArea {
            let d = WorldSession.objectLoadDistance * zoom
            context.stroke(Path(CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2)),
                           with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
        }
        var cross = Path()
        cross.move(to: CGPoint(x: c.x - 8, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 8, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - 8)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 8))
        context.stroke(cross, with: .color(.white), lineWidth: 1.5)
    }

    static let neonGreen = Color(red: 0.22, green: 1, blue: 0.08)
    static let buildGreen = Color(red: 0.6, green: 0.9, blue: 0.6)

    private static func colour(for type: WorldObject.ObjectType) -> Color {
        switch type {
        case .voxelGroup: .orange
        case .spotlight: .yellow
        case .webView, .video: .purple
        case .hypercard, .text: .mint
        case .portal: .pink
        case .seat: .brown
        default: .white
        }
    }

    private func statusBadge(_ world: WorldState) -> some View {
        let x = Int(currentCentre.x.rounded()), y = Int(currentCentre.y.rounded())
        return VStack(alignment: .leading, spacing: 2) {
            if drawsObjects && session.loadsObjects {
                Text("\(world.parcels.count) parcels · \(world.objects.count) objects")
            } else {
                Text("\(world.parcels.count) parcels")
            }
            Text("x \(x)  y \(y)").monospacedDigit()
        }
        .font(.caption)
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }
}

/// Converts between world metres (x east, y north) and map points (y down).
struct MapTransform {
    let centre: SIMD2<Double>
    let zoom: Double
    let size: CGSize

    func screen(_ p: SIMD2<Double>) -> CGPoint {
        CGPoint(x: size.width / 2 + (p.x - centre.x) * zoom,
                y: size.height / 2 - (p.y - centre.y) * zoom)
    }

    func world(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2(centre.x + (p.x - size.width / 2) / zoom,
              centre.y - (p.y - size.height / 2) / zoom)
    }

    /// The part of the world on screen, in metres, with y up.
    var visibleWorldRect: CGRect {
        let w = size.width / zoom, h = size.height / zoom
        return CGRect(x: centre.x - w / 2, y: centre.y - h / 2, width: w, height: h)
    }

    func intersects(_ vertices: [SIMD2<Double>], _ rect: CGRect) -> Bool {
        let xs = vertices.map(\.x), ys = vertices.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return false }
        return rect.intersects(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
    }
}

/// Details of the tapped parcel.
private struct ParcelCard: View {
    let parcel: Parcel
    /// The logged-in user's access, if someone is logged in.
    let access: ParcelAccess?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(parcel.title.isEmpty ? "Parcel \(parcel.id)" : parcel.title).font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark.circle.fill", action: close)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
            Text("Parcel \(parcel.id.description) · owned by \(parcel.ownerName.isEmpty ? "nobody" : parcel.ownerName)")
                .font(.subheadline)
            switch access {
            case .owner?:
                Label("You own this parcel", systemImage: "checkmark.seal.fill")
                    .font(.footnote).foregroundStyle(WorldMapView.neonGreen)
            case .build?:
                Label("You can build here", systemImage: "hammer.fill")
                    .font(.footnote).foregroundStyle(WorldMapView.buildGreen)
            default:
                EmptyView()
            }
            let size = parcelSize
            Text("\(Int(size.x.rounded())) × \(Int(size.y.rounded())) m, height \(Int(parcel.zBounds.y - parcel.zBounds.x)) m")
                .font(.footnote).foregroundStyle(.secondary)
            if !parcel.description.isEmpty {
                Text(parcel.description).font(.footnote).lineLimit(3)
            }
        }
        .padding()
        .frame(maxWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var parcelSize: SIMD2<Double> {
        let xs = parcel.vertices.map(\.x), ys = parcel.vertices.map(\.y)
        return SIMD2((xs.max() ?? 0) - (xs.min() ?? 0), (ys.max() ?? 0) - (ys.min() ?? 0))
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
