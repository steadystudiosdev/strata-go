import SwiftUI
import SubstrataProtocol
import SubstrataAssets
import SubstrataWorld

#if os(iOS)
import AVFoundation
import RealityKit
import SubstrataRender

/// The world in 3D around the map centre, drawn with RealityKit. Drag to orbit, pinch to zoom.
/// Meshes and voxels with their materials' colours and colour textures.
struct World3DView: View {
    /// Full screen and walking, the app's main mode, rather than a page of the menu: a loading
    /// screen first, then straight into walking, with no title bar.
    var playMode = false
    /// Play mode behind the launch and login screens: the world loads, but walking waits
    /// until this goes false, and the loading screen and controls stay hidden meanwhile.
    var waitsForLogin = false
    /// Leaves play mode for the menu.
    var openMenu: (() -> Void)?
    /// Hears how loading is going, for the launch screen (play mode only).
    var reportLoading: ((LoadingProgress) -> Void)?
    @EnvironmentObject private var session: WorldSession
    @State private var scene = World3DScene()
    /// The loading screen's progress, while it shows (play mode only).
    @State private var loadingProgress: LoadingProgress?
    @State private var canSkipLoading = false
    @State private var skipsLoading = false
    /// `waitsForLogin`, where the loading task can see it change.
    @State private var held = false
    /// This view loaded behind the login screen: once logged in we go straight in, with no
    /// loading screen, whatever has loaded by then.
    @State private var loadedBehindLogin = false
    /// The benchmark launch mode has gone to `-SubstrataBenchParcel`.
    @State private var benchmarkAtParcel = false
    /// The settings window, from the button at the top left (play mode).
    @State private var showsSettings = false
    /// The controls, faded out after a while without a touch (play mode); a tap brings them back.
    @State private var controlsHidden = false
    /// The AI avatar we're talking to, with its conversation open.
    @State private var talkingTo: UID?
    /// The chat drawer, pulled out from the right edge (play mode).
    @State private var showsChat = false
    /// The on-screen keyboard, which the view ignores but the chat panels keep above.
    @StateObject private var keyboard = KeyboardHeight()
    /// Photo mode: everything hidden but the shutter, and the photo taken.
    @State private var photoMode = false
    @State private var capturing = false
    @State private var takenPhoto: TakenPhoto?
    /// Filming: the buttons can't be seen but still work, and nobody has a name tag, for a
    /// clean screen recording. On throughout when a `FilmScript` plays. Not remembered, so the app never starts with no buttons in sight.
    @State private var filming = FilmRunner.shared != nil
    /// Faded out and taking no touches. While filming the buttons stay in reach even when idle,
    /// so the first tap after a pause does what it should.
    private var hidesControls: Bool { (controlsHidden && !filming) || photoMode }
    @State private var dragStart: (yaw: Float, pitch: Float)?
    @State private var zoomStart: Float?
    @State private var showsFailures = false
    @State private var showsLighting = false
    /// The stats overlay, off unless asked for from the settings button.
    @AppStorage("showsDiagnostics") private var showsDiagnostics = false
    /// Walking our avatar with the on-screen controls, the camera following behind.
    @State private var walking = false
    /// AR was asked for with the camera turned off for the app.
    @State private var cameraOff = false
    /// The ARKit session AR runs, started and stopped by us (`startAR`, `closeAR`).
    @State private var arTracking: SpatialTrackingSession?
    /// AR's session is starting, so a second tap doesn't start another.
    @State private var startingAR = false
    /// A tapped object's link, waiting for a yes before it opens.
    @State private var linkToOpen: URL?
    /// A tapped `sub://` link to another server, waiting for a yes before we leave this one.
    @State private var serverToVisit: SubURL?
    /// The server and world picker, from Settings.
    @State private var showsServerPicker = false
    /// A tapped vehicle, waiting for a choice to ride it (desktop shows "Press E to enter").
    @State private var rideOffer: RideOffer?
    /// A short note on what a tap did.
    @State private var useNote: String?
    @State private var viewSize: CGSize = .zero
    /// The world in AR, over the whole screen.
    /// The world in AR, through the camera, in this same RealityView: switching the view's
    /// camera rather than making and tearing down a second view, which left ARKit sessions
    /// running, camera views dark and the 3D view black.
    @State private var arMode = false
    @State private var arScene = ARWorldScene()

    var body: some View {
        Group {
            if session.state != .connected && !session.switchingWorlds && playMode {
                ContentUnavailableView {
                    Label(session.state == .connecting ? "Reconnecting…" : "Connection lost", systemImage: "wifi.exclamationmark")
                } description: {
                    if case .failed = session.state { Text("The connection to the server dropped.") }
                } actions: {
                    Button("Reconnect") { session.connect() }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.state.isActive)
                    // A server that's down, or one picked by mistake: pick another.
                    Button("Server and World") { showsServerPicker = true }
                    if let openMenu { Button("Menu", action: openMenu) }
                }
            } else if session.state != .connected && !session.switchingWorlds {
                ContentUnavailableView("Not connected", systemImage: "cube",
                                       description: Text("Connect to a server to see the world in 3D."))
            } else if !session.loadsObjects {
                ContentUnavailableView {
                    Label("Objects are off", systemImage: "cube")
                } description: {
                    Text("Turn on objects to see them in 3D.")
                } actions: {
                    Button("Show Objects") { session.setLoadsObjects(true) }
                }
            } else {
                realityView
            }
        }
        .sheet(isPresented: $showsServerPicker) {
            // The picker asks before leaving for another server, so this goes straight there.
            ServerPicker(go: go(to:))
        }
        .toolbar(arMode || playMode ? .hidden : .automatic, for: .navigationBar, .tabBar)
        .statusBarHidden(arMode || (playMode && !waitsForLogin))
        .persistentSystemOverlays(playMode && !waitsForLogin ? .hidden : .automatic)
        // A thumb on the move stick near the screen's edge shouldn't start a system swipe,
        // which takes the touch away from the stick.
        .defersSystemGestures(on: walking && !waitsForLogin ? .all : [])
        .onAppear {
            // Play mode always shows the world, so objects are on.
            if playMode && !session.loadsObjects { session.setLoadsObjects(true) }
        }
        .onChange(of: waitsForLogin, initial: true) { _, waits in
            held = waits
            if waits { loadedBehindLogin = true }
            // The login screen may sit for a while: let the phone lock there as usual.
            if BenchmarkConfig.current == nil { UIApplication.shared.isIdleTimerDisabled = !waits }
        }
        .navigationTitle("3D View")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Uses what was tapped at `point`: opens its link once agreed, or runs its script.
    private func tapped(_ point: CGPoint) {
        guard let uid = scene.object(at: point, in: viewSize) else { return }
        switch session.use(uid) {
        case .openLink(let url): linkToOpen = url
        case .visit(let link): visit(link)
        case .unsafeLink: note("This link might not be safe, so it won't be opened.")
        case .ride: offerRide(uid)
        case .runScript:
            Haptics.tap()
            note("Used")
        case .nothing: break
        }
    }

    /// Asks whether to ride a tapped vehicle, rather than getting straight on: a tap meant to
    /// look or walk shouldn't seat us.
    private func offerRide(_ uid: UID) {
        guard scene.riding == nil else { return }
        switch session.seatFree(in: uid) {
        case let .aboard(seat, script):
            Haptics.tap()
            rideOffer = RideOffer(uid: uid, kind: script.kind, drives: seat == 0, hovers: script.hovers)
            scene.prepareToRide(uid)
        case .full: note("This vehicle is full.")
        case .notDynamic: note("This vehicle can't be driven: its owner needs to tick Dynamic.")
        case .notAVehicle: break
        }
    }

    /// Gets on a vehicle, walking first if we weren't.
    private func board(_ uid: UID) {
        guard scene.riding == nil, let ob = session.world.objects[uid] else { return }
        switch session.board(uid) {
        case let .aboard(seat, script):
            Haptics.thump()
            if !walking { startWalking() }
            scene.board(ob, seat: seat, script: script)

        case .full: note("This vehicle is full.")
        case .notDynamic: note("This vehicle can't be driven: its owner needs to tick Dynamic.")
        case .notAVehicle: break
        }
    }

    private func leaveVehicle() {
        Haptics.thump()
        scene.leaveVehicle()
        session.leaveVehicle()
    }

    /// Brings a vehicle to us, as desktop's summon buttons.
    private func summon(_ vehicle: SummonedVehicle) {
        switch scene.summon(vehicle, session: session) {
        case .created: note("Summoning a \(vehicle.name.lowercased())…")
        case .moved: note("Your \(vehicle.name.lowercased()) is here.")
        case .notLoggedIn: note("Log in to summon vehicles.")
        }
    }

    /// Follows a `sub://` link: moves us there in this world, or connects to the other one.
    private func visit(_ link: String) {
        guard let url = SubURL(link) else {
            note("This link couldn't be read.")
            return
        }
        // Anyone can put a link on an object, so leaving for another server is asked first,
        // as web links are: that server sees us arrive and may ask us to log in.
        if session.isOtherServer(url) {
            serverToVisit = url
            return
        }
        go(to: url)
    }

    private func go(to url: SubURL) {
        switch session.visit(url) {
        case let .here(eye, heading):
            Haptics.success()
            scene.teleport(to: walking ? eye : nil, heading: heading)
            note("Teleported")
        case let .elsewhere(name):
            if walking {
                scene.stopWalking()
                walking = false
            }
            note("Going to \(name)…")
        case let .noSuchParcel(n):
            note("Parcel \(n) isn't loaded yet.")
        }
    }

    /// Turns to face an AI avatar, which it takes as attention and greets us, and opens the
    /// conversation.
    private func talk(to bot: Avatar) {
        Haptics.tap()
        scene.face(bot.position)
        withAnimation(.snappy) { talkingTo = bot.uid }
    }

    /// Teleports, from the mini-map, to a point on the ground.
    private func teleport(to point: SIMD2<Double>) {
        guard walking, scene.riding == nil else { return }
        Haptics.success()
        scene.teleport(toGround: point)
        if let parcel = session.world.parcels.values.first(where: { $0.vertices.count >= 3 && $0.contains(point) }) {
            note(parcel.title.isEmpty ? "Parcel \(parcel.id.value)" : parcel.title)
        } else {
            note("Teleported")
        }
    }

    private func enterPhotoMode() {
        withAnimation(.snappy) {
            showsChat = false
            talkingTo = nil
            showsSettings = false
            photoMode = true
        }
    }

    /// Hides the shutter for a moment, and snaps the world.
    private func takePhoto() {
        guard !capturing else { return }
        let pose = scene.cameraPose()
        capturing = true
        Haptics.thump()
        Task {
            // Let the shutter's own overlay go before the snapshot.
            try? await Task.sleep(for: .milliseconds(80))
            let image = await PhotoCapture.snapshot()
            capturing = false
            guard let image else {
                note("Couldn't take the photo.")
                return
            }
            takenPhoto = TakenPhoto(image: image, cameraPosition: pose?.position ?? session.ownAvatarPosition,
                                    cameraAngles: pose?.angles ?? .zero)
        }
    }

    private func setChat(_ open: Bool) {
        Haptics.tap()
        withAnimation(.snappy) { showsChat = open }
    }

