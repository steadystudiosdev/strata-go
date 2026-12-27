import SwiftUI
import SubstrataProtocol
import SubstrataAssets
import SubstrataWorld

#if os(iOS)
import ARKit
import RealityKit
import SubstrataRender

/// The world in AR. On a table: the parcel you are on, or the streets or district around
/// it, as a round model on a slab of its own ground, with everyone in it moving live. At
/// life size: the world around you standing on the floor at 1:1. ARKit finds the table or
/// floor and keeps the model anchored there as you walk round it. Pinch to resize the model,
/// drag to turn it.
struct ARWorldView: View {
    @EnvironmentObject private var session: WorldSession
    let scene: ARWorldScene
    /// The buttons can't be seen but still work, for filming the screen.
    let filming: Bool
    /// Back to the 3D view.
    let close: () -> Void
    @AppStorage("arAreaKind") private var kindName = TabletopArea.Kind.parcel.rawValue
    @State private var zoomStart: Float?
    @State private var turnStart: Float?
    /// The note that life size needs room, shown for a while each time it is picked.
    @State private var showsSpaceNote = false

    /// Whether this device can track the world for AR.
    static var isSupported: Bool { ARWorldTrackingConfiguration.isSupported }

    private var kind: TabletopArea.Kind { TabletopArea.Kind(rawValue: kindName) ?? .parcel }

    var body: some View {
        // Over the camera, which the 3D view's RealityView shows while in AR.
        Color.clear
            .contentShape(Rectangle())
            .gesture(resize.simultaneously(with: turn))
            .overlay(alignment: .top) {
                VStack(spacing: 10) {
                    topBar.unseen(filming)
                    if showsSpaceNote { spaceNote.transition(.move(edge: .top).combined(with: .opacity)) }
                }
            }
            // Filming, only until the world stands on its surface.
            .overlay(alignment: .bottom) { if !filming || !scene.anchored { hint } }
            .onAppear {
                refresh(rebuild: true)
                scene.findSurface(lifeSize: kind.isLifeSize)
                if kind.isLifeSize { noteSpace() }
            }
            .onChange(of: kindName) {
                refresh(rebuild: true)
                scene.findSurface(lifeSize: kind.isLifeSize)
                if kind.isLifeSize { noteSpace() } else { withAnimation { showsSpaceNote = false } }
            }
            .onReceive(session.worldChanges) { refresh() }
            .onReceive(session.avatarChanges) { showAvatars() }
    }

    private var topBar: some View {
        HStack {
            Button {
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close AR")
            Spacer()
            Menu {
                Picker("Show", selection: $kindName) {
                    ForEach(TabletopArea.Kind.allCases) { kind in
                        Text(kind.name).tag(kind.rawValue)
                    }
                }
                Button {
                    scene.findSurface(lifeSize: kind.isLifeSize)
                } label: {
                    Label("Place Again", systemImage: "arrow.counterclockwise")
                }
            } label: {
                Label(kind.name, systemImage: kind.isLifeSize ? "figure.stand" : "square.3.layers.3d")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14).frame(height: 44)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// Life size stands the world round you at 1:1, so walls and furniture hide most of it.
    private var spaceNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text("Life size needs a large open space, like a park, a field or an empty hall. Indoors, walls and furniture hide most of the world.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation { showsSpaceNote = false }
            } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 28, height: 28)
            }
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .frame(maxWidth: 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
    }

    /// Shows the space note for a few seconds.
    private func noteSpace() {
        withAnimation(.snappy) { showsSpaceNote = true }
        Task {
            try? await Task.sleep(for: .seconds(8))
            withAnimation { showsSpaceNote = false }
        }
    }

    private var hint: some View {
        Text(hintText)
            .font(.callout)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, 32)
            .padding(.horizontal, 16)
    }

    private var hintText: String {
        if !scene.anchored {
            return kind.isLifeSize ? "Point the camera at the floor and move it slowly."
                                   : "Point the camera at a table and move it slowly."
        }
        if let area = scene.area {
            let what = area.parcel.map { "Parcel \($0)" } ?? "\(Int(area.radius * 2)) m across"
            return kind.isLifeSize ? "\(what). Drag to turn." : "\(what). Pinch to resize, drag to turn."
        }
        return "Waiting for the world…"
    }

