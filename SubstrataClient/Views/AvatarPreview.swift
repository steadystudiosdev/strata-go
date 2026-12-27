import SwiftUI
import SubstrataProtocol
import SubstrataAssets
import SubstrataRender

#if os(iOS)
import RealityKit

/// A turning 3D preview of an avatar, as the desktop client's Avatar Settings shows one:
/// the avatar stands in sunlight, plays its idle animation (or a gesture) and slowly turns.
/// Drag sideways to turn it by hand; it carries on turning a moment after you let go.
///
/// It draws with the world's own `AvatarRenderer`, so the preview is the avatar exactly as
/// others will see it (models, colours, textures and animations), without a name tag.
struct AvatarPreview: View {
    let settings: AvatarSettings
    /// Where a chosen model and its textures come from (the session's cache and server).
    let loader: ResourceLoader?
    /// A gesture to play, or nil for standing idle.
    var gesture: AvatarGesture?

    @State private var stage = AvatarPreviewStage()
    @State private var dragStart: Float?

    var body: some View {
        RealityView { content in
            content.camera = .virtual
            stage.start(loader: loader)
            // Coming back to the page, the scene may still hang off the last view's content.
            stage.root.removeFromParent()
            content.add(stage.root)
            stage.frames = content.subscribe(to: SceneEvents.Update.self) { [stage] event in
                let delta = event.deltaTime
                MainActor.assumeIsolated { stage.step(delta) }
            }
            stage.show(settings, gesture: gesture)
        }
        .onChange(of: settings) { _, new in stage.show(new, gesture: gesture) }
        .onChange(of: gesture) { _, new in stage.show(settings, gesture: new) }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStart == nil { dragStart = stage.yaw }
                    stage.hold(yaw: (dragStart ?? 0) + Float(value.translation.width) * 0.012)
                }
                .onEnded { _ in
                    dragStart = nil
                    stage.release()
                }
        )
        .onDisappear { stage.stop() }
        .accessibilityLabel("Avatar preview")
        .accessibilityHint("Drag sideways to turn the avatar.")
    }
}

/// The preview's scene: one avatar, a camera, a sun and the sky's light.
@MainActor
final class AvatarPreviewStage {
    let root = Entity()
    var frames: EventSubscription?
    private(set) var yaw: Float = 0.5
    private var avatars: AvatarRenderer?
    private let turntable = Entity()
    private let camera = PerspectiveCamera()
    private let sun = DirectionalLight()
    private let skyLight = Entity()
    /// Seconds until it turns by itself again after being dragged.
    private var heldFor: Double = 0
    private var holding = false
    private var sinceLit: Double = 0
    private static let uid = UID(1)
    /// Degrees a second it turns by itself.
    private static let spinSpeed: Float = 0.45

    func start(loader: ResourceLoader?) {
        guard avatars == nil else { return }
        let avatars = AvatarRenderer(origin: .zero, loader: loader, showsNames: false, fetchesGestures: false)
        // Kept at full size, as our own avatar is in the world.
        avatars.own = Self.uid
        turntable.addChild(avatars.root)
        root.addChild(turntable)
        self.avatars = avatars

        camera.camera.fieldOfViewInDegrees = 30
        camera.look(at: SIMD3(0, 0.95, 0), from: SIMD3(0, 1.25, 4.4), relativeTo: nil)
        root.addChild(camera)

        sun.light.intensity = 4000
        sun.look(at: .zero, from: SIMD3(1.5, 3, 2.5), relativeTo: nil)
        root.addChild(sun)

        if let sky = World3DScene.makeSkyEnvironment(palette: .light(sunLux: 4000, sunUp: 0.75)) {
            skyLight.components.set(ImageBasedLightComponent(source: .single(sky), intensityExponent: 0))
            root.addChild(skyLight)
        }
        turntable.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
    }

    /// Shows these settings: the avatar stands at the origin, facing the camera.
    func show(_ settings: AvatarSettings, gesture: AvatarGesture?) {
        guard let avatars else { return }
        // An avatar's position is its eyes, 1.67 m above its feet; Substrata is z up.
        // Heading (rotation z) 0 faces Substrata's +x; a quarter turn faces the camera.
        let avatar = Avatar(uid: Self.uid, name: "", position: SIMD3(0, 0, AvatarRenderer.eyeHeight),
                            rotation: SIMD3(0, 0, .pi / 2), settings: settings)
        var playing = gesture
        playing?.startGlobalTime = ProcessInfo.processInfo.systemUptime
        avatars.update([Self.uid: avatar], gestures: playing.map { [Self.uid: $0] } ?? [:],
                       globalTime: ProcessInfo.processInfo.systemUptime)
        sinceLit = 1
    }

    func step(_ delta: Double) {
        avatars?.animate(deltaTime: delta, viewer: camera.position)
        if !holding {
            if heldFor > 0 {
                heldFor -= delta
            } else {
                yaw += Float(delta) * Self.spinSpeed
                turntable.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
            }
        }
        // Models arrive while loading: light each as it appears.
        sinceLit += delta
        if sinceLit >= 0.5 {
            sinceLit = 0
            light(turntable)
        }
    }

    func hold(yaw: Float) {
        holding = true
        self.yaw = yaw
        turntable.orientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
    }

    func release() {
        holding = false
        heldFor = 2
    }

    func stop() {
        frames?.cancel()
        frames = nil
        avatars?.removeAll()
    }

    private func light(_ entity: Entity) {
        if entity is ModelEntity, entity.components[ImageBasedLightReceiverComponent.self] == nil {
            entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: skyLight))
        }
        for child in entity.children { light(child) }
    }
}

#else
/// The turning preview comes to Vision Pro with its 3D view (Phase 10); until then, the name.
struct AvatarPreview: View {
    let settings: AvatarSettings
    let loader: ResourceLoader?
    var gesture: AvatarGesture?

    var body: some View {
        Image(systemName: "person.fill")
            .font(.system(size: 80))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