    private func note(_ text: String, for seconds: Double = 2.5) {
        // Nothing pops up over a scripted shot.
        guard FilmRunner.shared == nil else { return }
        withAnimation { useNote = text }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            withAnimation { if useNote == text { useNote = nil } }
        }
    }

    /// Hides the buttons for filming, or brings them back.
    private func setFilming(_ on: Bool) {
        filming = on
        scene.showsNames = !on
        guard on else { return }
        withAnimation(.snappy) { showsSettings = false }
        note("Buttons hidden, but they still work. Tap the top left corner for Settings.", for: 5)
    }

    /// Hands this view to the film script, if the app was launched with one.
    private func attachFilm() {
        guard let film = FilmRunner.shared else { return }
        scene.showsNames = false
        film.attach(.init(scene: scene, session: session,
                          isReady: { walking && !held && loadingProgress == nil && session.state == .connected },
                          go: { go(to: $0) }, board: { board($0) }, leave: { leaveVehicle() }))
    }

    private func startWalking() {
        scene.startWalking(at: session.ownAvatarPosition)
        walking = true
    }

    private func stopWalking() {
        if scene.riding != nil { leaveVehicle() }
        scene.stopWalking()
        session.stopWalking()
        walking = false
    }

    /// Opens AR: the 3D world lets go of its objects (AR loads its own), and the view's camera
    /// turns to the device's.
    private func openAR() {
        // Without the camera, AR is a black screen: ask first, and say so if it's off.
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startAR()
        case .notDetermined:
            Task {
                if await AVCaptureDevice.requestAccess(for: .video) { startAR() } else { cameraOff = true }
            }
        default:
            cameraOff = true
        }
    }

    private func startAR() {
        guard !startingAR else { return }
        startingAR = true
        if walking { stopWalking() }
        scene.unload()
        Task {
            // Say exactly what ARKit should run before the view's camera turns to the device's:
            // plane finding only. Left to itself, RealityKit also runs scene understanding
            // (the LiDAR mesh, for occlusion and shadows) on phones that have it, which AR here
            // doesn't use and which keeps far more of the camera system busy.
            let session = arTracking ?? SpatialTrackingSession()
            arTracking = session
            let configuration = SpatialTrackingSession.Configuration(tracking: [.plane], sceneUnderstanding: [])
            let missing = await session.run(configuration)
            if let missing { BenchmarkLog.note("AR tracking unavailable: \(missing)") }
            startingAR = false
            arMode = true
        }
    }

    private func closeAR() {
        arScene.removeAll()
        arMode = false
        refresh()
        // Stop ARKit ourselves, so its session is paused rather than dropped while running
        // ("ARSession is being deallocated without being paused"), which leaves the camera
        // system holding on to it.
        if let session = arTracking {
            Task { await session.stop() }
        }
    }

    private var realityView: some View {
        // Read here, so that switching to or from AR, or a new anchor, updates the content.
        let ar = arMode
        let anchorRevision = arScene.anchorRevision
        let base = RealityView { content in
            content.camera = .virtual
            // An experiment to measure: `-SubstrataEffectsOff aa,hdr,blur,grain,dof` turns off
            // RealityKit's per-pixel extras by name. On a hot phone the frame rate follows
            // the pixels drawn, and none of shadows, sky light, far city or object count
            // accounted for it, so what is done to every pixel afterwards is the next suspect.
            if let off = UserDefaults.standard.string(forKey: "SubstrataEffectsOff"), !off.isEmpty {
                let names = Set(off.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
                if names.contains("aa") { content.renderingEffects.antialiasing = .none }
                if names.contains("hdr") { content.renderingEffects.dynamicRange = .standard }
                if names.contains("blur") { content.renderingEffects.motionBlur = .disabled }
                if names.contains("grain") { content.renderingEffects.cameraGrain = .disabled }
                if names.contains("dof") { content.renderingEffects.depthOfField = .disabled }
                BenchmarkLog.note("rendering effects off: \(names.sorted().joined(separator: ","))")
            }
            arScene.isActive = false
            // Coming back to the view (after switching worlds, say), the scene may still hang
            // off the last view's content, where nothing draws it.
            scene.root.removeFromParent()
            content.add(scene.root)
            // RealityView sends scene updates on the main thread.
            scene.frameSubscription = content.subscribe(to: SceneEvents.Update.self) { [scene, arScene, session] event in
                let delta = event.deltaTime
                MainActor.assumeIsolated {
                    if arScene.isActive {
                        arScene.frame(delta, globalTime: session.currentGlobalTime)
                        return
                    }
                    scene.countFrame(delta)
                    if scene.spins {
                        scene.yaw += Float(delta) * 0.08
                        scene.placeCamera()
                    }
                    scene.animateAvatars(delta)
                    // Moving objects first, so whoever stands on one (the monorail) moves with it.
                    scene.animate(globalTime: session.currentGlobalTime)
                    scene.stepWalk(delta, session: session)
                    scene.animateVehicles(session: session)
                    scene.stepPrecipitation(delta)
                    scene.stepTrees()
                }
            }
        } update: { content in
            _ = anchorRevision
            let wanted: Entity = ar ? arScene.anchor : scene.root
            for entity in Array(content.entities) where entity !== wanted { content.remove(entity) }
            if !content.entities.contains(where: { $0 === wanted }) { content.add(wanted) }
            if arScene.isActive != ar {
                arScene.isActive = ar
                content.camera = ar ? .spatialTracking : .virtual
            }
        }
        // AR draws the camera's picture too, and stays sharp.
        .modifier(RenderScaleModifier(scale: ar ? 1 : scene.renderScale, active: RenderScale.mode != .off))
        .gesture(orbit.simultaneously(with: zoom), including: ar ? .subviews : .all)
        // Tap an object to use it, as desktop's E key or a click.
        .simultaneousGesture(SpatialTapGesture().onEnded { if !arMode { tapped($0.location) } })
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            viewSize = $0
            measureInsets()
        }
        // Turning the phone round from one landscape to the other keeps the size, but moves
        // the island to the other side. The scene's orientation settles after the turn.
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                measureInsets()
            }
        }
        // Walking, the left half of the screen is the stick and the right half looks around.
        // Under every other control, so they still take their touches.
        .overlay {
            if walking && !arMode {
                GeometryReader { geometry in
                    MoveArea(scene: scene, onTap: tapped, showsRing: !filming)
                        .frame(width: geometry.size.width / 2, height: geometry.size.height)
                }
                .ignoresSafeArea()
            }
        }
        .alert("Camera is off", isPresented: $cameraOff) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("AR shows the world over the camera. Turn on Camera for \(AppName.display) in Settings to use it.")
        }
        .confirmationDialog("Open this link?", isPresented: Binding(get: { linkToOpen != nil }, set: { if !$0 { linkToOpen = nil } }),
                            titleVisibility: .visible, presenting: linkToOpen) { url in
            Button("Open \(url.host() ?? "Link")") { UIApplication.shared.open(url) }
        } message: { url in
            Text(url.absoluteString)
        }
        .confirmationDialog("Leave for another server?",
                            isPresented: Binding(get: { serverToVisit != nil }, set: { if !$0 { serverToVisit = nil } }),
                            titleVisibility: .visible, presenting: serverToVisit) { url in
            Button("Go to \(url.host)") { go(to: url) }
        } message: { url in
            Text("This link goes to \(url.host), a different Substrata server. Only log in there if you trust it.")
        }
        .confirmationDialog(rideOffer.map { "Ride this \($0.name)?" } ?? "Ride?",
                            isPresented: Binding(get: { rideOffer != nil }, set: { if !$0 { rideOffer = nil } }),
                            titleVisibility: .visible, presenting: rideOffer) { offer in
            Button(offer.button) { board(offer.uid) }
        } message: { offer in
            Text(offer.drives ? "You'll be in control. Tap Get Off to leave." : "Someone is driving, so you'll ride along.")
        }
        // In parts, which the type checker can manage.
        return lowerControls(upperControls(base))
        .task(id: playMode) {
            guard playMode else { return }
            await load()
            await hideIdleControls()
        }
        // Any touch counts as use, alongside whatever the touch does.
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in controlsUsed() }, including: playMode ? .all : .subviews)
        .onAppear {
            // Nobody touches the screen while orbiting or watching the world, and a device
            // benchmark runs for minutes on its own; don't let the phone lock meanwhile.
            UIApplication.shared.isIdleTimerDisabled = !waitsForLogin || BenchmarkConfig.current != nil
            refresh()
            if playMode { attachFilm() }
            Task { await RenderScale.logDrawable() }
            if let config = BenchmarkConfig.current, scene.benchmark == nil {
                scene.benchmark = BenchmarkRunner(config: config, scene: scene, host: session.connectedHost,
                                                  loadDistance: session.loadDistance,
                                                  objectsLoaded: { [session] in session.world.objects.count },
                                                  lodChunks: { [session] in session.world.lodChunks.count },
                                                  position: { [session] in session.ownAvatarPosition })
                scene.benchmark?.start()
            }
            // The parcels may have come before this view was listening.
            moveBenchmarkToParcel()
            if BenchmarkConfig.current?.parcel != nil {
                // Whatever happens, don't hold the objects back for long.
                Task {
                    try? await Task.sleep(for: .seconds(15))
                    if !benchmarkAtParcel, let n = BenchmarkConfig.current?.parcel {
                        // Measure from the spawn point, and say so.
                        benchmarkAtParcel = true
                        BenchmarkLog.note("no parcel \(n) among \(session.world.parcels.count) after 15 s; staying at the spawn point")
                    }
                    session.releaseObjectQueries()
                }
            }
        }
        .onReceive(session.worldChanges) {
            if !arMode { refresh() }
            moveBenchmarkToParcel()
        }
        .onChange(of: session.cameraPosition) { if !arMode { refresh() } }
        .onReceive(session.avatarChanges) { if !arMode { scene.showAvatars(session.shownAvatars, animStates: session.world.avatarAnimStates,
                              gestures: session.world.avatarGestures, globalTime: session.currentGlobalTime,
                              own: session.handshake?.clientAvatarUID) } }
        .onChange(of: session.worldSettings) { if !arMode { refresh() } }
        // What people say shows over their heads.
        .onChange(of: session.chat.last?.id) {
            guard let line = session.chat.last, case .message = line.kind, let uid = line.senderUID else { return }
            scene.say(line.text, by: uid)
        }
        .onDisappear {
            if arMode { closeAR() }
            if walking { stopWalking() }
            scene.stopStats()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .ignoresSafeArea(edges: playMode ? .all : .bottom)
    }

    /// The bot panel, notes, stats, settings and walking buttons over the world.
    private func upperControls(_ base: some View) -> some View {
        base
        // Typing in chat, a tap or a swipe down anywhere on the world puts the keyboard
        // away without sending; the world takes the touch only once the keyboard is gone.
        .overlay { Group {
            if keyboard.height > 0 {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismissKeyboard() }
                    .gesture(DragGesture(minimumDistance: 10).onEnded { _ in dismissKeyboard() })
                    .ignoresSafeArea()
            }
        } }
        .overlay(alignment: .topTrailing) { Group {
            if !arMode, walking, let uid = talkingTo, let bot = session.world.avatars[uid] {
                BotChatPanel(bot: bot) { withAnimation(.snappy) { talkingTo = nil } }
                    .padding()
                    // Above the keyboard, shorter if need be, so what's typed stays in view.
                    .padding(.bottom, max(0, keyboard.height - controlInsets.bottom))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }.padding(controlInsets) }
        .overlay(alignment: .top) { Group { if !arMode {
            if walking, talkingTo == nil, !photoMode, !filming, let bot = session.nearbyBot, useNote == nil {
                Button {
                    talk(to: bot)
                } label: {
                    Label("Talk to \(bot.name.isEmpty ? "AI avatar" : bot.name) \(Avatar.botMark)", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.top, 12)
                .transition(.opacity)
            }
            if !filming, let status = scene.rideStatus, scene.riding != nil, useNote == nil {
                Text(status)
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 12)
            }
            if let useNote {
                Text(useNote)
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 12)
                    .transition(.opacity)
            }
        } }.padding(controlInsets) }
        .overlay(alignment: .bottomLeading) { Group { if showsDiagnostics && !arMode { statsOverlay } }.padding(controlInsets) }
        .overlay(alignment: .topTrailing) { Group { if !arMode { lightingLayer } }.padding(controlInsets) }
        .overlay(alignment: .bottomTrailing) { Group { if !arMode {
            if walking {
                ActionButtons(scene: scene, stopWalking: stopWalking, leaveVehicle: leaveVehicle, summon: summon,
                              showsMenuItems: !playMode,
                              flyShift: playMode && islandOnTrailing ? Self.flyShift : 0)
                    .padding(.trailing, playMode ? Self.cornerGap.jump : 20)
                    .padding(.bottom, playMode ? Self.cornerGap.jump : 24)
                    // Out of the way of a conversation with an AI avatar.
                    .idleHidden(hidesControls || talkingTo != nil)
                    .unseen(filming)
            } else {
                HStack(spacing: 8) {
                    GestureButton()
                    Button {
                        startWalking()
                    } label: {
                        Label("Walk", systemImage: "figure.walk")
                    }
                    .buttonStyle(.borderedProminent)
                    .labelStyle(.titleAndIcon)
                    .font(.callout)
                }
                .padding(playMode ? Self.cornerGap.jump : 16)
                .unseen(filming)
            }
        } }.padding(playMode ? cornerInsets : controlInsets) }
        .overlay(alignment: .leading) { Group { if !arMode {
            // Play mode has the camera switch in the action menu.
            if walking && !playMode {
                MoveControls(scene: scene)
                    .padding(.leading, 24)
                    .padding(.bottom, 60)
                    .idleHidden(hidesControls)
            }
        } }.padding(controlInsets) }
        .overlay(alignment: .topLeading) { Group {
            if playMode && !arMode {
                if showsSettings {
                    SettingsWindow(showsDiagnostics: $showsDiagnostics,
                                   hidesButtons: Binding(get: { filming }, set: { setFilming($0) }),
                                   canOpenAR: ARWorldView.isSupported,
                                   close: { withAnimation(.snappy) { showsSettings = false } },
                                   openTuning: { showsSettings = false; withAnimation(.snappy) { showsLighting = true } },
                                   openAR: { showsSettings = false; openAR() },
                                   openServerPicker: { showsSettings = false; showsServerPicker = true },
                                   openMenu: openMenu)
                        .padding()
                        // The window is tall: clear of the Dynamic Island.
                        .padding(EdgeInsets(top: 0, leading: windowInsets.leading, bottom: windowInsets.bottom,
                                            trailing: windowInsets.trailing))
                        .transition(.scale(scale: 0.9, anchor: .topLeading).combined(with: .opacity))
                } else {
                    // Settings, with the chat button under it.
                    VStack(alignment: .leading, spacing: 10) {
                        RoundButton(systemImage: "gearshape", label: "Settings", size: 44) {
                            withAnimation(.snappy) { showsSettings = true }
                        }
                        if !showsChat && talkingTo == nil && loadingProgress == nil {
                            ChatDrawerTab(compact: true) { setChat(true) }
                        }
                    }
                    .padding(Self.cornerGap.settings)
                    .idleHidden(hidesControls)
                    .unseen(filming)
                }
            }
        }.padding(cornerInsets) }
    }

    /// Settings, mini-map, action menu, chat drawer, photo mode and AR over the world.
    private func lowerControls(_ base: some View) -> some View {
        base
        .overlay(alignment: .topTrailing) { Group {
            // Out of the way of chat, Settings and Tuning (which opens in this corner).
            if playMode && !arMode && !showsChat && talkingTo == nil && loadingProgress == nil
                && !showsSettings && !showsLighting {
                if walking {
                    MiniMap(teleport: teleport(to:))
                        .padding(Self.cornerGap.miniMap)
                        .idleHidden(hidesControls)
                        .unseen(filming)
                }
            }
        }.padding(cornerInsets) }
        .overlay(alignment: .bottom) { Group {
            if playMode && walking && !arMode && !showsChat {
                RadialMenu(firstPerson: scene.firstPerson, canOpenAR: ARWorldView.isSupported, filming: filming,
                           camera: { scene.setFirstPerson(!scene.firstPerson) },
                           orbit: stopWalking,
                           summon: summon,
                           openAR: openAR,
                           photo: enterPhotoMode)
                    .padding(.bottom, 12)
                    .idleHidden(hidesControls)
            }
        }.padding(controlInsets) }
        .overlay(alignment: .trailing) { Group {
            if showsChat && !arMode {
                ChatDrawer { setChat(false) }
                    // The box to type in stays above the keyboard.
                    .padding(.bottom, max(0, keyboard.height - controlInsets.bottom))
                    .transition(.move(edge: .trailing))
            }
        }.padding(controlInsets) }
        .overlay { Group {
            if photoMode && !capturing {
                PhotoModeControls(selfie: scene.selfie,
                                  toggleSelfie: { scene.setSelfie(!scene.selfie) },
                                  close: {
                                      scene.setSelfie(false)
                                      withAnimation { photoMode = false }
                                  },
                                  shoot: takePhoto)
                    .transition(.opacity)
            }
        }.padding(controlInsets) }
        .sheet(item: $takenPhoto) { photo in
            PhotoReview(photo: photo)
        }
        .overlay { Group {
            if arMode {
                ARWorldView(scene: arScene, filming: filming, close: closeAR)
            }
        }.padding(controlInsets) }
        .overlay {
            if let loadingProgress, !waitsForLogin, !loadedBehindLogin {
                // The same pictures and tips as at launch, so logging in before the world
                // has loaded carries on the launch screen rather than showing the world half-made.
                PreloadScreen(progress: loadingProgress, canSkip: canSkipLoading) { skipsLoading = true }
                    .transition(.opacity)
            }
        }
    }

    /// Shows the loading screen (pictures of the world and tips) until the models and
    /// textures around us have loaded; then starts walking.
    private func load() async {
        guard loadingProgress == nil, !walking else { return }
        let start = Date.now
        var lastBusy = start
        skipsLoading = false
        canSkipLoading = false
        scene.spins = true
        loadingProgress = LoadingProgress(connected: false, objectsReceived: false, objects: 0, shown: 0,
                                          loading: 0, quietFor: 0, elapsed: 0)
        while !Task.isCancelled && !skipsLoading {
            // Behind the launch and login screens, stand on our feet from the start, while
            // the world loads round us: the orbiting view is never seen on the way in.
            if loadedBehindLogin && !walking && !arMode && session.state == .connected {
                scene.spins = false
                startWalking()
            }
            let stats = scene.stats
            let busy = stats.loading + stats.texturesLoading
            if busy > 0 || !session.allObjectsReceived || session.state != .connected { lastBusy = .now }
            let elapsed = Date.now.timeIntervalSince(start)
            let progress = LoadingProgress(connected: session.state == .connected,
                                           objectsReceived: session.allObjectsReceived,
                                           objects: session.world.objects.count,
                                           shown: stats.entities, loading: busy,
                                           quietFor: Date.now.timeIntervalSince(lastBusy), elapsed: elapsed)
            if progress != loadingProgress {
                loadingProgress = progress
                reportLoading?(progress)
            }
            if elapsed > 8 && !canSkipLoading { canSkipLoading = true }
            if progress.isReady { break }
            // Logged in before the world finished loading: in we go, and it carries on loading
            // around us.
            if loadedBehindLogin && !held && session.state == .connected { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        scene.spins = false
        guard !Task.isCancelled else {
            loadingProgress = nil
            return
        }
        // Loaded before logging in: start walking now, behind the login screen, so that
        // logging in lands straight on our avatar, with no orbiting view or loading screen
        // in between.
        if session.state == .connected && !walking && !arMode { startWalking() }
        if held {
            loadingProgress = nil
        } else {
            withAnimation(.easeOut(duration: 0.6)) { loadingProgress = nil }
        }
    }

    /// The window's safe area (the Dynamic Island or notch, rounded corners and home bar), as
    /// the 3D view and everything over it ignore it to fill the screen.
    @State private var windowInsets = EdgeInsets()
    /// Whether the Dynamic Island (or notch) is on the right, the phone's top turned that way.
    @State private var islandOnTrailing = false
    /// Where the controls keep clear of: the safe area wherever the view ignores it.
    private var controlInsets: EdgeInsets {
        if playMode || arMode { return windowInsets }
        return EdgeInsets(top: 0, leading: 0, bottom: windowInsets.bottom, trailing: 0)
    }

    /// Where play mode's corner buttons keep clear of: only the top of the safe area. In
    /// landscape the Dynamic Island (or notch) sits halfway down one side and the home bar in
    /// the middle of the bottom, so the corners themselves are free; the gaps in `cornerGap`
    /// keep each button inside the screen's rounded corners.
    private var cornerInsets: EdgeInsets {
        guard playMode else { return controlInsets }
        return EdgeInsets(top: windowInsets.top, leading: 0, bottom: 0, trailing: 0)
    }

    /// Gaps from the screen's edges for the corner buttons, so each stays inside a rounded
    /// corner (about 55 pt on an iPhone 14 Pro Max) and well clear of the Dynamic Island, which
    /// starts about 150 pt down the side.
    static let cornerGap = (settings: CGFloat(14), miniMap: CGFloat(16), jump: CGFloat(18))
    /// How far Fly moves left of Jump's middle when the island is on the right, so it stays
    /// clear of it.
    static let flyShift: CGFloat = 30

    private func measureInsets() {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let i = window.safeAreaInsets
        let insets = EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
        if insets != windowInsets { windowInsets = insets }
        // Home button side on the left: the top of the phone, with the island, is on the right.
        let trailing = window.windowScene?.effectiveGeometry.interfaceOrientation == .landscapeLeft
        if trailing != islandOnTrailing { islandOnTrailing = trailing }
    }

    /// How long without a touch before the controls fade out.
    static let idleTime: TimeInterval = 6

    /// Fades the controls out while walking with nothing touched for `idleTime`.
    private func hideIdleControls() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            let idle = Date.now.timeIntervalSince(scene.lastTouch) > Self.idleTime
            // A thumb held still on the stick (cruising on a vehicle) is still using them.
            let busy = !walking || showsSettings || showsLighting || showsChat || arMode || loadingProgress != nil || scene.stickHeld
            if idle && !busy && !controlsHidden {
                withAnimation(.easeOut(duration: 0.6)) { controlsHidden = true }
            }
        }
    }

    private func controlsUsed() {
        scene.lastTouch = .now
        if controlsHidden { withAnimation(.easeOut(duration: 0.2)) { controlsHidden = false } }
    }

    private var statsOverlay: some View {
        let s = scene.stats
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(scene.frameRate.fps, specifier: "%.0f") fps, slowest frame \(scene.frameRate.slowestMs, specifier: "%.1f") ms")
            Text("\(s.entities) of \(s.objects) objects shown" + (scene.avatarCount > 0 ? ", \(scene.avatarCount) people" : ""))
            if s.batches > 0 { Text("\(s.batchedObjects) drawn in \(s.batches) instanced batches") }
            Text("changes: \(s.attached) in, \(s.released) out, \(s.batchBuilds) batch builds, \(s.shadowChanges) shadow")
            if s.loading > 0 { Text("\(s.loading) loading") }
            Text("\(s.meshes) meshes, \(s.triangles.formatted()) triangles"
                 + (scene.terrainTriangles > 0 ? ", ground \(scene.terrainTriangles.formatted())" : ""))
            if let t = scene.treeStats {
                Text("trees: \(t.models) models, \(t.pictures.formatted()) pictures, \(t.parks) parks"
                     + (t.nearestTree.map { ", nearest \(Int($0)) m" } ?? ""))
            }
            ForEach(Array(scene.terrainProblems.enumerated()), id: \.offset) { _, problem in
                Text("ground: \(problem)").font(.caption2).lineLimit(2).truncationMode(.middle)
            }
            ForEach(Array(scene.gestureNotes.enumerated()), id: \.offset) { _, note in
                Text("gesture: \(note)").font(.caption2).lineLimit(2).truncationMode(.middle)
            }
            Text("\(s.textures) textures, \(s.lightmaps) lightmaps" + (s.texturesLoading > 0 ? ", \(s.texturesLoading) loading" : ""))
            if s.failed + s.textureFailures > 0 {
                Text("\(s.failed) models and \(s.textureFailures) textures failed" + (showsFailures ? "" : " (tap for why)"))
                if showsFailures {
                    ForEach(Array(s.failureReasons.enumerated()), id: \.offset) { _, reason in
                        Text(reason).font(.caption2).lineLimit(2).truncationMode(.middle)
                    }
                }
            }
            if showsFailures {
                Text(scene.avatarMemory).font(.caption2).lineLimit(3)
                ForEach(Array(scene.pictureProblems().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption2).lineLimit(3).truncationMode(.middle)
                }
                ForEach(Array(s.recentChanges.suffix(8).enumerated()), id: \.offset) { _, change in
                    Text(change).font(.caption2).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .textSelection(.enabled)
        .onTapGesture { showsFailures.toggle() }
        .font(.caption.monospacedDigit())
        .padding(8)
        .foregroundStyle(.white)
        // A plain fill: a blur material over the RealityView is redrawn every frame.
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .padding()
    }

    /// The tuning panel, with a catcher behind it so tapping anywhere outside closes it.
    private var lightingLayer: some View {
        ZStack(alignment: .topTrailing) {
            if showsLighting {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { closeLighting() }
            }
            lightingPanel
        }
    }

    /// Sliders for the lighting levels, while they are tuned on device.
    private var lightingPanel: some View {
        @Bindable var scene = scene
        return VStack(alignment: .trailing, spacing: 6) {
            if showsLighting {
                EmptyView()
            } else if !playMode {
                Menu {
                    Toggle("Show Diagnostics", isOn: $showsDiagnostics)
                    Button("Tuning…", systemImage: "slider.horizontal.3") { showsLighting = true }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .accessibilityLabel("Settings")
                // AR under the settings, so it shows whether walking, driving or watching.
                if ARWorldView.isSupported {
                    Button {
                        openAR()
                    } label: {
                        Image(systemName: "arkit")
                            .font(.title3)
                            .padding(10)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("AR")
                }
            }
            if showsLighting {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Lighting and detail").font(.subheadline.weight(.semibold))
                        Spacer()
                        Button {
                            closeLighting()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.subheadline.weight(.bold))
                                .frame(width: 32, height: 32)
                                .background(Color.white.opacity(0.2), in: Circle())
                        }
                        .accessibilityLabel("Close")
                    }
                    ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sun \(Int(scene.lighting.sun)) lux")
                    Slider(value: $scene.lighting.sun, in: 0...10000)
                    Text("Sky light \(scene.lighting.sky, specifier: "%.1f")")
                    Slider(value: $scene.lighting.sky, in: -8...3)
                    Text("Lightmaps \(scene.lighting.lightmap, specifier: "%.2f")")
                    Slider(value: $scene.lighting.lightmap, in: 0...2)
                    Toggle("Shadows", isOn: $scene.lighting.shadows)
                    Toggle("Sky light", isOn: $scene.lighting.skyLightOn)
                    Divider()
                    Text("Objects \(Int(scene.budget.objects))")
                    Slider(value: $scene.budget.objects, in: 100...6000, step: 100)
                    Text("Draw distance \(Int(scene.budget.distance)) m")
                    Slider(value: $scene.budget.distance, in: 25...500, step: 25)
                    Text(scene.budget.farView >= World3DScene.Budget.farViewWhole
                         ? "Far view: whole world" : "Far view \(Int(scene.budget.farView)) m")
                    Slider(value: $scene.budget.farView, in: 150...World3DScene.Budget.farViewWhole, step: 50)
                    Divider()
                    Toggle("Animation", isOn: $scene.debug.animates)
                    Toggle("Trees", isOn: $scene.debug.trees)
                    Picker("Snow", selection: $scene.debug.precipitation) {
                        Text("Snow: as the world says").tag(PrecipitationMode.world)
                        Text("Snow: always").tag(PrecipitationMode.always)
                        Text("Snow: off").tag(PrecipitationMode.off)
                    }
                    Picker("Snow on the ground", selection: $scene.debug.snowCover) {
                        Text("Snow on the ground: as the world says").tag(PrecipitationMode.world)
                        Text("Snow on the ground: always").tag(PrecipitationMode.always)
                        Text("Snow on the ground: off").tag(PrecipitationMode.off)
                    }
                    Button("Reset") {
                        scene.lighting = .init()
                        scene.budget = .init()
                        scene.debug = .init()
                    }
                }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .font(.caption.monospacedDigit())
                .frame(width: 240)
                .frame(maxHeight: 560)
                .padding(10)
                .foregroundStyle(.white)
                .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                // Swipe it away to the right. Sliders and toggles keep their own drags.
                .gesture(DragGesture(minimumDistance: 30).onEnded { value in
                    if value.translation.width > 60 { closeLighting() }
                })
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding()
    }

    private func closeLighting() {
        withAnimation(.snappy) { showsLighting = false }
    }

    private var orbit: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = dragStart ?? (scene.yaw, scene.pitch)
                dragStart = start
                scene.yaw = start.yaw - Float(value.translation.width) * 0.008
                // While walking, the camera can go below the avatar to look up, for flying; in
                // first person, the view looks straight up or down.
                scene.pitch = min(max(start.pitch + Float(value.translation.height) * 0.008,
                                      walking ? (scene.firstPerson ? -1.5 : -0.8) : 0.05), 1.5)
                scene.placeCamera()
            }
            .onEnded { _ in dragStart = nil }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomStart ?? scene.distance
                zoomStart = start
                scene.distance = min(max(start / Float(value.magnification), 3), 600)
                scene.placeCamera()
            }
            .onEnded { _ in zoomStart = nil }
    }

    /// In the benchmark launch mode with `-SubstrataBenchParcel`, goes to that parcel once the
    /// server has sent it.
    private func moveBenchmarkToParcel() {
        guard !benchmarkAtParcel, let config = BenchmarkConfig.current, let n = config.parcel else { return }
        guard let id = UInt32(exactly: n), let parcel = session.world.parcels[ParcelID(id)] else {
            // Not here yet. The parcels come one at a time over several updates, so some
            // being here doesn't mean this one won't be: `onAppear` gives up after 15 s.
            return
        }
        benchmarkAtParcel = true
        var position = SubURL.visitPosition(of: parcel)
        position.z += config.height ?? 0
        BenchmarkLog.note("going to parcel \(n) at \(position)")
        session.moveCamera(to: position)
        // Objects are asked for only now, so the parcel's surroundings come first.
        session.releaseObjectQueries()
    }

    private func refresh() {
        guard session.state == .connected, let handshake = session.handshake else { return }
        if let settings = session.worldSettings {
            scene.setSun(theta: settings.sunTheta, phi: settings.sunPhi)
            scene.sunFromServer = true
            scene.worldPrecipitation = settings.precipitationEnabled ? settings.precipitation : nil
            scene.worldSnowCover = settings.snowCover
            scene.benchmark?.dumpWorld(settings: settings, loader: session.sharedResourceLoader())
        }
        scene.show(objects: { [session] in session.world.objects }, chunks: { [session] in session.world.lodChunks },
                   focus: session.cameraPosition,
                   loader: session.sharedResourceLoader(),
                   urls: ObjectDependencies.Options(handshake: handshake),
                   revision: session.world.contentRevision)
        scene.showAvatars(session.shownAvatars, animStates: session.world.avatarAnimStates,
                              gestures: session.world.avatarGestures, globalTime: session.currentGlobalTime,
                              own: session.handshake?.clientAvatarUID)
        if let settings = session.worldSettings {
            scene.showTerrain(settings.terrain, loader: session.sharedResourceLoader(), focus: session.cameraPosition)
        }
        scene.parcelAt = { [session] p in session.world.parcel(at: p)?.id.value }
    }
}