    private var resize: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !kind.isLifeSize else { return }
                let start = zoomStart ?? scene.zoom
                zoomStart = start
                scene.setZoom(min(max(start * Float(value.magnification), 0.2), 20))
            }
            .onEnded { _ in zoomStart = nil }
    }

    private var turn: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let start = turnStart ?? scene.turn
                turnStart = start
                scene.setTurn(start + Float(value.translation.width) * 0.01)
            }
            .onEnded { _ in turnStart = nil }
    }

    /// The way to the world's sun when it has snow on the ground, which is lit from there.
    private static func snowSun(_ settings: WorldSettings?) -> SIMD3<Float>? {
        let mode = PrecipitationMode.currentCover
        guard let settings, mode == .always || (mode == .world && settings.snowCover) else { return nil }
        return SceneSpace.toScene(SkyLighting.sunDirection(theta: settings.sunTheta, phi: settings.sunPhi))
    }

    /// Builds the model again for the area round us when asked or when the connection changed,
    /// then brings the objects and avatars up to date.
    private func refresh(rebuild: Bool = false) {
        guard session.state == .connected, let handshake = session.handshake else { return }
        let loader = session.sharedResourceLoader()
        if rebuild || !scene.isBuilt(with: loader) {
            let area = TabletopArea.around(session.ownAvatarPosition, kind: kind, parcels: session.world.parcels)
            scene.build(area, loader: loader, urls: ObjectDependencies.Options(handshake: handshake),
                        terrain: session.worldSettings?.terrain, snowSun: Self.snowSun(session.worldSettings))
        }
        scene.update(objects: session.world.objects)
        showAvatars()
    }

    private func showAvatars() {
        var avatars = session.shownAvatars
        // At life size we stand where our avatar is: inside it, all would be dark.
        if kind.isLifeSize, let own = session.handshake?.clientAvatarUID { avatars[own] = nil }
        scene.showAvatars(avatars, animStates: session.world.avatarAnimStates,
                          gestures: session.world.avatarGestures, globalTime: session.currentGlobalTime)
    }
}

/// The RealityKit side of the AR view: an anchor on a table or the floor, holding the world
/// scaled and turned, standing on a slab of its ground.
@MainActor
@Observable
final class ARWorldScene {
    /// Where ARKit puts the model: the first table (or floor, at life size) it finds.
    @ObservationIgnored private(set) var anchor = ARWorldScene.makeAnchor(lifeSize: false)
    /// Goes up each time the anchor is replaced, for the view to swap it in.
    private(set) var anchorRevision = 0
    /// Whether the view is showing AR, and so sending this scene its frames.
    @ObservationIgnored var isActive = false
    /// Whether ARKit has found a surface for the anchor yet.
    private(set) var anchored = false
    /// Scaled and turned by the gestures.
    @ObservationIgnored private let table = Entity()
    /// The world, raised so its lowest ground stands on the table.
    @ObservationIgnored private let world = Entity()
    @ObservationIgnored private var renderer: WorldRenderer?
    @ObservationIgnored private var avatars: AvatarRenderer?
    @ObservationIgnored private var terrain: TerrainRenderer?
    @ObservationIgnored private var terrainLoader: ResourceLoader?
    /// The ground under the model, or a plain plinth in a world without terrain.
    @ObservationIgnored private var base: Entity?
    private(set) var area: TabletopArea?
    /// The pinch on top of the scale that fits the area on the table.
    private(set) var zoom: Float = 1
    private(set) var turn: Float = 0
    /// The height in the world that stands on the table, and the renderers' origin.
    @ObservationIgnored private var standingZ = 0.0
    @ObservationIgnored private var origin = SIMD3<Double>.zero
    /// True until the height to stand on is known, for a world with no terrain.
    @ObservationIgnored private var needsStandingZ = false
    @ObservationIgnored private var lastObjects: [UID: WorldObject] = [:]
    @ObservationIgnored private var updateTask: Task<Void, Never>?
    @ObservationIgnored private var lastUpdate: ContinuousClock.Instant?