/// The RealityKit side of the 3D view: camera, sun, sky, ground and the objects.
@MainActor
@Observable
final class World3DScene {
    let root = Entity()
    @ObservationIgnored private let camera = PerspectiveCamera()
    @ObservationIgnored private var renderer: WorldRenderer?
    /// Everyone in the world, ourselves included, as figures with name tags.
    @ObservationIgnored private var avatars: AvatarRenderer?
    private(set) var avatarCount = 0
    /// The latest gestures and whether they played, for the stats overlay.
    private(set) var gestureNotes: [String] = []
    @ObservationIgnored private var ground: Entity?
    /// The world's own ground and water, once its settings have arrived. Until it is drawn,
    /// and with `-SubstrataTerrain NO`, the flat `ground` stands in.
    @ObservationIgnored private var terrain: TerrainRenderer?
    var terrainProblems: [String] { terrain?.problems ?? [] }
    var terrainTriangles: Int { terrain?.triangles ?? 0 }
    @ObservationIgnored private var skyDome: SkyDome?
    /// The sky as it looks, for the water to mirror (`TerrainRenderer.reflect`).
    @ObservationIgnored private var skyReflection: EnvironmentResource?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private let sun = DirectionalLight()
    @ObservationIgnored private var sunAngles: (theta: Float, phi: Float)?
    /// Holds the sky's image-based light (`SkyLighting.skyImage`), which every object takes
    /// its ambient light from in place of RealityKit's default lighting.
    @ObservationIgnored private let skyLight = Entity()
    @ObservationIgnored private var skyImage: EnvironmentResource?