    /// The height of the plinth under a world with no terrain, as a share of its radius.
    static let plinthShare = 0.04

    init() {
        anchor.addChild(table)
        table.addChild(world)
    }

    static func makeAnchor(lifeSize: Bool) -> AnchorEntity {
        // Any level surface: waiting for ARKit to call one a floor took too long.
        AnchorEntity(.plane(.horizontal, classification: .any,
                            minimumBounds: lifeSize ? SIMD2(0.4, 0.4) : SIMD2(0.15, 0.15)))
    }

    /// Looks for a surface again, for the model to stand on.
    func findSurface(lifeSize: Bool) {
        table.removeFromParent()
        anchor = Self.makeAnchor(lifeSize: lifeSize)
        anchor.addChild(table)
        anchored = false
        anchorRevision += 1
    }

    func isBuilt(with loader: ResourceLoader) -> Bool { renderer?.loader === loader }

    /// Starts the model of `area` afresh.
    func build(_ area: TabletopArea, loader: ResourceLoader, urls: ObjectDependencies.Options, terrain spec: WorldSettings.Terrain?,
               snowSun: SIMD3<Float>?) {
        // The ground's maps are kept when only the area changes: loading them again on every
        // switch took the phone's memory and time.
        let keepsGround = terrain?.spec == spec && terrainLoader === loader && terrain?.snowSun == snowSun
        removeAll(keepingGround: keepsGround)
        self.area = area
        // Until the ground has loaded, the area's middle at the world's zero stands on the table.
        standingZ = 0
        origin = SIMD3(area.centre.x, area.centre.y, 0)
        #if targetEnvironment(simulator)
        let lightmaps = false
        #else
        let lightmaps = true
        #endif
        let options = WorldRenderer.Options(drawDistance: area.radius, maxObjects: area.kind.isLifeSize ? 600 : 1000, urls: urls)
        let renderer = WorldRenderer(loader: loader, options: options, origin: origin, lightmaps: lightmaps)
        renderer.snowSun = snowSun
        world.addChild(renderer.root)
        self.renderer = renderer
        let avatars = AvatarRenderer(origin: origin, loader: loader, basisTextures: urls.basisTextures)
        world.addChild(avatars.root)
        self.avatars = avatars
        if let terrain, keepsGround {
            if terrain.groundMap != nil { groundLoaded(terrain) }
        } else if let spec, spec.sections.contains(where: { !$0.heightmapURL.isEmpty }) {
            let terrain = TerrainRenderer(spec: spec, loader: loader, origin: origin, imageBasedLight: nil)
            terrain.drawsLevels = false
            terrain.snowSun = snowSun
            terrain.onLoaded = { [weak self, weak terrain] in
                guard let self, let terrain, terrain === self.terrain else { return }
                self.groundLoaded(terrain)
            }
            self.terrain = terrain
            terrainLoader = loader
            terrain.load(focus: area.centre)
        } else {
            needsStandingZ = true
        }
        if !area.kind.isLifeSize { addPlinthIfNeeded() }
        zoom = 1
        turn = 0
        table.orientation = simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        applyScale()
        placeWorld()
    }

    /// The ground has loaded: stand its lowest point in the area on the table, on a slab of it.
    private func groundLoaded(_ terrain: TerrainRenderer) {
        guard let area, let map = terrain.groundMap else { return }
        let centre = area.centre
        let middle = Double(map.height(x: Float(centre.x), y: Float(centre.y)))
        if area.kind.isLifeSize {
            standingZ = middle
        } else {
            var low = middle
            for ring in 1...12 {
                let r = area.radius * Double(ring) / 12
                for k in 0..<32 {
                    let a = Double(k) / 32 * 2 * .pi
                    low = min(low, Double(map.height(x: Float(centre.x + cos(a) * r), y: Float(centre.y + sin(a) * r))))
                }
            }
            // A slab as thick as the plinth would be, under the lowest ground.
            standingZ = low - max(area.radius * Self.plinthShare, 0.5)
        }
        base?.removeFromParent()
        base = nil
        if let slab = terrain.patch(centre: centre, radius: area.radius,
                                    floor: area.kind.isLifeSize ? standingZ - 0.5 : standingZ, origin: origin) {
            world.addChild(slab)
            base = slab
        }
        placeWorld()
    }