    /// Lighting levels, adjustable on screen while they are being tuned on device.
    struct Lighting: Equatable {
        /// Lux. Measured against the desktop client on an iPhone 14 Pro Max: at 4000, sunlit
        /// marble on the plaza came out sRGB 197, 200, 208 against desktop's 201, 199, 199.
        /// At 2000 it was 151, 156, 169.
        var sun: Float = 4000
        /// The sky light's intensity exponent: each step doubles or halves it. 0 is the level
        /// `SkyLighting.Palette.light` is worked out for.
        var sky: Float = 0
        /// How much light the sunlit ground throws back up at walls (`SkyLighting.Palette.light`).
        /// 0 is none, which leaves walls turned from the sun nearly black. Measured against
        /// the desktop client on the side of the McDonald's turned from the sun (sRGB, wood
        /// wall and the white building behind): desktop 118, 65, 36 and 199, 200, 203; at 1,
        /// 73, 44, 21 and 160, 162, 162; at 2, 96, 60, 29 and 188, 187, 182. Much above 2 the
        /// lighting image's ground would pass what its 8 bits hold. Read when the sun is
        /// placed, so the Sun slider does not change it.
        var groundBounce: Float = 2
        /// Lightmap brightness (upstream's 1/π).
        var lightmap: Float = 1 / .pi
        /// The sun's shadow map. Off while measuring what it costs.
        var shadows = true
        /// Whether objects take ambient light from the sky image.
        var skyLightOn = true

        init() {}

        /// The levels from launch arguments, for comparing settings on a device without
        /// touching the sliders: `-SubstrataSunLux 4000 -SubstrataSkyStopsDown 3
        /// -SubstrataGroundBounce 0.5`. The sky's value is how many halvings below full, since
        /// a launch argument can't start with a minus sign.
        init(defaults d: UserDefaults) {
            if d.object(forKey: "SubstrataSunLux") != nil { sun = min(max(d.float(forKey: "SubstrataSunLux"), 0), 100_000) }
            if d.object(forKey: "SubstrataSkyStopsDown") != nil { sky = -min(max(d.float(forKey: "SubstrataSkyStopsDown"), -10), 10) }
            if d.object(forKey: "SubstrataGroundBounce") != nil { groundBounce = min(max(d.float(forKey: "SubstrataGroundBounce"), 0), 10) }
        }
    }

    var lighting = Lighting(defaults: .standard) {
        didSet { if lighting != oldValue { applyLighting() } }
    }

    /// How much of the world to draw, adjustable on screen to find what a device holds at 60 fps.
    struct Budget: Equatable {
        /// The nearest this many objects are drawn.
        var objects: Double = 1500
        /// Metres from the focus point.
        var distance: Double = 200
        /// How far out the server's merged far-away models are drawn, in metres; at
        /// `farViewWhole` or more, all of them. `-SubstrataFarView 600` at launch.
        var farView: Double = UserDefaults.standard.object(forKey: "SubstrataFarView") == nil
            ? Budget.farViewWhole : UserDefaults.standard.double(forKey: "SubstrataFarView")
        static let farViewWhole: Double = 3000

        var chunkDistance: Double { farView >= Self.farViewWhole ? .infinity : farView }
    }

    var budget = Budget() {
        didSet {
            guard budget != oldValue, let renderer else { return }
            renderer.options.maxObjects = Int(budget.objects)
            renderer.options.drawDistance = budget.distance
            renderer.options.chunkDistance = budget.chunkDistance
            lastLODCamera = nil
            updateRenderer()
        }
    }
    /// Switches for measuring what parts of the scene cost.
    struct Debug: Equatable {
        /// Whether scripted objects move. Off to measure what moving them costs:
        /// `-SubstrataAnimation NO` at launch, or the switch in Tuning.
        var animates = UserDefaults.standard.object(forKey: "SubstrataAnimation") == nil
            || UserDefaults.standard.bool(forKey: "SubstrataAnimation")
        /// Rain and snow (`PrecipitationMode`): the world's own, upstream's default snow in
        /// every world, or none.
        var precipitation = PrecipitationMode.current
        /// Snow lying on the ground and roofs (`SnowCover`): as the world says, or always or
        /// never.
        var snowCover = PrecipitationMode.currentCover
        /// The trees on the mountains and in the parks (`TreeRenderer`): `-SubstrataTrees NO`
        /// at launch, or the switch in Tuning.
        var trees = UserDefaults.standard.object(forKey: "SubstrataTrees") == nil
            || UserDefaults.standard.bool(forKey: "SubstrataTrees")
    }

    var debug = Debug() {
        didSet {
            if debug.precipitation != oldValue.precipitation { updatePrecipitation() }
            if debug.snowCover != oldValue.snowCover { updateSnowCover() }
            if debug.trees != oldValue.trees {
                trees?.root.isEnabled = debug.trees
                if debug.trees, trees == nil, let source = treeSource { showTrees(map: source.0, loader: source.1) }
            }
        }
    }
    private(set) var stats = WorldRenderer.Stats()
    /// What the avatars' models and pictures take (`AvatarRenderer.memoryDescription`).
    var avatarMemory: String { avatars?.memoryDescription ?? "avatars off" }

    /// The renderer's main-thread work since the last call (`WorldRenderer.Stats.updates` and
    /// the rest), for one stretch of a benchmark, and starts counting again.
    func takeTimings() -> BenchmarkReport.Work {
        guard let renderer else { return BenchmarkReport.Work() }
        let s = renderer.stats
        renderer.resetTimings()
        return BenchmarkReport.Work(updates: s.updates, slowestUpdateMs: s.slowestUpdateMs, updateMs: s.updateMs,
                                    rebatches: s.rebatches, slowestRebatchMs: s.slowestRebatchMs, rebatchMs: s.rebatchMs,
                                    batchBuilds: s.batchBuilds, attached: s.attached, released: s.released)
    }

    /// Parts drawn without the picture they name, and why (`WorldRenderer.pictureProblems`).
    func pictureProblems() -> [String] { renderer?.pictureProblems() ?? [] }

    /// Every object near the focus, shown or not (`WorldRenderer.nearbyReport`).
    func nearbyReport(radius: Double = 400) -> String {
        renderer?.nearbyReport(objects: objectsSource(), focus: lastFocus, radius: radius) ?? ""
    }

    /// Every shown object as a table (`WorldRenderer.objectReport`).
    func objectReport() -> String {
        let sun = sunAngles.map { String(format: "theta %.5f phi %.5f", $0.theta, $0.phi) } ?? "not set"
        let header = "# sun \(sun)\(sunFromServer ? " (from the server's world settings)" : " (defaults, no world settings applied)")"
            + String(format: ", towards sun in scene %.4f,%.4f,%.4f, sun %.0f lux, sky exponent %.2f, lightmaps %.3f\n",
                     towardsSun.x, towardsSun.y, towardsSun.z, lighting.sun, lighting.sky, lighting.lightmap)
        return header + (renderer?.objectReport() ?? "")
    }

    /// Whether `setSun` has been called with the connected world's settings.
    @ObservationIgnored var sunFromServer = false

    /// Frames per second over the last half second, and the slowest frame in it, so a device
    /// test can read the frame rate without Xcode.
    struct FrameRate: Equatable {
        var fps: Double = 0
        var slowestMs: Double = 0
    }
    private(set) var frameRate = FrameRate()
    @ObservationIgnored var frameSubscription: EventSubscription?
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private var frameTime: Double = 0
    @ObservationIgnored private var slowestFrame: Double = 0

    /// The share of the screen's resolution the 3D view is drawn at, each way (`RenderScale`).
    private(set) var renderScale: Double = RenderScale.requested ?? 1
    @ObservationIgnored private var adaptiveScale = AdaptiveRenderScale(cheapLightFirst: BakedLightMode.current == .automatic,
                                                                        resolutionSteps: RenderScale.mode == .automatic)
    /// Whether the phone is warm (any thermal state above Nominal), looked up twice a second.
    /// Fair counts: on device the world centre ran at 36 to 43 fps at Fair and full
    /// resolution, and the scale never stepped while only Serious and Critical counted.
    @ObservationIgnored private var hot = false

    /// Set in the benchmark launch mode (`BenchmarkConfig`).
    @ObservationIgnored var benchmark: BenchmarkRunner?

    /// Moves scripted objects along with the server's clock.
    func animate(globalTime: Double) {
        guard debug.animates else {
            renderer?.forgetPathMoves()
            return
        }
        renderer?.animate(globalTime: globalTime)
    }

    /// Shows these avatars (once the scene has an origin, after the first `show`).
    func showAvatars(_ list: [UID: Avatar], animStates: [UID: UInt32] = [:],
                     gestures: [UID: AvatarGesture] = [:], globalTime: Double? = nil, own: UID? = nil) {
        guard let avatars else { return }
        if avatars.own != own { avatars.own = own }
        avatars.showsNames = showsNames
        avatars.update(list, animStates: animStates, gestures: gestures, globalTime: globalTime)
        if avatarCount != avatars.count { avatarCount = avatars.count }
        if gestureNotes != avatars.gestureNotes { gestureNotes = avatars.gestureNotes }
    }

    /// Off while filming: no name tags over anyone.
    @ObservationIgnored var showsNames = true {
        didSet { avatars?.showsNames = showsNames }
    }

    func animateAvatars(_ delta: TimeInterval) {
        guard let avatars else { return }
        avatars.animate(deltaTime: delta, viewer: camera.position(relativeTo: nil))
        // A gesture's animation finishes downloading between updates.
        if gestureNotes != avatars.gestureNotes { gestureNotes = avatars.gestureNotes }
    }

    /// `-SubstrataBakedLightAt`: seconds drawn so far, and the slowest frame since the switch.
    @ObservationIgnored private var bakedLightClock = 0.0
    @ObservationIgnored private var bakedLightSwitchedAt: Double?
    @ObservationIgnored private var bakedLightSlowest = 0.0

    /// Turns baked light on at the time asked for, and two seconds later notes the slowest
    /// frame since, which is what changing every object's materials cost.
    private func forceBakedLight(_ delta: TimeInterval) {
        guard case let .at(time) = BakedLightMode.current, let renderer else { return }
        bakedLightClock += delta
        if let switched = bakedLightSwitchedAt {
            guard switched.isFinite else { return }
            bakedLightSlowest = max(bakedLightSlowest, delta)
            if bakedLightClock - switched >= 2 {
                BenchmarkLog.note("baked light switch: slowest frame in the 2 s after was \(Int((bakedLightSlowest * 1000).rounded())) ms")
                bakedLightSwitchedAt = .infinity
            }
        } else if bakedLightClock >= time {
            let clock = ContinuousClock(), began = clock.now
            renderer.bakedLightActive = true
            let ms = (clock.now - began) / .milliseconds(1)
            bakedLightSwitchedAt = bakedLightClock
            BenchmarkLog.note("baked light forced on at \(Int(bakedLightClock)) s: new materials took \(Int(ms.rounded())) ms")
        }
    }

    func countFrame(_ delta: TimeInterval) {
        benchmark?.frame(delta)
        forceBakedLight(delta)
        frameCount += 1
        frameTime += delta
        slowestFrame = max(slowestFrame, delta)
        if RenderScale.mode == .automatic || BakedLightMode.current == .automatic, adaptiveScale.frame(delta, hot: hot) {
            if RenderScale.mode == .automatic, renderScale != adaptiveScale.scale {
                renderScale = adaptiveScale.scale
                BenchmarkLog.note("render scale now \(renderScale) (thermal state \(ProcessInfo.processInfo.thermalState.name))")
            }
            if BakedLightMode.current == .automatic, let renderer, renderer.bakedLightActive != adaptiveScale.cheapLight {
                renderer.bakedLightActive = adaptiveScale.cheapLight
                BenchmarkLog.note("baked light now \(adaptiveScale.cheapLight ? "on" : "off") (thermal state \(ProcessInfo.processInfo.thermalState.name))")
            }
        }
        guard frameTime >= 0.5 else { return }
        let thermal = ProcessInfo.processInfo.thermalState
        hot = thermal != .nominal
        frameRate = FrameRate(fps: Double(frameCount) / frameTime, slowestMs: slowestFrame * 1000)
        frameCount = 0
        frameTime = 0
        slowestFrame = 0
    }

    /// Orbit camera: angle around the vertical, angle above the horizon, and distance from
    /// the focus point.
    /// Starts at `-SubstrataCameraYaw <degrees>` when launched with one, so device screenshots
    /// can be taken facing a chosen way.
    var yaw: Float = UserDefaults.standard.object(forKey: "SubstrataCameraYaw") == nil
        ? .pi / 4 : UserDefaults.standard.float(forKey: "SubstrataCameraYaw") * .pi / 180
    var pitch: Float = World3DScene.benchmarkCameraPitch
    var distance: Float = World3DScene.benchmarkCameraDistance
    /// The orbit camera's starting tilt and distance, which benchmarks measure from.
    static let benchmarkCameraPitch: Float = 0.45
    static let benchmarkCameraDistance: Float = 60

    // MARK: Walking

    /// Our avatar's movement while walking (nil otherwise), and the controls' input to it:
    /// forwards and right, each -1 to 1.
    @ObservationIgnored private(set) var player: PlayerMotion?
    @ObservationIgnored var walkInput = SIMD2<Double>.zero
    @ObservationIgnored var running = false
    /// Up (1) or down (-1) while flying, from the controls.
    @ObservationIgnored var verticalInput: Double = 0
    /// The motorbike's Brake and Wheelie buttons, while held.
    @ObservationIgnored var brakeHeld = false
    @ObservationIgnored var wheelieHeld = false
    /// The motorbike's Gas button, while held: throttle without pushing the stick.
    @ObservationIgnored var gasHeld = false
    /// Whether the move stick has a finger on it, so a pinch doesn't zoom meanwhile.
    @ObservationIgnored var stickHeld = false
    /// Whether we fly, as desktop's F key. Observed, so the controls change with it.
    private(set) var flying = false
    /// Looking out of our avatar's eyes rather than from behind it (desktop's V key).
    private(set) var firstPerson = false
    /// Selfie: the camera in front of us looking back at our face, as desktop's photo mode.
    private(set) var selfie = false
    @ObservationIgnored private var beforeSelfie: (pitch: Float, distance: Float, firstPerson: Bool)?
    @ObservationIgnored private var gameInput = GameInput()
    @ObservationIgnored private var sinceCollisionTidy: TimeInterval = 0
    @ObservationIgnored private var orbitBeforeWalking: (pitch: Float, distance: Float)?
    /// Turns the camera slowly round, behind the loading screen.
    @ObservationIgnored var spins = false
    /// When the screen was last touched, for fading out idle controls.
    @ObservationIgnored var lastTouch = Date.now

    /// Starts walking from `position` (eyes), facing the way the camera looks, with the camera
    /// close behind.
    /// The camera's tilt when walking starts, looking a little down over the avatar.
    static let walkingPitch: Float = 0.25

    func startWalking(at position: SIMD3<Double>) {
        player = PlayerMotion(position: position, heading: Double(yaw) + .pi / 2)
        walkInput = .zero
        orbitBeforeWalking = (pitch, distance)
        pitch = Self.walkingPitch
        distance = 5
        // Behind the avatar straight away, not on the next frame's step.
        if let origin = renderer?.origin {
            target = SIMD3<Float>(SceneSpace.toScene(position - origin))
            placeCamera()
        }
    }

    func stopWalking() {
        if riding != nil { leaveVehicle() }
        selfie = false
        beforeSelfie = nil
        player = nil
        walkInput = .zero
        running = false
        flying = false
        verticalInput = 0
        firstPerson = false
        avatars?.hidesOwn = false
        avatars?.releaseOwn()
        if let orbit = orbitBeforeWalking {
            pitch = orbit.pitch
            distance = orbit.distance
        }
    }

    func jump() { player?.jump() }

    /// Jumps the board we ride, flipping it under us for a kickflip; in the air, Kickflip
    /// flips it there. A jump charged by holding Jump goes higher.
    func boardJump(kickflip: Bool) {
        guard var board = snowboard, board.script.hovers || !kickflip else { return }
        let fromGround = board.onGround
        if board.jump(kickflip: kickflip, charge: jumpHeld ? jumpCharge : 0) {
            Haptics.tap()
            snowboard = board
            if fromGround {
                jumpHeld = false
                jumpCharge = 0
            }
        }
    }

    /// A 360 or a backflip on the snowboard: in the air, or with a jump from the ground (higher
    /// if Jump is held).
    func boardTrick(_ trick: SnowboardMotion.Trick) {
        guard var board = snowboard else { return }
        let fromGround = board.onGround
        guard board.start(trick, charge: jumpHeld ? jumpCharge : 0, ground: groundHeight, objects: renderer?.collision) else { return }
        Haptics.tap()
        snowboard = board
        if fromGround {
            jumpHeld = false
            jumpCharge = 0
        }
    }

    /// The Grab button, held or let go: in the air, the rider holds the back of the snowboard.
    func boardGrab(_ holding: Bool) { snowboard?.wantsGrab = holding }

    /// Jump pressed on a board: the rider sinks lower the longer it is held.
    func boardJumpPressed() {
        guard snowboard != nil else { return }
        jumpHeld = true
        jumpCharge = 0
    }

    /// Jump let go: the board jumps, higher the longer it was held.
    func boardJumpReleased() {
        guard jumpHeld else { return }
        boardJump(kickflip: false)
        jumpHeld = false
        jumpCharge = 0
    }

    /// Where the camera is in the world, and upstream's camera angles: heading from +x towards
    /// +y, the angle down from straight up, and roll.
    func cameraPose() -> (position: SIMD3<Double>, angles: SIMD3<Double>)? {
        guard let origin = renderer?.origin else { return nil }
        let m = camera.transformMatrix(relativeTo: nil)
        let position = SIMD3<Double>(Double(m.columns.3.x), Double(m.columns.3.y), Double(m.columns.3.z))
        let back = SIMD3<Double>(Double(m.columns.2.x), Double(m.columns.2.y), Double(m.columns.2.z))
        let forwards = SceneSpace.fromScene(-back)
        let up = min(max(forwards.z, -1), 1)
        return (SceneSpace.fromScene(position) + origin, SIMD3(atan2(forwards.y, forwards.x), acos(up), 0))
    }

    /// A chat bubble over the avatar that said `text`.
    func say(_ text: String, by uid: UID) { avatars?.say(text, by: uid) }

    /// Turns us (and the camera behind us) to face `point`, in the world's coordinates.
    func face(_ point: SIMD3<Double>) {
        guard let p = player else { return }
        let gap = point - p.position
        guard gap.x != 0 || gap.y != 0 else { return }
        // Walking heads along the camera's yaw plus a quarter turn (`stepWalk`).
        yaw = Float(atan2(gap.y, gap.x) - .pi / 2)
        placeCamera()
    }

    // MARK: Riding

    /// The vehicle we ride: which one, our seat (0 drives) and its script. Observed, so the
    /// controls change.
    private(set) var riding: (vehicle: UID, seat: Int, script: VehicleScript)?
    /// The boat we drive, when we're in a boat's driving seat.
    @ObservationIgnored private(set) var boat: BoatMotion?
    /// Others' avatars drawn on a seat, to stand them up when they get off.
    @ObservationIgnored private var seatedOthers: Set<UID> = []
    @ObservationIgnored private var walkingBeforeRiding: (pitch: Float, distance: Float)?
    /// The snowboard (or hoverboard) we ride.
    @ObservationIgnored private(set) var snowboard: SnowboardMotion?
    /// The glow on the ground under a hoverboard we ride.
    @ObservationIgnored private var hoverGlow: HoverGlowEntity?
    /// The snow thrown up by a snowboard we ride.
    @ObservationIgnored private var snowSpray: SnowSprayEntity?
    /// Where the rider's back foot is in a kick-push (whole numbers are each push's start),
    /// or nil when not pushing.
    @ObservationIgnored private var kickPhase: Double?
    /// How long one kick-push takes, seconds.
    private static let kickSeconds = 1.3
    /// Whether Jump is held down on a board, sinking the rider to charge a higher jump.
    @ObservationIgnored private var jumpHeld = false
    /// How charged the held jump is (0 to 1), and the crouch as drawn, easing after it.
    @ObservationIgnored private var jumpCharge = 0.0
    @ObservationIgnored private var chargeShown = 0.0
    /// How long Jump must be held for the highest jump, seconds.
    private static let chargeSeconds = 0.7
    /// The car or hover car we drive.
    @ObservationIgnored private(set) var car: CarMotion?
    /// The motorbike we ride.
    @ObservationIgnored private(set) var bike: BikeMotion?
    /// The bike's handlebars, wheels and springs, moved as we ride (once its model loads).
    @ObservationIgnored private var bikeParts: BikePartsEntity?
    @ObservationIgnored private var bikePartsTask: Task<Void, Never>?
    /// Its engine and tyres.
    @ObservationIgnored private var bikeSound: BikeSoundPlayer?
    /// How the bike's handlebars have turned from rest (model space), for the rider's hands.
    @ObservationIgnored private var bikeGripTurn: simd_float4x4?
    @ObservationIgnored private(set) var hoverCar: HoverCarMotion?
    /// How far round from behind the camera films a ride from, radians (`FilmScript` side).
    @ObservationIgnored var filmSide: Float = 0
    /// What riding is doing, shown while riding: speed, or why we aren't moving.
    private(set) var rideStatus: String?
    @ObservationIgnored private var sinceRideStatus: TimeInterval = 0

    /// Readies what riding `uid` will look at first, while the Ride prompt is up: the solid
    /// objects around it are turned into triangles the first time something looks near them,
    /// which took most of a second as we got on. Done once the prompt has shown, so it
    /// doesn't catch its animation.
    func prepareToRide(_ uid: UID) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, self.riding == nil, let renderer = self.renderer,
                  let at = renderer.placement(of: uid)?.position else { return }
            _ = CollisionRegion(renderer.collision, from: at - SIMD3(3, 3, 5), to: at + SIMD3(3, 3, 3), excluding: uid)
        }
    }

    /// Gets on `vehicle` (already agreed with the session) while walking. A boat's driver
    /// steers it; anyone else just sits.
    func board(_ vehicle: WorldObject, seat: Int, script: VehicleScript) {
        riding = (vehicle.uid, seat, script)
        if seat == 0, script.kind == .boat {
            let placed = renderer?.placement(of: vehicle.uid) ?? (position: vehicle.position, rotation: vehicle.orientation)
            boat = BoatMotion(uid: vehicle.uid, script: script, position: placed.position, rotation: placed.rotation)
        } else if seat == 0, script.kind == .snowboard {
            let placed = renderer?.placement(of: vehicle.uid) ?? (position: vehicle.position, rotation: vehicle.orientation)
            snowboard = SnowboardMotion(uid: vehicle.uid, script: script, position: placed.position, rotation: placed.rotation,
                                        size: BoardSize(vehicle, script: script), ground: groundHeight, objects: renderer?.collision)
            if !script.hovers, snowSpray == nil, let spray = try? SnowSprayEntity() {
                root.addChild(spray.entity)
                snowSpray = spray
            }
            if script.hovers, hoverGlow == nil, let glow = try? HoverGlowEntity() {
                root.addChild(glow.entity)
                hoverGlow = glow
            }
        } else if seat == 0, script.kind == .bike {
            let placed = renderer?.placement(of: vehicle.uid) ?? (position: vehicle.position, rotation: vehicle.orientation)
            bike = BikeMotion(uid: vehicle.uid, script: script, position: placed.position, rotation: placed.rotation,
                              mass: Double(vehicle.mass), ground: groundHeight, objects: renderer?.collision)
            bikeSound = BikeSoundPlayer()
            if let loader = renderer?.loader {
                let url = vehicle.modelURL, uid = vehicle.uid
                bikePartsTask = Task { [weak self] in
                    let parts = await BikePartsEntity.load(url: url, loader: loader)
                    guard let self, !Task.isCancelled, self.bike?.uid == uid else { return }
                    self.bikeParts = parts
                }
            }
        } else if seat == 0, script.kind == .car {
            let placed = renderer?.placement(of: vehicle.uid) ?? (position: vehicle.position, rotation: vehicle.orientation)
            car = CarMotion(uid: vehicle.uid, script: script, position: placed.position, rotation: placed.rotation,
                            mass: Double(vehicle.mass), ground: groundHeight, objects: renderer?.collision)
        } else if seat == 0, script.kind == .hoverCar {
            let placed = renderer?.placement(of: vehicle.uid) ?? (position: vehicle.position, rotation: vehicle.orientation)
            hoverCar = HoverCarMotion(uid: vehicle.uid, script: script, position: placed.position, rotation: placed.rotation,
                                      mass: Double(vehicle.mass), ground: groundHeight, objects: renderer?.collision)
        }
        rideStatus = nil
        walkInput = .zero
        flying = false
        player?.flying = false
        walkingBeforeRiding = (pitch, distance)
        pitch = 0.3
        distance = 7
    }

    /// Whether `uid` has been placed in the scene.
    func isDrawn(_ uid: UID) -> Bool { renderer?.placement(of: uid) != nil }

    /// Summons a vehicle in front of us, as desktop's vehicle buttons do.
    func summon(_ vehicle: SummonedVehicle, session: WorldSession) -> WorldSession.Summoning {
        guard let player else { return .notLoggedIn }
        let result = session.summon(vehicle, eyes: player.position, heading: player.heading)
        if case let .moved(uid) = result, let ob = session.world.objects[uid] {
            renderer?.stopDriving(uid, at: ob)
        }
        return result
    }

    /// Gets off beside the seat, onto our feet, as upstream: to the side the seat is on,
    /// a little up, so we drop clear.
    func leaveVehicle() {
        guard let riding else { return }
        let seat = seatInWorld(riding)
        self.riding = nil
        boat = nil
        snowboard = nil
        kickPhase = nil
        jumpHeld = false
        jumpCharge = 0
        chargeShown = 0
        hoverGlow?.entity.removeFromParent()
        hoverGlow = nil
        snowSpray?.entity.removeFromParent()
        snowSpray = nil
        car = nil
        bike = nil
        bikePartsTask?.cancel()
        bikePartsTask = nil
        bikeParts?.release()
        bikeParts = nil
        bikeSound?.stop()
        bikeSound = nil
        bikeGripTurn = nil
        brakeHeld = false
        wheelieHeld = false
        gasHeld = false
        hoverCar = nil
        verticalInput = 0
        rideStatus = nil
        if let uid = ownUID { avatars?.seat(uid, at: nil) }
        if let seat {
            let right = seat.rotation.act(SIMD3<Double>(1, 0, 0))
            let centre = renderer?.placement(of: riding.vehicle)?.position ?? seat.position
            let side: Double = simd_dot(seat.position - centre, right) < 0 ? -1 : 1
            let eyes = seat.position + SIMD3(0, 0, 0.6) + right * side * 1.2 + SIMD3(0, 0, 0.5)
            player = PlayerMotion(position: eyes, heading: Double(yaw) + .pi / 2)
        }
        if let before = walkingBeforeRiding {
            pitch = before.pitch
            distance = before.distance
        }
    }

    @ObservationIgnored var ownUID: UID?

    /// Where our seat is now.
    private func seatInWorld(_ riding: (vehicle: UID, seat: Int, script: VehicleScript)) -> (position: SIMD3<Double>, rotation: simd_quatd)? {
        vehicleInWorld(riding).map { riding.script.seatToWorld(riding.seat, position: $0.position, rotation: $0.rotation) }
    }

    /// Where the vehicle we ride is now.
    private func vehicleInWorld(_ riding: (vehicle: UID, seat: Int, script: VehicleScript)) -> (position: SIMD3<Double>, rotation: simd_quatd)? {
        if let boat, boat.uid == riding.vehicle { return (boat.position, boat.rotation) }
        // The rider leans into turns with the board (no kickflip: it turns under the feet).
        if let snowboard, snowboard.uid == riding.vehicle { return (snowboard.drawnPosition, snowboard.riderRotation) }
        if let car, car.uid == riding.vehicle { return (car.position, car.rotation) }
        if let bike, bike.uid == riding.vehicle { return (bike.position, bike.rotation) }
        if let hoverCar, hoverCar.uid == riding.vehicle { return (hoverCar.position, hoverCar.rotation) }
        guard let placed = renderer?.placement(of: riding.vehicle) else { return nil }
        return (placed.position, placed.rotation)
    }

    /// Where a rider's hands hold on, as the avatar renderer takes them.
    private static func hands(_ script: VehicleScript, seat: Int, position: SIMD3<Double>, rotation: simd_quatd) -> (left: SIMD3<Double>?, right: SIMD3<Double>?) {
        let h = script.handHolds(seat, position: position, rotation: rotation)
        return (h.left, h.right)
    }

    /// A frame of riding: steer the boat if we drive one, sit on our seat, and keep the camera
    /// behind, turning with the vehicle.
    private func stepRide(_ delta: TimeInterval, session: WorldSession, device: GameInput.Frame) {
        guard let riding, let origin = renderer?.origin else { return }
        let dt = min(delta, 0.1)
        if device.look != .zero {
            yaw -= Float(device.look.x * 2.2 * delta)
            pitch = min(max(pitch - Float(device.look.y * 1.6 * delta), -0.8), 1.5)
        }
        var move = walkInput + device.move
        let length = (move * move).sum().squareRoot()
        if length > 1 { move /= length }
        var travel: SIMD2<Double>?
        /// How quickly the camera swings round behind, per second.
        var follow: Float = 2
        var status: String
        if var b = boat {
            let water = Double(session.worldSettings?.terrain.waterZ ?? -4)
            b.step(dt: dt, throttle: move.x, steer: move.y, boost: running || device.run, waterZ: water,
                   ground: groundHeight, objects: renderer?.collision)
            boat = b
            renderer?.move(b.uid, position: b.position, rotation: b.rotation)
            travel = b.forwards
            let propeller = b.position + b.rotation.act(b.script.propellerPoint)
            status = b.afloat ? String(format: "%.0f km/h", simd_length(b.velocity) * 3.6)
                : String(format: "Not in the water: propeller %.1f m above the sea", propeller.z - water)
        } else if var board = snowboard {
            board.charge = chargeShown
            board.step(dt: dt, push: move.x, steer: move.y, ground: groundHeight, objects: renderer?.collision,
                       waterZ: terrain.flatMap { $0.hasWater ? Double($0.spec.waterZ) : nil })
            snowboard = board
            renderer?.move(board.uid, position: board.drawnPosition, rotation: board.boardRotation)
            // Holding Jump sinks the rider, charging on the ground only.
            if jumpHeld, board.onGround {
                jumpCharge = min(jumpCharge + dt / Self.chargeSeconds, 1)
            }
            let sink = jumpHeld && board.onGround ? 0.25 + 0.75 * jumpCharge : 0
            chargeShown += (sink - chargeShown) * (1 - exp(-(sink > chargeShown ? 10 : 18) * dt))
            if board.script.hovers {
                // Kick to push while the stick pushes on the ground; a kick under way finishes.
                let pushing = abs(move.x) > 0.2 && board.onGround && board.speed < 9 && !jumpHeld
                if pushing {
                    kickPhase = (kickPhase ?? 0) + dt / Self.kickSeconds
                } else if let k = kickPhase {
                    let next = k + dt / Self.kickSeconds
                    kickPhase = next.rounded(.down) > k.rounded(.down) ? nil : next
                }
            }
            if let hoverGlow {
                hoverGlow.place(board: board.position, along: board.along, floor: board.floorBelow, origin: origin,
                                pulse: 0.5 + 0.5 * board.bob / SnowboardMotion.bobHeight)
            }
            if let snowSpray {
                let turn = camera.orientation(relativeTo: root)
                snowSpray.update(dt, board: board, onSnow: snowSun != nil, origin: origin,
                                 right: turn.act(SIMD3(1, 0, 0)), up: turn.act(SIMD3(0, 1, 0)))
            }
            // A rider faces across the board; the camera follows the way it slides. A hoverboard
            // rides backwards too: the camera stays behind its nose.
            travel = board.script.hovers ? board.along
                : board.speed > 0.5 ? board.groundVelocity / board.speed : board.along * board.leading
            status = String(format: "%.0f km/h", board.speed * 3.6)
        } else if var c = car {
            c.step(dt: dt, throttle: move.x, steer: move.y, boost: running || device.run, ground: groundHeight, objects: renderer?.collision)
            car = c
            renderer?.move(c.uid, position: c.position, rotation: c.rotation)
            travel = c.forwards * (c.speed < -0.5 ? -1 : 1)
            status = String(format: "%.0f km/h%@", abs(c.speed) * 3.6, c.gear == 0 ? " R" : "")
        } else if var m = bike {
            m.step(dt: dt, throttle: gasHeld ? 1 : move.x, steer: move.y, boost: running || device.run, brake: brakeHeld, wheelie: wheelieHeld,
                   ground: groundHeight, objects: renderer?.collision)
            bike = m
            renderer?.move(m.uid, position: m.position, rotation: m.rotation)
            let partsState = BikeParts.State(m)
            bikeParts?.pose(partsState, on: renderer?.partsTarget(of: m.uid))
            bikeGripTurn = bikeParts?.parts.steeringTurn(partsState)
            bikeSound?.update(m, dt: dt)
            travel = m.forwards * (m.speed < -0.5 ? -1 : 1)
            // Faster on a fast bike, so the view stays down the road through bends.
            follow = 2 + Float(min(abs(m.speed), 40)) / 8
            status = String(format: "%.0f km/h%@", abs(m.speed) * 3.6, m.gear == 0 ? " R" : "")
        } else if var h = hoverCar {
            h.step(dt: dt, throttle: move.x, steer: move.y, vertical: min(max(verticalInput + device.vertical, -1), 1),
                   ground: groundHeight, objects: renderer?.collision)
            hoverCar = h
            renderer?.move(h.uid, position: h.position, rotation: h.rotation)
            travel = h.forwards
            status = String(format: "%.0f km/h", simd_length(h.velocity) * 3.6)
        } else {
            status = "Passenger seat \(riding.seat + 1)"
        }
        if let travel, device.look == .zero, simd_length(travel) > 0.5 {
            // Swing round behind as it turns, unless we're looking about.
            let behind = Float(atan2(travel.y, travel.x)) - .pi / 2 + filmSide
            let gap = remainder(behind - yaw, 2 * .pi)
            yaw += gap * min(1, Float(dt) * follow)
        }
        sinceRideStatus += delta
        if sinceRideStatus > 0.25, status != rideStatus {
            sinceRideStatus = 0
            rideStatus = status
        }
        guard let vehicle = vehicleInWorld(riding) else { return }
        let seat = riding.script.seatToWorld(riding.seat, position: vehicle.position, rotation: vehicle.rotation)
        if let uid = ownUID {
            var hands = Self.hands(riding.script, seat: riding.seat, position: vehicle.position, rotation: vehicle.rotation)
            if let turn = bikeGripTurn, riding.vehicle == bike?.uid, riding.seat < riding.script.handHolds.count {
                // Hands stay on the grips as the bars turn: each grip moved by the steering
                // bone, in the model's own (unscaled) space.
                let scale = SIMD3<Double>(session.world.objects[riding.vehicle]?.scale ?? SIMD3(repeating: 1))
                func turned(_ p: SIMD3<Double>?) -> SIMD3<Double>? {
                    guard let p, scale.x != 0, scale.y != 0, scale.z != 0 else { return nil }
                    let inModel = SIMD3<Float>(p / scale)
                    let moved = turn * SIMD4(inModel, 1)
                    return vehicle.position + vehicle.rotation.act(SIMD3<Double>(SIMD3(moved.x, moved.y, moved.z)) * scale)
                }
                let grips = riding.script.handHolds[riding.seat]
                hands = (turned(grips.left) ?? hands.left, turned(grips.right) ?? hands.right)
            }
            var stance: RiderStance?
            if let board = snowboard, !riding.script.hovers {
                stance = .snowboard(SnowboardStance(script: riding.script, size: board.size, motion: board))
            } else if let board = snowboard {
                let tuck = board.kickflipProgress.map { sin(.pi * $0) } ?? 0
                stance = .hoverboard(BoardStance(noseOnRight: board.leading > 0, kick: kickPhase,
                                     groundBelow: board.floorBelow.map { max(seat.position.z - $0, 0) } ?? riding.script.hoverHeight,
                                     tuck: tuck, charge: chargeShown))
            }
            avatars?.seat(uid, at: seat, standing: riding.script.kind == .snowboard, hands: hands, board: stance)
        }
        var eyes = seat.position + seat.rotation.act(SIMD3<Double>(0, 0, riding.script.kind == .snowboard ? PlayerMotion.eyeHeight : 0.6))
        if let board = snowboard, !board.script.hovers {
            // The view stays level and steady through a snowboard's flips, turns and leaning.
            eyes = board.position + SIMD3(0, 0, PlayerMotion.eyeHeight - 0.2 * board.crouch)
        }
        let forwards = seat.rotation.act(SIMD3<Double>(0, 1, 0))
        let heading = Float(atan2(forwards.y, forwards.x))
        session.ride(vehicle: boat?.transform(at: 0) ?? snowboard?.transform(at: 0) ?? car?.transform(at: 0) ?? bike?.transform(at: 0) ?? hoverCar?.transform(at: 0),
                     eyes: eyes, heading: heading)
        target = SIMD3<Float>(SceneSpace.toScene(eyes - origin))
        placeCamera()
    }

    /// The terrain's height, once it has loaded.
    private var groundHeight: ((Double, Double) -> Double)? {
        terrain?.groundMap.map { map in { x, y in Double(map.height(x: Float(x), y: Float(y))) } }
    }

    /// Others' vehicles and riders: each vehicle carried on along its last reported motion
    /// between updates, and each rider drawn on their seat.
    func animateVehicles(session: WorldSession) {
        guard let renderer, let avatars else { return }
        let now = session.currentGlobalTime
        for (uid, t) in session.world.objectMotion where uid != boat?.uid && uid != snowboard?.uid && uid != car?.uid && uid != bike?.uid && uid != hoverCar?.uid {
            let age = now - t.clientTime
            guard age < 3 else { continue }
            let ahead = min(max(age, 0), 0.3)
            let q = simd_quatd(vector: SIMD4<Double>(t.rotation)).normalized
            let turn = simd_quatd(angle: Double(t.angularVelocity.z) * ahead, axis: SIMD3(0, 0, 1))
            renderer.move(uid, position: t.position + SIMD3<Double>(t.linearVelocity) * ahead, rotation: turn * q)
        }
        var seatedNow: Set<UID> = []
        for (avatar, ride) in session.world.avatarVehicles where avatar != ownUID {
            guard let ob = session.world.objects[ride.vehicle], let script = VehicleScript.cached(ob.script),
                  let placed = renderer.placement(of: ride.vehicle) else { continue }
            avatars.seat(avatar, at: script.seatToWorld(Int(ride.seat), position: placed.position, rotation: placed.rotation),
                         standing: script.kind == .snowboard,
                         hands: Self.hands(script, seat: Int(ride.seat), position: placed.position, rotation: placed.rotation),
                         board: Self.stance(on: ob, script: script, motion: session.world.objectMotion[ride.vehicle]))
            seatedNow.insert(avatar)
        }
        for avatar in seatedOthers.subtracting(seatedNow) { avatars.seat(avatar, at: nil) }
        seatedOthers = seatedNow
        // Vehicles nobody moves any more (left, or summoned elsewhere) go back to where the
        // world says they are.
        let moving = Set(session.world.objectMotion.filter { now - $0.value.clientTime < 3 }.keys)
        for uid in renderer.drivenObjects where uid != riding?.vehicle && !moving.contains(uid) {
            if let ob = session.world.objects[uid] { renderer.stopDriving(uid, at: ob) }
        }
    }

    /// How someone else stands on the board `ob`, if it is one.
    private static func stance(on ob: WorldObject, script: VehicleScript, motion: ObjectPhysicsTransform?) -> RiderStance? {
        guard script.kind == .snowboard else { return nil }
        if script.hovers { return .hoverboard(BoardStance(groundBelow: script.hoverHeight + 0.02)) }
        return .snowboard(SnowboardStance(script: script, size: BoardSize(ob, script: script) ?? BoardSize(), othersMotion: motion))
    }

    /// After following a link: our eyes at `eye` if walking, and facing `heading` (radians
    /// from the x axis) if the link gives one.
    /// Teleports to stand on the ground at `point` (the world's x and y), while walking.
    func teleport(toGround point: SIMD2<Double>) {
        let ground = terrain?.groundMap.map { Double($0.height(x: Float(point.x), y: Float(point.y))) } ?? 0
        teleport(to: SIMD3(point.x, point.y, ground + AvatarRenderer.eyeHeight + 0.2), heading: nil)
    }

    func teleport(to eye: SIMD3<Double>?, heading: Double?) {
        if let heading { yaw = Float(heading) - .pi / 2 }
        guard let eye, player != nil else { return }
        var p = PlayerMotion(position: eye, heading: Double(yaw) + .pi / 2)
        p.flying = flying
        player = p
    }

    /// The object under `point` in a view of `size`, along the camera's ray through it.
    func object(at point: CGPoint, in size: CGSize) -> UID? {
        guard let renderer, size.width > 0, size.height > 0 else { return nil }
        let tanHalf = tan(Float(camera.camera.fieldOfViewInDegrees) * .pi / 360)
        let x = (2 * Float(point.x / size.width) - 1) * tanHalf * Float(size.width / size.height)
        let y = (1 - 2 * Float(point.y / size.height)) * tanHalf
        let direction = camera.orientation(relativeTo: nil).act(simd_normalize(SIMD3<Float>(x, y, -1)))
        let from = SceneSpace.fromScene(SIMD3<Double>(camera.position(relativeTo: nil))) + renderer.origin
        return renderer.collision.raycast(from: from, direction: SceneSpace.fromScene(SIMD3<Double>(direction)))?.uid
    }

    func setFirstPerson(_ on: Bool) {
        firstPerson = on
        avatars?.hidesOwn = on
        // Level in first person; the usual tilt over the avatar behind it.
        pitch = on ? 0 : Self.walkingPitch
        placeCamera()
    }

    func setSelfie(_ on: Bool) {
        guard on != selfie else { return }
        if on {
            beforeSelfie = (pitch, distance, firstPerson)
            if firstPerson { setFirstPerson(false) }
            pitch = 0.08
            distance = 1.6
        } else if let before = beforeSelfie {
            pitch = before.pitch
            distance = before.distance
            if before.firstPerson { setFirstPerson(true) }
        }
        selfie = on
        placeCamera()
    }

    func setFlying(_ on: Bool) {
        flying = on
        verticalInput = 0
        player?.flying = on
    }

    /// Moves our avatar a frame on, as the camera turns it (the camera's yaw is a quarter
    /// turn from the heading), and keeps the camera behind it.
    func stepWalk(_ delta: TimeInterval, session: WorldSession) {
        ownUID = session.handshake?.clientAvatarUID
        // A game controller or keyboard, as on desktop.
        guard player != nil else { return }
        let device = FilmRunner.shared?.frame(delta, scene: self) ?? gameInput.read()
        if riding != nil {
            stepRide(delta, session: session, device: device)
            return
        }
        guard var p = player, let origin = renderer?.origin else { return }
        if device.toggleFly { setFlying(!flying) }
        if device.toggleView { setFirstPerson(!firstPerson) }
        if device.jump { p.jump() }
        if device.look != .zero {
            yaw -= Float(device.look.x * 2.2 * delta)
            pitch = min(max(pitch - Float(device.look.y * 1.6 * delta), firstPerson ? -1.5 : -0.8), 1.5)
        }
        p.flying = flying
        // Standing on something that moved this frame (a monorail carriage): go with it.
        if !flying, let on = p.standingOn, let moved = renderer?.pathMoves[on] {
            p.carry(moved.carry, turn: moved.yaw)
            yaw += Float(moved.yaw)
        }
        var move = walkInput + device.move
        let length = (move * move).sum().squareRoot()
        if length > 1 { move /= length }
        p.heading = Double(yaw) + .pi / 2
        // In first person, where we look; behind the avatar, level at the walking camera's own
        // tilt, so lowering the camera flies upwards.
        p.pitch = Double(firstPerson ? -pitch : Self.walkingPitch - pitch)
        let surroundings = terrain?.groundMap.map { map in
            PlayerMotion.Surroundings(groundHeight: { x, y in Double(map.height(x: Float(x), y: Float(y))) },
                                      objects: renderer?.collision)
        }
        // A long frame moves us a tenth of a second at most, so a stall can't carry us through
        // a wall. A benchmark's flight makes up the rest in further steps: otherwise a build
        // that stalls less flies further, and two runs are compared in different places.
        var left = benchmark?.phase == .fly ? min(delta, 1) : min(delta, 0.1)
        repeat {
            p.step(dt: min(left, 0.1), move: move, run: running || device.run,
                   vertical: min(max(verticalInput + device.vertical, -1), 1), surroundings: surroundings)
            left -= 0.1
        } while left > 0
        // Let go of the triangles of buildings left far behind, now and then.
        sinceCollisionTidy += delta
        if sinceCollisionTidy > 5 {
            sinceCollisionTidy = 0
            renderer?.collision.forget(farFrom: p.feet)
        }
        player = p
        let heading = Float(p.heading)
        if let uid = session.handshake?.clientAvatarUID {
            avatars?.placeOwn(uid, position: p.position, heading: heading, animState: p.animState)
        }
        session.walk(to: p.position, heading: heading, animState: p.animState)
        session.touched(p.touched)
        target = SIMD3<Float>(SceneSpace.toScene(p.position - origin))
        placeCamera()
    }

    init() {
        camera.camera.near = 0.1
        // Far enough to see the sky dome and the hills in front of it.
        camera.camera.far = Self.skyRadius * 2
        camera.camera.fieldOfViewInDegrees = 60
        root.addChild(camera)

        root.addChild(sun)
        root.addChild(skyLight)
        addSkyDome()
        setSun(theta: WorldSettings().sunTheta, phi: WorldSettings().sunPhi)
        applyLighting()

        placeCamera()
    }

    /// Shows the objects around `focus`. The first call fixes the scene's origin there; a new
    /// connection (a new loader) starts the scene again.
    ///
    /// `objects` is read again at each pass over the objects rather than kept: a kept copy of
    /// the session's dictionary made every incoming object change copy all of it (thousands of
    /// objects, several times a second, on the main thread).
    func show(objects: @escaping @MainActor () -> [UID: WorldObject],
              chunks: @escaping @MainActor () -> [SIMD3<Int32>: LODChunk] = { [:] },
              focus: SIMD3<Double>, loader: ResourceLoader, urls: ObjectDependencies.Options,
              revision: Int? = nil) {
        // Whether the objects, the chunks or the focus changed since the last call (unknown
        // without a revision: then they may have).
        let changed = revision == nil || revision != shownRevision || focus != lastFocus || renderer == nil
            || renderer?.loader !== loader
        shownRevision = revision
        if let old = renderer, old.loader !== loader {
            old.removeAll()
            old.root.removeFromParent()
            avatars?.removeAll()
            avatars?.root.removeFromParent()
            avatars = nil
            ground?.removeFromParent()
            terrain?.removeAll()
            terrain = nil
            renderer = nil
        }
        if renderer == nil {
            // The Simulator's Metal allows fewer buffer bindings than a device, and RealityKit's
            // pipeline for the lightmap shader graph needs more ("only 31 buffers are supported
            // in the simulator but 33 were used"), so lightmaps are off there.
            #if targetEnvironment(simulator)
            let lightmaps = false
            #else
            let lightmaps = true
            #endif
            var options = WorldRenderer.Options(drawDistance: budget.distance, maxObjects: Int(budget.objects), urls: urls)
            options.chunkDistance = budget.chunkDistance
            // The far city is drawn unlit, with the light mixed into its colours as it loads
            // (as the sun stands then): cheaper per pixel, and on the phone it looked the same
            // as lit (Dec 8). `-SubstrataChunkBaked NO` draws it lit, as before.
            if UserDefaults.standard.object(forKey: "SubstrataChunkBaked") == nil
                || UserDefaults.standard.bool(forKey: "SubstrataChunkBaked") {
                let angles = sunAngles ?? (WorldSettings().sunTheta, WorldSettings().sunPhi)
                options.chunkBakedSun = SkyLighting.sunDirection(theta: angles.0, phi: angles.1)
            }
            // Baked light (`BakedLightMode`): each object's shades are worked out as it loads,
            // from the sun as it stands now, and drawn when the phone is warm and slow.
            if BakedLightMode.current != .off {
                let angles = sunAngles ?? (WorldSettings().sunTheta, WorldSettings().sunPhi)
                options.bakedLightSun = SceneSpace.toScene(SkyLighting.sunDirection(theta: angles.0, phi: angles.1))
                BenchmarkLog.note("baked light \(BakedLightMode.current)")
            }
            // `-SubstrataChunkCoarse 0` draws every far chunk in full, to compare; another
            // number is how far off (in metres) chunks change to their thinned-out triangles.
            if UserDefaults.standard.object(forKey: "SubstrataChunkCoarse") != nil {
                options.chunkCoarseDistance = UserDefaults.standard.double(forKey: "SubstrataChunkCoarse")
            }
            if UserDefaults.standard.object(forKey: "SubstrataChunkCoarseKeep") != nil {
                options.chunkCoarseKeep = UserDefaults.standard.float(forKey: "SubstrataChunkCoarseKeep")
            }
            // For device measurements: `-SubstrataMinShadowSize 4 -SubstrataShadowDistance 60`
            // on the command line changes which objects cast shadows.
            let defaults = UserDefaults.standard
            if defaults.object(forKey: "SubstrataMinShadowSize") != nil {
                options.minShadowSize = defaults.float(forKey: "SubstrataMinShadowSize")
            }
            if defaults.object(forKey: "SubstrataShadowDistance") != nil {
                options.shadowDistance = defaults.double(forKey: "SubstrataShadowDistance")
            }
            // `-SubstrataHideObjects 148722,206219` leaves those objects out, to find which ones
            // make a view slow.
            options.hiddenObjects = Set((defaults.string(forKey: "SubstrataHideObjects") ?? "")
                .split(separator: ",").compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }.map(UID.init))
            // `-SubstrataLODChunks NO` draws every object one by one, without the server's
            // merged far-away models, to compare.
            if defaults.object(forKey: "SubstrataLODChunks") != nil {
                options.chunks = defaults.bool(forKey: "SubstrataLODChunks")
            }
            if WorldRenderer.minObjectLODLevel != -1 {
                BenchmarkLog.note("nearest object level \(WorldRenderer.minObjectLODLevel) (-SubstrataMinObjectLOD)")
            }
            if ModelSource.maxObjectTextureSide > 0 {
                BenchmarkLog.note("object pictures capped at \(ModelSource.maxObjectTextureSide) px (-SubstrataObjectTextureSide)")
            }
            let renderer = WorldRenderer(loader: loader, options: options, origin: focus, lightmaps: lightmaps)
            renderer.imageBasedLight = skyLight
            // A far square's objects give way once its chunk model is ready.
            renderer.onChunksLoaded = { [weak self] in self?.scheduleObjectsUpdate() }
            root.addChild(renderer.root)
            self.renderer = renderer
            renderer.snowSun = snowSun
            renderer.bakedLightActive = BakedLightMode.current == .always
                || (BakedLightMode.current == .automatic && adaptiveScale.cheapLight)
            // `-SubstrataAvatars NO` draws nobody, our own avatar included, and loads none of
            // their models or pictures: to measure what the people in a world cost.
            if UserDefaults.standard.object(forKey: "SubstrataAvatars") == nil || UserDefaults.standard.bool(forKey: "SubstrataAvatars") {
                let avatars = AvatarRenderer(origin: focus, loader: loader, basisTextures: options.urls.basisTextures)
                avatars.onNote = { BenchmarkLog.note($0) }
                root.addChild(avatars.root)
                self.avatars = avatars
            } else {
                BenchmarkLog.note("avatars off (-SubstrataAvatars NO)")
            }
            applyLighting()
            addGround(origin: focus)
        }
        if statsTask == nil { startStats() }
        objectsSource = objects
        chunksSource = chunks
        lastFocus = focus
        if let origin = renderer?.origin {
            target = SIMD3<Float>(SceneSpace.toScene(focus - origin))
            placeSun()
        }
        // The objects may have changed even if the camera hasn't moved. The session reports
        // changes up to four times a second and avatars move all the time, so a full pass over
        // the objects runs at most twice a second; the camera is still placed at once.
        //
        // When neither the objects, the chunks nor the focus changed (someone else walking
        // about brings us here too), the pass runs only every few seconds, as a safety net:
        // at the world centre it looks through ~22,000 objects and ~3,750 shown ones on the
        // main thread, 6 to 11 ms, which twice a second made slow frames while standing still.
        placeCamera()
        if !changed, let last = lastObjectsUpdate, ContinuousClock().now - last < Self.idleObjectsUpdateInterval { return }
        scheduleObjectsUpdate()
    }

    @ObservationIgnored private var objectsUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var lastObjectsUpdate: ContinuousClock.Instant?
    static let objectsUpdateInterval: Duration = .milliseconds(500)
    /// How often the pass runs when nothing it looks at has changed.
    static let idleObjectsUpdateInterval: Duration = .seconds(3)
    @ObservationIgnored private var shownRevision: Int?

    private func scheduleObjectsUpdate() {
        guard objectsUpdateTask == nil else { return }
        let clock = ContinuousClock()
        let wait = lastObjectsUpdate.map { max(.zero, Self.objectsUpdateInterval - (clock.now - $0)) } ?? .zero
        objectsUpdateTask = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, !Task.isCancelled else { return }
            self.objectsUpdateTask = nil
            self.lastObjectsUpdate = clock.now
            self.lastLODCamera = nil
            self.renderer?.setChunks(self.chunksSource())
            self.updateRenderer()
        }
    }

    @ObservationIgnored private var target: SIMD3<Float> = .zero
    @ObservationIgnored private var towardsSun = SIMD3<Float>(0, 1, 0)
    @ObservationIgnored private var objectsSource: @MainActor () -> [UID: WorldObject] = { [:] }
    @ObservationIgnored private var chunksSource: @MainActor () -> [SIMD3<Int32>: LODChunk] = { [:] }
    @ObservationIgnored private var lastFocus: SIMD3<Double> = .zero
    /// Where the camera was, in world coordinates, when levels of detail were last chosen.
    @ObservationIgnored private var lastLODCamera: SIMD3<Double>?

    /// The camera in world coordinates (Z up).
    private var cameraWorldPosition: SIMD3<Double>? {
        guard let origin = renderer?.origin else { return nil }
        return origin + SceneSpace.fromScene(SIMD3<Double>(camera.position(relativeTo: nil)))
    }

    /// Chooses levels of detail from where the camera is. Orbiting and zooming call this on
    /// every change, so it only does the work once the camera has moved far enough to change
    /// what is drawn.
    ///
    /// Nothing drawn depends on the camera's angle, only on how far it is from the focus point (`WorldRenderer.steadyLODDistance`), so
    /// turning round the focus does no work at all. Before, a full pass over up to 1,500
    /// objects ran on the main thread every 3 m of orbit, about three times a second at 30 m,
    /// which looked like the cause of orbit hitches (it wasn't: that was one heavy model).
    private func updateRenderer() {
        guard let renderer, let eye = cameraWorldPosition else { return }
        if let last = lastLODCamera {
            func radius(_ p: SIMD3<Double>) -> Double {
                let d = p - lastFocus
                return (d * d).sum().squareRoot()
            }
            if abs(radius(eye) - radius(last)) < Self.lodRadiusStep(radius(last)) { return }
        }
        lastLODCamera = eye
        renderer.update(objects: objectsSource(), focus: lastFocus, camera: eye, live: objectsSource)
    }

    /// How far the camera's distance from the focus has to change, in metres, before levels of
    /// detail are chosen again: 3 m, or a tenth of the distance when further out, since a
    /// level only changes when an object looks a good deal bigger or smaller.
    static func lodRadiusStep(_ radius: Double) -> Double { max(3, radius * 0.1) }

    /// Points the sun as the world's settings say (`SkyLighting.sunDirection`).
    func setSun(theta: Float, phi: Float) {
        if let a = sunAngles, a.theta == theta, a.phi == phi { return }
        sunAngles = (theta, phi)
        towardsSun = SceneSpace.toScene(SkyLighting.sunDirection(theta: theta, phi: phi))
        placeSun()
        updateSnowCover()
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "SubstrataClouds") == nil || defaults.bool(forKey: "SubstrataClouds") {
            skyDome?.paint(towardsSun: SkyLighting.sunDirection(theta: theta, phi: phi))
        }
        // The ground's bounce light depends on how high the sun is.
        skyImage = Self.makeSkyEnvironment(palette: .light(sunLux: lighting.sun, sunUp: towardsSun.y, bounce: lighting.groundBounce))
        applyLighting()
    }

    /// Keeps the sun over the focus point, so a fixed shadow box stays centred on it.
    private func placeSun() {
        sun.look(at: target, from: target + towardsSun * Self.sunHeight, relativeTo: nil)
    }

    private static let sunHeight: Float = 300
    /// The side of the fixed shadow box, in metres. Objects cast shadows within 60 m of the
    /// focus (`WorldRenderer.Options.shadowDistance`), and their shadows reach a little further.
    private static let shadowBoxSize: Float = 200

    private var sunShadow: DirectionalLightComponent.Shadow? {
        guard lighting.shadows else { return nil }
        // A fixed box around the focus point. Left to fit what the camera sees, RealityKit
        // refits it as the camera turns, which makes shadow edges flicker while orbiting.
        var shadow = DirectionalLightComponent.Shadow(maximumDistance: 120, depthBias: 2)
        shadow.shadowProjection = .fixed(zNear: 1, zFar: Self.sunHeight * 2, orthographicScale: Self.shadowBoxSize)
        return shadow
    }

    private func applyLighting() {
        sun.light.intensity = lighting.sun
        sun.shadow = sunShadow
        if lighting.skyLightOn {
            if let sky = skyImage {
                skyLight.components.set(ImageBasedLightComponent(source: .single(sky), intensityExponent: lighting.sky))
            }
        } else {
            skyLight.components.remove(ImageBasedLightComponent.self)
        }
        guard let renderer else { return }
        renderer.lightmapBrightness = lighting.lightmap
    }


    /// The sky: a dome far beyond the hills, with clouds once they are painted (`SkyDome`).
    /// `-SubstrataClouds NO` leaves it a plain colour.
    private func addSkyDome() {
        guard let dome = try? SkyDome(radius: Self.skyRadius) else { return }
        root.addChild(dome.entity)
        dome.onPainted = { [weak self] sky in
            self?.skyReflection = sky
            self?.terrain?.reflect(sky: sky)
        }
        skyDome = dome
    }

    /// Metres. Beyond the far end of the main world's terrain, and inside the camera's reach.
    private static let skyRadius: Float = 20_000

    static func makeSkyEnvironment(palette: SkyLighting.Palette) -> EnvironmentResource? {
        let height = 256, width = height * 2
        // BGRX: RealityKit converts the image through a pixel buffer, which rejects RGBA
        // ("CVPixelBufferCreate returned err -6680 ... pixel format RGBA").
        var pixels = SkyLighting.skyImage(height: height, palette: palette)
        for i in stride(from: 0, to: pixels.count, by: 4) { pixels.swapAt(i, i + 2) }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return try? EnvironmentResource(equirectangular: image)
    }

    func placeCamera() {
        // In a selfie the camera goes round to the front, facing back at us.
        let lookYaw = selfie && player != nil ? yaw + .pi : yaw
        let direction = SIMD3(cos(pitch) * sin(lookYaw), sin(pitch), cos(pitch) * cos(lookYaw))
        if firstPerson && player != nil {
            // From the eyes, looking the way the camera behind would.
            camera.look(at: target - direction, from: target, relativeTo: nil)
        } else {
            camera.look(at: target, from: target + direction * distance, relativeTo: nil)
        }
        updateRenderer()
    }

    /// Draws the world's ground and water (`TerrainRenderer`) and keeps its finer levels round
    /// the focus. `-SubstrataTerrain NO` leaves it out, to measure what it costs.
    func showTerrain(_ spec: WorldSettings.Terrain, loader: ResourceLoader, focus: SIMD3<Double>) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "SubstrataTerrain") == nil || defaults.bool(forKey: "SubstrataTerrain"),
              let renderer else { return }
        let point = SIMD2(focus.x, focus.y)
        if let terrain, terrain.spec == spec {
            terrain.update(focus: point)
            return
        }
        terrain?.removeAll()
        let made = TerrainRenderer(spec: spec, loader: loader, origin: renderer.origin, imageBasedLight: skyLight)
        made.onShown = { [weak self] in self?.ground?.isEnabled = false }
        made.onLoaded = { [weak self, weak made] in
            guard let self, let made, let map = made.groundMap else { return }
            self.showTrees(map: map, loader: loader)
        }
        if let skyReflection { made.reflect(sky: skyReflection) }
        made.snowSun = snowSun
        ground?.isEnabled = true
        root.addChild(made.root)
        terrain = made
        made.load(focus: point)
    }

    /// The main world's ground is the plane z = 0.
    private func addGround(origin: SIMD3<Double>) {
        let material = SimpleMaterial(color: UIColor(red: 0.36, green: 0.45, blue: 0.3, alpha: 1), roughness: 0.95, isMetallic: false)
        let plane = ModelEntity(mesh: .generatePlane(width: 6000, depth: 6000), materials: [material])
        plane.components.set(ImageBasedLightReceiverComponent(imageBasedLight: skyLight))
        plane.position = SIMD3(0, Float(-origin.z) - 0.01, 0)
        root.addChild(plane)
        ground = plane
    }

    private func startStats() {
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if let s = self.renderer?.stats, s != self.stats { self.stats = s }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Lets go of the objects, avatars and ground, to free their memory; the next `show`
    /// loads them again.
    // MARK: - Rain and snow

    /// The connected world's precipitation, when its settings switch it on (upstream
    /// `WorldSettings::PRECIPITATION_ENABLED_FLAG`).
    var worldPrecipitation: ParticleParams? {
        didSet { if worldPrecipitation != oldValue { updatePrecipitation() } }
    }
    @ObservationIgnored private var precipitation: PrecipitationRenderer?

    /// What to draw: the world's own, or with `.always` upstream's default light snow where
    /// the world has none, so it can be seen before a world switches it on.
    private var wantedPrecipitation: ParticleParams? {
        switch debug.precipitation {
        case .off: nil
        case .world: worldPrecipitation
        case .always: worldPrecipitation ?? .lightSnow
        }
    }

    private func updatePrecipitation() {
        let wanted = wantedPrecipitation
        if precipitation?.params == wanted { return }
        precipitation?.entity.removeFromParent()
        precipitation = nil
        guard let wanted else { return }
        do {
            // `-SubstrataSnowSize 2.5` tries another flake size on the phone.
            let size = UserDefaults.standard.object(forKey: "SubstrataSnowSize") == nil
                ? PrecipitationBudget.sizeScale : min(max(UserDefaults.standard.float(forKey: "SubstrataSnowSize"), 0.1), 10)
            // `-SubstrataSnowGPU NO` moves the flakes on the main thread, as at first, to compare.
            let gpu = UserDefaults.standard.object(forKey: "SubstrataSnowGPU") == nil || UserDefaults.standard.bool(forKey: "SubstrataSnowGPU")
            let made = try PrecipitationRenderer(params: wanted, centre: camera.position(relativeTo: root), sizeScale: size, useGPU: gpu)
            root.addChild(made.entity)
            precipitation = made
            BenchmarkLog.note("precipitation: \(made.field.count) particles in a \(Int(made.field.halfWidth * 2)) m cube, \(made.sizeScale)x size, \(made.onGPU ? "on the GPU" : "on the main thread") (world asks for \(wanted.particleCount) in \(Int(wanted.emitRadius * 2)) m)")
        } catch {
            BenchmarkLog.note("precipitation failed: \(error)")
        }
    }

    /// Moves the rain or snow on, round the camera. Half of it is drawn while the phone is warm.
    func stepPrecipitation(_ delta: TimeInterval) {
        guard let precipitation else { return }
        precipitation.update(Float(delta), camera: camera.position(relativeTo: root), orientation: camera.orientation(relativeTo: root),
                             share: hot ? PrecipitationBudget.warmShare : 1)
    }

    // MARK: - Snow on the ground

    /// Whether the connected world has snow lying on what faces up (upstream
    /// `WorldSettings::SNOW_COVER_FLAG`).
    var worldSnowCover = false {
        didSet { if worldSnowCover != oldValue { updateSnowCover() } }
    }

    /// The way to the sun for lighting the snow, or nil when there is to be none.
    private var snowSun: SIMD3<Float>? {
        switch debug.snowCover {
        case .off: nil
        case .world: worldSnowCover ? towardsSun : nil
        case .always: towardsSun
        }
    }

    private func updateSnowCover() {
        renderer?.snowSun = snowSun
        terrain?.snowSun = snowSun
    }

    // MARK: - Trees

    @ObservationIgnored private var trees: TreeRenderer?
    /// What the trees draw, for the stats overlay; nil without trees.
    private(set) var treeStats: TreeRenderer.Stats?
    @ObservationIgnored private var treeClock = ContinuousClock().now
    @ObservationIgnored private var treesNoted = false

    /// The ground's maps and the loader, kept so trees switched on in Tuning can be made then.
    @ObservationIgnored private var treeSource: (TerrainMap, ResourceLoader)?
    @ObservationIgnored private var treesTask: Task<Void, Never>?
    /// Finds the parcel at a point, for naming where the parks are in the log.
    @ObservationIgnored var parcelAt: @MainActor (SIMD2<Double>) -> UInt32? = { _ in nil }

    /// Scatters the world's trees over the ground (`TreeRenderer`), once the ground's maps
    /// have loaded. With `-SubstrataTrees NO` nothing is made until the Tuning switch.
    private func showTrees(map: TerrainMap, loader: ResourceLoader) {
        treeSource = (map, loader)
        treesTask?.cancel()
        trees?.removeAll()
        trees = nil
        guard debug.trees else { return }
        treesTask = Task { [weak self] in
            do {
                // The model and pictures are made once per run of the app, off the main thread.
                let assets = try await TreeRenderer.Assets.load()
                guard let self, !Task.isCancelled, let renderer = self.renderer else { return }
                let made = TreeRenderer(map: map, origin: renderer.origin, imageBasedLight: self.skyLight, loader: loader, assets: assets)
                made.root.isEnabled = self.debug.trees
                self.root.addChild(made.root)
                self.trees = made
                self.treesNoted = false
                self.parksNoted = 0
                BenchmarkLog.note("trees: models within \(Int(made.coolReach.near)) m, pictures to \(Int(made.coolReach.far)) m (warm \(Int(made.warmReach.near)) / \(Int(made.warmReach.far)) m)")
            } catch {
                BenchmarkLog.note("trees failed: \(error)")
            }
        }
    }

    @ObservationIgnored private var parksNoted = 0

    /// Keeps the trees round the camera, and the park mask up to date with the park objects.
    func stepTrees() {
        guard let trees, debug.trees, let renderer, let eye = cameraWorldPosition else { return }
        let now = (ContinuousClock().now - treeClock) / .seconds(1)
        trees.updateParks(objectsSource(), now: now)
        let sun = sunAngles.map { SkyLighting.sunDirection(theta: $0.theta, phi: $0.phi) } ?? SIMD3<Float>(0, 0, 1)
        trees.update(camera: eye, towardsSun: sun, hot: hot, unlit: renderer.bakedLightActive)
        let s = trees.stats
        if treeStats != s {
            let previous = treeStats
            let modelsBefore = previous?.models ?? 0
            treeStats = s
            // Once something is drawn, and again when the first models appear (parks arrive
            // after the first rebuild).
            if (!treesNoted && s.pictures + s.models > 0) || (treesNoted && s.models > 0 && modelsBefore == 0) {
                treesNoted = true
                let nearest = s.nearestTree.map { "\(Int($0)) m" } ?? "none"
                BenchmarkLog.note("trees drawn: \(s.models) models, \(s.pictures) pictures, \(s.chunks) chunks, \(s.parks) parks, nearest tree \(nearest)")
            }
            if s.parkChanges != (previous?.parkChanges ?? 0) {
                BenchmarkLog.note("trees: park mask changed, scattered again (\(s.parkChanges) times), \(s.parks) parks")
            }
            if s.parks != parksNoted {
                parksNoted = s.parks
                let list = s.parkCentres.prefix(12).map { c in
                    "(\(Int(c.x)), \(Int(c.y)))" + (parcelAt(SIMD2(Double(c.x), Double(c.y))).map { " parcel \($0)" } ?? "")
                }
                BenchmarkLog.note("parks: \(s.parks), nearest the origin first: \(list.joined(separator: ", "))")
            }
        }
    }

    func unload() {
        treesTask?.cancel()
        trees?.removeAll()
        trees = nil
        treeStats = nil
        objectsUpdateTask?.cancel()
        objectsUpdateTask = nil
        renderer?.removeAll()
        renderer?.root.removeFromParent()
        renderer = nil
        avatars?.removeAll()
        avatars?.root.removeFromParent()
        avatars = nil
        ground?.removeFromParent()
        ground = nil
        terrain?.removeAll()
        terrain?.root.removeFromParent()
        terrain = nil
        lastLODCamera = nil
        avatarCount = 0
    }

    func stopStats() {
        statsTask?.cancel()
        statsTask = nil
    }
}
#else
/// The 3D view comes to Vision Pro in Phase 10, as a volume and an immersive space.
struct World3DView: View {
    var playMode = false
    var waitsForLogin = false
    var openMenu: (() -> Void)?
    var reportLoading: ((LoadingProgress) -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label("3D view", systemImage: "cube")
        } description: {
            Text("On Vision Pro the world will open in a volume or an immersive space. That comes in a later phase.")
        } actions: {
            if let openMenu { Button("Menu", action: openMenu) }
        }
            .navigationTitle("3D View")
    }
}
#endif

/// A vehicle we tapped, offered to ride.
struct RideOffer: Equatable {
    var uid: UID
    var kind: VehicleScript.Kind
    /// Whether we would take the driver's seat (it's free).
    var drives: Bool
    /// A hoverboard: a snowboard that floats.
    var hovers = false

    var button: String {
        guard drives else { return "Ride as Passenger" }
        return kind == .bike || kind == .snowboard ? "Ride" : "Drive"
    }

    var name: String {
        switch kind {
        case .boat: "boat"
        case .hoverCar: "hover car"
        case .bike: "bike"
        case .car: "car"
        case .snowboard: hovers ? "hoverboard" : "snowboard"
        }
    }
}