    /// A plain round plinth for a world without terrain, while there is no ground slab.
    private func addPlinthIfNeeded() {
        guard terrain == nil, base == nil, let area else { return }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: UIColor(white: 0.35, alpha: 1))
        material.roughness = 0.9
        let height = Float(area.radius * Self.plinthShare)
        let plinth = ModelEntity(mesh: .generateCylinder(height: height, radius: Float(area.radius)), materials: [material])
        plinth.position = SIMD3(0, height / 2, 0)
        table.addChild(plinth)
        base = plinth
    }

    /// Raises the world so `standingZ` is at the anchor, or on the plinth.
    private func placeWorld() {
        let plinth = terrain == nil && area?.kind.isLifeSize == false ? (area?.radius ?? 0) * Self.plinthShare : 0
        world.position = SIMD3(0, Float(origin.z - standingZ + plinth), 0)
    }

    private func applyScale() {
        guard let area else { return }
        table.scale = SIMD3(repeating: Float(area.scale(toFit: TabletopArea.tableRadius)) * zoom)
    }

    func setZoom(_ value: Float) {
        zoom = value
        applyScale()
    }

    func setTurn(_ value: Float) {
        turn = value
        table.orientation = simd_quatf(angle: value, axis: SIMD3(0, 1, 0))
    }

    /// Shows the objects in the area, at most twice a second.
    func update(objects: [UID: WorldObject]) {
        lastObjects = objects
        guard updateTask == nil else { return }
        let clock = ContinuousClock()
        let wait = lastUpdate.map { max(.zero, .milliseconds(500) - (clock.now - $0)) } ?? .zero
        updateTask = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, !Task.isCancelled else { return }
            self.updateTask = nil
            self.lastUpdate = clock.now
            self.updateRenderer()
        }
    }

    private func updateRenderer() {
        guard let renderer, let area else { return }
        if needsStandingZ {
            // No terrain: the lowest object in the area stands on the plinth.
            let lows = lastObjects.values.filter { area.contains(SIMD2($0.position.x, $0.position.y)) }.map(\.position.z)
            if let low = lows.min() {
                standingZ = low
                needsStandingZ = false
                placeWorld()
            }
        }
        let focus = SIMD3(area.centre.x, area.centre.y, standingZ)
        // A model on a table seen from half a metre is like the world seen from half a metre
        // over the scale, so far objects needn't have their finest detail.
        let scale = Double(table.scale.x)
        let eye = area.kind.isLifeSize || scale <= 0 ? focus : focus + SIMD3(0, 0, 0.5 / scale)
        renderer.update(objects: lastObjects, focus: focus, camera: eye)
    }

    func showAvatars(_ list: [UID: Avatar], animStates: [UID: UInt32], gestures: [UID: AvatarGesture], globalTime: Double?) {
        avatars?.update(list, animStates: animStates, gestures: gestures, globalTime: globalTime)
    }

    func frame(_ delta: TimeInterval, globalTime: Double) {
        if anchor.isAnchored != anchored { anchored = anchor.isAnchored }
        avatars?.animate(deltaTime: delta)
        renderer?.animate(globalTime: globalTime)
    }

    func removeAll(keepingGround: Bool = false) {
        updateTask?.cancel()
        updateTask = nil
        renderer?.removeAll()
        renderer?.root.removeFromParent()
        renderer = nil
        avatars?.removeAll()
        avatars?.root.removeFromParent()
        avatars = nil
        if !keepingGround {
            terrain?.removeAll()
            terrain = nil
            terrainLoader = nil
        }
        base?.removeFromParent()
        base = nil
        needsStandingZ = false
        area = nil
    }
}
#endif
