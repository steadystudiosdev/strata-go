#if canImport(RealityKit)
import CoreGraphics
import CoreText
import Foundation
import RealityKit
import SubstrataAssets
import SubstrataProtocol
import simd

/// Draws everyone in the world with their own avatar model (the default xbot, or the model
/// they chose, such as a VRM the server converted), skinned and animated, with a name tag
/// over its head, gliding between transform updates. Until a model has loaded, a simple
/// stand-in figure of the same size stands in its place.
@MainActor
public final class AvatarRenderer {
    public let root = Entity()
    /// The world position at the scene's origin, as `WorldRenderer.origin`.
    public let origin: SIMD3<Double>

    /// Upstream's eye height: an avatar's position is its eyes, 1.67 m above its feet.
    public nonisolated static let eyeHeight: Double = 1.67

    private let loader: ResourceLoader?
    private let textures: ModelSource?
    private let basisTextures: Bool

    private struct Shown {
        let entity: Entity
        var motion: AvatarMotion
        var name: String
        /// A bot (AI avatar): its tag has a robot face after the name.
        var isBot: Bool
        var tag: Entity
        var settings: AvatarSettings
        /// The model drawn now, once one has loaded (else the stand-in figure is showing).
        var modelKey: String?
        var model: ModelEntity?
        var skinned: AvatarModel?
        var animator: AvatarAnimator?
        /// The low byte of its client's transform update flags (upstream `anim_state`).
        var animState: UInt32 = 0
        /// Seconds since the joints were last posed, for avatars posed less often far away.
        var sincePosed: Double = 0
        /// The gesture it is performing, and the one its animator is playing (which lags while
        /// the gesture's animation downloads).
        var gesture: AvatarGesture?
        var gesturePlaying: AvatarGesture?
        /// The gesture its client says it performs; riding plays sitting instead.
        var wantedGesture: AvatarGesture?
        /// The seat it rides on, in the world (z up), facing +y of the seat's rotation.
        var seat: (position: SIMD3<Double>, rotation: simd_quatd)?
        /// Its hips in model space as last posed, to put them on the seat.
        var hips: SIMD3<Float>?
        /// Standing on the seat (a snowboard's bindings) rather than sitting.
        var standsOnSeat = false
        /// How it stands on a board, if it rides one.
        var board: RiderStance?
        /// Where a seated rider's hands hold on (handlebars), in the world.
        var hands: (left: SIMD3<Double>?, right: SIMD3<Double>?) = (nil, nil)
        /// Too far off to tell its model from the default one (`farDistance`): drawn as the
        /// default avatar, so its own model and pictures can be let go.
        var far = false

        /// What it plays: sitting while sat, standing still on a board, else its own gesture.
        var shownGesture: AvatarGesture? {
            guard seat != nil else { return wantedGesture }
            return standsOnSeat ? nil : AvatarRenderer.sitting
        }
    }
    private var shown: [UID: Shown] = [:]
    /// Chat bubbles over heads, and the `clock` time each goes.
    private var bubbles: [UID: (entity: Entity, until: Double)] = [:]
    private var clock: Double = 0
    /// How long a chat bubble stays up.
    public static let bubbleSeconds: Double = 8

    /// Loaded models by URL ("" is the default avatar), and those still loading or failed.
    private var models: [String: (model: AvatarModel, mesh: MeshResource)] = [:]
    private var modelSizes: [String: Int] = [:]
    private var loading: Set<String> = []
    private var failed: Set<String> = []
    /// Pictures by `pictureKey`: the same file is held apart at full size and cut down.
    private var textureResources: [String: TextureResource] = [:]
    private var textureSizes: [String: Int] = [:]

    /// Our own avatar, which keeps its pictures at full size and is never drawn as the
    /// default for being far (the camera can pull a long way back from it).
    public var own: UID? {
        didSet { if own != oldValue { for uid in [own, oldValue].compactMap({ $0 }) { redraw(uid) } } }
    }
    /// The longest side other people's pictures are kept at. One visitor's avatar came with
    /// 13 pictures of 4096 x 4096, 277 MB on the GPU; at 1024 the same avatar takes 17 MB,
    /// and on a phone's screen an avatar is rarely more than a few hundred pixels tall.
    public nonisolated static let othersPictureSide = 1024
    /// Beyond this from the camera, in metres, another person is drawn as the default avatar
    /// and their own model and pictures are let go; within `nearDistance` they come back.
    public nonisolated static let farDistance: Float = 150
    public nonisolated static let nearDistance: Float = 120

    /// Whether an avatar `distance` metres off counts as far, given whether it did before.
    nonisolated static func isFar(distance: Float, was: Bool) -> Bool {
        was ? distance > nearDistance : distance > farDistance
    }
    private var sinceFarCheck: Double = 0

    private func pictureKey(_ url: String, for uid: UID) -> String {
        uid == own ? url : url + "#\(Self.othersPictureSide)"
    }

    /// Draws an avatar afresh, with the model and pictures that suit it now.
    private func redraw(_ uid: UID) {
        guard shown[uid] != nil else { return }
        shown[uid]?.modelKey = nil
        useModel(for: uid)
        letGoOfUnused()
    }

    /// Lets go of the models and pictures nobody shown wears any more: those of people who
    /// left, changed their avatar or went far off.
    private func letGoOfUnused() {
        var wantedModels: Set<String> = [""]
        var wantedPictures: Set<String> = []
        for (uid, item) in shown {
            wantedModels.insert(modelKey(item))
            guard wearsOwnMaterials(item) else { continue }
            for (i, material) in item.settings.materials.enumerated() {
                let url = textureURL(MaterialStyle(material), item.settings.materials, i)
                if !url.isEmpty { wantedPictures.insert(pictureKey(url, for: uid)) }
            }
        }
        var released = 0
        for key in models.keys where !wantedModels.contains(key) {
            models[key] = nil
            released += modelSizes.removeValue(forKey: key) ?? 0
        }
        for key in textureResources.keys where !wantedPictures.contains(key) {
            textureResources[key] = nil
            released += textureSizes.removeValue(forKey: key) ?? 0
        }
        guard released > 0 else { return }
        memoryUse.released += 1
        countMemory()
        onNote?("avatars: let go of \(Self.megabytes(released)); now \(memoryUse.models) models \(Self.megabytes(memoryUse.modelBytes)), \(memoryUse.textures) pictures \(Self.megabytes(memoryUse.textureBytes))")
    }

    private func countMemory() {
        var use = MemoryUse()
        use.models = modelSizes.count
        use.modelBytes = modelSizes.values.reduce(0, +)
        use.textures = textureSizes.count
        use.textureBytes = textureSizes.values.reduce(0, +)
        use.released = memoryUse.released
        memoryUse = use
    }

    /// Whether these settings wear the default robot with materials of their own, as the
    /// coloured robots of `AvatarPreset` do: drawn from the bundled mesh in their colours.
    nonisolated static func defaultModelInOwnColours(_ settings: AvatarSettings) -> Bool {
        !settings.modelURL.isEmpty && AvatarModel.isDefaultModel(settings.modelURL) && !settings.materials.isEmpty
    }

    /// Whether the avatar is drawn with its own materials (and so needs its pictures).
    private func wearsOwnMaterials(_ item: Shown) -> Bool {
        if item.far { return false }
        return modelKey(item) != "" || Self.defaultModelInOwnColours(item.settings)
    }
    /// Gesture animations by URL, downloaded once and shared.
    private var gestureAnimations: [String: AnimationData] = [:]
    private var gesturesLoading: Set<String> = []
    private var gesturesFailed: Set<String> = []
    /// What happened to the latest gestures, newest last, for the stats overlay.
    public private(set) var gestureNotes: [String] = []
    private func noteGesture(_ text: String) {
        gestureNotes.append(text)
        if gestureNotes.count > 4 { gestureNotes.removeFirst(gestureNotes.count - 4) }
    }
    /// Server time at the last `update`, against this device's clock, to start gestures in step.
    private var globalTimeAhead: Double?
    private var texturesLoading: Set<String> = []

    public var count: Int { shown.count }

    /// What the avatars' models and pictures take, to find where memory goes. Bytes are of
    /// the copies this renderer keeps (a model's vertices, skin weights and animations) and
    /// of each picture as sent to the GPU; RealityKit's own copy of a mesh comes on top.
    public struct MemoryUse: Equatable, Sendable {
        public var models = 0
        public var modelBytes = 0
        public var textures = 0
        public var textureBytes = 0
        /// How many times a model or picture nobody wears any more was let go.
        public var released = 0
    }
    public private(set) var memoryUse = MemoryUse()
    /// The same in words, for the stats overlay and benchmark reports.
    public var memoryDescription: String {
        let m = memoryUse
        return "avatarModels: \(m.models), avatarModelMB: \(Self.megabytes(m.modelBytes)), avatarPictures: \(m.textures), avatarPictureMB: \(Self.megabytes(m.textureBytes)), avatarReleases: \(m.released)"
    }
    /// Told of each model and picture as it is taken into use, with its size.
    public var onNote: ((String) -> Void)?

    /// The bytes an avatar model's arrays hold.
    nonisolated static func bytes(of model: AvatarModel) -> Int {
        let mesh = model.mesh
        var n = mesh.positions.count * MemoryLayout<SIMD3<Float>>.stride
        n += mesh.normals.count * MemoryLayout<SIMD3<Float>>.stride
        n += mesh.uvs.count * MemoryLayout<SIMD2<Float>>.stride
        n += (mesh.colours?.count ?? 0) * MemoryLayout<SIMD3<Float>>.stride
        n += mesh.indices.count * MemoryLayout<UInt32>.stride
        n += model.influenceJoints.count * MemoryLayout<SIMD4<UInt16>>.stride
        n += model.influenceWeights.count * MemoryLayout<SIMD4<Float>>.stride
        if let animation = model.animation {
            n += animation.outputData.reduce(0) { $0 + $1.count } * MemoryLayout<SIMD4<Float>>.stride
            n += animation.keyframeTimes.reduce(0) { $0 + $1.times.count } * MemoryLayout<Float>.stride
        }
        return n
    }

    private static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }

    /// `loader` fetches avatar models and textures from the server; without one, everyone is
    /// drawn as the default avatar.
    /// `showsNames` false leaves out name tags (the avatar settings' preview); `fetchesGestures`
    /// false leaves the standard gestures to be fetched when first made.
    public init(origin: SIMD3<Double>, loader: ResourceLoader? = nil, basisTextures: Bool = true,
                showsNames: Bool = true, fetchesGestures: Bool = true) {
        self.origin = origin
        self.loader = loader
        textures = loader.map { ModelSource(loader: $0) }
        self.basisTextures = basisTextures
        self.showsNames = showsNames
        root.name = "avatars"
        // The standard gestures, fetched now so one plays as soon as anyone makes it, rather
        // than after a world's worth of models has downloaded.
        if fetchesGestures {
            for (gesture, _) in AvatarGesture.defaults { loadGesture(gesture.url) }
        }
    }

    /// Whether name tags show over people's heads.
    public var showsNames: Bool {
        didSet {
            guard showsNames != oldValue else { return }
            for item in shown.values { item.tag.isEnabled = showsNames }
        }
    }

    /// Shows exactly these avatars: adds new ones, moves known ones, removes the rest.
    /// `animStates` holds each one's latest transform update flags, which say whether it is
    /// in the air, flying, or not trying to move.
    /// `gestures` are those being performed, started `globalTime` (server time now) minus their
    /// start time ago.
    public func update(_ avatars: [UID: Avatar], animStates: [UID: UInt32] = [:],
                       gestures: [UID: AvatarGesture] = [:], globalTime: Double? = nil) {
        if let globalTime { globalTimeAhead = globalTime - ProcessInfo.processInfo.systemUptime }
        defer {
            for uid in avatars.keys {
                shown[uid]?.wantedGesture = gestures[uid]
                let gesture = shown[uid]?.shownGesture
                if shown[uid]?.gesture != gesture {
                    shown[uid]?.gesture = gesture
                    applyGesture(for: uid)
                }
            }
        }
        var someoneChanged = false
        defer { if someoneChanged { letGoOfUnused() } }
        for (uid, old) in shown where avatars[uid] == nil {
            old.entity.removeFromParent()
            shown[uid] = nil
            someoneChanged = true
        }
        for (uid, avatar) in avatars {
            let name = avatar.name.isEmpty ? "Anonymous" : avatar.name
            if var current = shown[uid] {
                // Our own avatar, while walking, is placed each frame instead.
                if uid != ownPlaced {
                    current.motion.setTarget(position: avatar.position, heading: avatar.heading)
                    current.animState = (animStates[uid] ?? 0) & 0xFF
                }
                if current.name != name || current.isBot != avatar.isChatBot {
                    current.tag.removeFromParent()
                    current.tag = Self.makeTag(name, isBot: avatar.isChatBot)
                    current.tag.isEnabled = showsNames
                    current.entity.addChild(current.tag)
                    if current.name != name { Self.recolour(current.entity, name: name) }
                    current.name = name
                    current.isBot = avatar.isChatBot
                }
                let settingsChanged = current.settings != avatar.settings
                current.settings = avatar.settings
                if settingsChanged { current.modelKey = nil } // Redraw with the new model or materials.
                shown[uid] = current
                if settingsChanged {
                    useModel(for: uid)
                    someoneChanged = true
                }
            } else {
                let entity = Self.makeFigure(name: name)
                let tag = Self.makeTag(name, isBot: avatar.isChatBot)
                tag.isEnabled = showsNames
                entity.addChild(tag)
                var item = Shown(entity: entity, motion: AvatarMotion(position: avatar.position, heading: avatar.heading),
                                 name: name, isBot: avatar.isChatBot, tag: tag, settings: avatar.settings)
                item.animState = (animStates[uid] ?? 0) & 0xFF
                place(item)
                root.addChild(entity)
                shown[uid] = item
                useModel(for: uid)
            }
        }
    }

    /// Glides each avatar towards its latest position and plays its animation. Call once a frame.
    /// How often an avatar `distance` metres from the camera has its joints posed: every frame
    /// close by, less often further away, where the difference can't be seen.
    static func poseInterval(distance: Float) -> Double {
        distance < 15 ? 0 : distance < 40 ? 1.0 / 20 : 1.0 / 8
    }

    /// Moves and animates the avatars. `viewer` is the camera's position in the scene, to pose
    /// distant avatars less often.
    public func animate(deltaTime: Double, viewer: SIMD3<Float>? = nil) {
        clock += deltaTime
        for (uid, bubble) in bubbles where bubble.until < clock || shown[uid] == nil {
            bubble.entity.removeFromParent()
            bubbles[uid] = nil
        }
        sinceFarCheck += deltaTime
        if let viewer, sinceFarCheck >= 1 {
            sinceFarCheck = 0
            for (uid, item) in shown where uid != own {
                let far = Self.isFar(distance: simd_distance(viewer, item.entity.position(relativeTo: nil)), was: item.far)
                guard far != item.far else { continue }
                shown[uid]?.far = far
                redraw(uid)
            }
        }
        for (uid, var item) in shown {
            var changed = false
            if item.motion.position != item.motion.targetPosition || item.motion.heading != item.motion.targetHeading {
                item.motion.step(deltaTime)
                // Close enough: snap, so settled avatars cost nothing per frame.
                let gap = item.motion.targetPosition - item.motion.position
                if (gap * gap).sum() < 1e-8, abs(AvatarMotion.angleBetween(item.motion.heading, item.motion.targetHeading)) < 1e-4 {
                    item.motion = AvatarMotion(position: item.motion.targetPosition, heading: item.motion.targetHeading)
                }
                place(item)
                changed = true
            }
            if let skinned = item.skinned, let model = item.model, var animator = item.animator {
                item.sincePosed += deltaTime
                let distance = viewer.map { simd_distance($0, item.entity.position(relativeTo: nil)) } ?? 0
                if item.sincePosed >= Self.poseInterval(distance: distance) {
                    animator.seated = item.seat != nil
                    animator.update(position: item.motion.position, heading: item.motion.heading, animState: item.animState, deltaTime: item.sincePosed)
                    item.animator = animator
                    item.sincePosed = 0
                    var poses = Self.poses(skinned, animator)
                    if let seat = item.seat {
                        item.hips = skinned.hipsPosition(poses)
                        place(item)
                        if item.standsOnSeat, let board = item.board {
                            switch board {
                            case let .hoverboard(stance): poses = skinned.boardPose(poses, stance: stance)
                            case let .snowboard(stance): poses = skinned.snowboardPose(poses, stance: stance)
                            }
                        }
                        if !item.standsOnSeat, item.hands.left != nil || item.hands.right != nil {
                            let toWorld = Self.seatedModelToWorld(seat: seat, origin: origin, pre: AvatarModel.preObjectToWorld(item.settings), hips: item.hips)
                            poses = Self.holding(poses, model: skinned, modelToWorld: toWorld, hands: item.hands, origin: origin)
                        }
                    }
                    model.jointTransforms = poses.map(SkinnedAvatar.transform)
                }
                changed = true
            }
            if changed { shown[uid] = item }
        }
    }

    /// Puts our own avatar exactly where we walked to this frame, rather than gliding it
    /// there as for others' updates.
    public func placeOwn(_ uid: UID, position: SIMD3<Double>, heading: Float, animState: UInt32) {
        ownPlaced = uid
        guard var item = shown[uid] else { return }
        if item.entity.isEnabled == hidesOwn { item.entity.isEnabled = !hidesOwn }
        item.motion = AvatarMotion(position: position, heading: heading)
        item.animState = animState & 0xFF
        place(item)
        shown[uid] = item
    }

    /// The standard sitting gesture, played by riders.
    nonisolated static let sitting = AvatarGesture.defaults.first { $0.gesture.name == "Sit" }?.gesture

    /// Puts an avatar on a vehicle's seat (`seat` in the world, z up, the seat facing its +y),
    /// sitting with its hips on it, or (nil) back on its feet. Call each frame while the
    /// vehicle moves.
    /// `standing` riders (on a snowboard) stand with their feet on the seat, facing its +y.
    /// `hands` are where a sitting rider holds on (handlebars), in the world.
    /// `board` poses a board's rider: on a hoverboard, crouched, feet on the deck, kicking to
    /// push; on a snowboard, strapped in and turning whichever way it does.
    public func seat(_ uid: UID, at seat: (position: SIMD3<Double>, rotation: simd_quatd)?, standing: Bool = false,
                     hands: (left: SIMD3<Double>?, right: SIMD3<Double>?) = (nil, nil), board: RiderStance? = nil) {
        guard var item = shown[uid] else { return }
        let before = item.shownGesture
        item.seat = seat
        item.standsOnSeat = standing
        item.board = seat != nil && standing ? board : nil
        item.hands = seat == nil ? (nil, nil) : hands
        if uid == ownPlaced, item.entity.isEnabled == hidesOwn { item.entity.isEnabled = !hidesOwn }
        if let seat, seat.position.x.isFinite {
            let front = seat.rotation.act(SIMD3<Double>(0, 1, 0))
            // Keep its motion with the seat, so getting off starts from there.
            item.motion = AvatarMotion(position: seat.position + SIMD3(0, 0, standing ? Self.eyeHeight : Self.eyeHeight - 0.5),
                                       heading: standing ? Float(atan2(front.y, front.x)) : item.motion.heading)
        }
        shown[uid] = item
        if item.shownGesture != before {
            shown[uid]?.gesture = item.shownGesture
            applyGesture(for: uid)
        }
        if let item = shown[uid] { place(item) }
    }

    /// Our avatar follows the updates again, as everyone else's.
    public func releaseOwn() {
        if let uid = ownPlaced { shown[uid]?.entity.isEnabled = true }
        ownPlaced = nil
    }

    /// Hides our own avatar while it is placed, for a first-person view (upstream doesn't draw
    /// it then either).
    public var hidesOwn = false

    private var ownPlaced: UID?

    public func removeAll() {
        for item in shown.values { item.entity.removeFromParent() }
        shown = [:]
        letGoOfUnused()
    }

    /// Where an avatar's feet go in the scene, for tests and the camera.
    public func scenePosition(of uid: UID) -> SIMD3<Float>? {
        shown[uid].map { $0.entity.position }
    }

    private func place(_ item: Shown) {
        if let seat = item.seat, !item.standsOnSeat {
            item.entity.transform = Transform(matrix: Self.seatedTransform(seat: seat, origin: origin,
                                                                          pre: AvatarModel.preObjectToWorld(item.settings),
                                                                          hips: item.hips))
            return
        }
        var feet = item.motion.position - origin
        feet.z -= Self.eyeHeight
        item.entity.position = SIMD3<Float>(SceneSpace.toScene(feet))
        // Heading turns about Substrata's z, which is the scene's y.
        var orientation = simd_quatf(angle: item.motion.heading, axis: SIMD3(0, 1, 0))
        if item.standsOnSeat, let seat = item.seat, item.board?.strappedOn == true {
            // Whichever way up the board is. Facing the seat's +y; heading 0 is +x.
            let q = (seat.rotation * simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))).normalized
            orientation = simd_quatf(real: Float(q.real), imag: SIMD3<Float>(SceneSpace.toScene(q.imag)))
        } else if item.standsOnSeat, let seat = item.seat {
            // A board rider leans into turns with the seat, about the feet. Not past 60°, so
            // a board flipping under someone else doesn't turn them over.
            let up = simd_normalize(seat.rotation.act(SIMD3<Double>(0, 0, 1)))
            if up.z > 0.5, up.z < 1 - 1e-7 {
                let tilt = simd_quatd(from: SIMD3(0, 0, 1), to: up)
                orientation = simd_quatf(angle: Float(tilt.angle), axis: SIMD3<Float>(SceneSpace.toScene(tilt.axis))) * orientation
            }
        }
        item.entity.orientation = orientation
    }

    /// The entity's transform for an avatar sitting with its hips (model space) on `seat`, as
    /// upstream draws riders: `seat_to_world * translation(-hips) * rotationAroundZ(π) * pre`.
    /// The entity holds the model through `AvatarModel.modelToFeet`, which is undone here.
    static func seatedTransform(seat: (position: SIMD3<Double>, rotation: simd_quatd), origin: SIMD3<Double>,
                                pre: simd_float4x4, hips: SIMD3<Float>?) -> simd_float4x4 {
        let toScene = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0, 1)))
        let modelToFeetWithoutPre = AvatarModel.modelToFeet(matrix_identity_float4x4)
        return toScene * seatedModelToWorld(seat: seat, origin: origin, pre: matrix_identity_float4x4, hips: hips, hipsPre: pre)
            * modelToFeetWithoutPre.inverse
    }

    /// From a sitting rider's model space to the world (z up, relative to `origin`), as
    /// upstream: `seat_to_world * translation(-hips) * rotationAroundZ(π) * pre`. `hipsPre`
    /// places the hips when `pre` itself is left out (the entity holds the model through it).
    static func seatedModelToWorld(seat: (position: SIMD3<Double>, rotation: simd_quatd), origin: SIMD3<Double>,
                                   pre: simd_float4x4, hips: SIMD3<Float>?, hipsPre: simd_float4x4? = nil) -> simd_float4x4 {
        let halfTurn = simd_float4x4(simd_quatf(angle: .pi, axis: SIMD3(0, 0, 1)))
        // Upstream's hips: in the turned, z-up avatar space. Without a skeleton, about where
        // a sitting avatar's hips are below its eyes.
        let h4: SIMD4<Float> = hips.map { halfTurn * (hipsPre ?? pre) * SIMD4<Float>($0, 1) } ?? SIMD4<Float>(0, 0, -0.7, 1)
        var unHips = matrix_identity_float4x4
        unHips.columns.3 = SIMD4(-h4.x, -h4.y, -h4.z, 1)
        var toWorld = simd_float4x4(simd_quatf(vector: SIMD4<Float>(seat.rotation.normalized.vector)))
        let rel = SIMD3<Float>(seat.position - origin)
        toWorld.columns.3 = SIMD4(rel, 1)
        return toWorld * unHips * halfTurn * pre
    }

    /// `poses` with the rider's hands on its holds, as upstream: each wrist aimed a few
    /// centimetres short of its hold, towards the shoulder and a little below.
    static func holding(_ poses: [AvatarModel.JointPose], model: AvatarModel, modelToWorld m: simd_float4x4,
                        hands: (left: SIMD3<Double>?, right: SIMD3<Double>?), origin: SIMD3<Double>) -> [AvatarModel.JointPose] {
        var poses = poses
        let toModel = m.inverse
        for (side, hold) in [(AvatarModel.Side.left, hands.left), (.right, hands.right)] {
            guard let hold, let s = model.jointPosition(side == .left ? "LeftArm" : "RightArm", poses) else { continue }
            let h = SIMD3<Float>(hold - origin)
            let s4 = m * SIMD4<Float>(s, 1)
            let toShoulder = SIMD3(s4.x, s4.y, s4.z) - h
            guard simd_length(toShoulder) > 1e-4 else { continue }
            let across = simd_cross(toShoulder, SIMD3(0, 0, 1))
            let out = simd_length(across) > 1e-4 ? simd_normalize(across) : .zero
            let wrist = h + simd_normalize(toShoulder) * 0.08 - SIMD3(0, 0, 0.05) + out * 0.02
            let w4 = toModel * SIMD4<Float>(wrist, 1)
            poses = model.reach(poses, side: side, wrist: SIMD3(w4.x, w4.y, w4.z))
        }
        return poses
    }

    // MARK: - Models

    /// The key a model is kept under: "" for the default avatar.
    private func modelKey(_ item: Shown) -> String {
        let url = item.settings.modelURL
        if item.far || AvatarModel.isDefaultModel(url) || loader == nil || failed.contains(url) { return "" }
        return url
    }

    /// Draws the avatar with its model if loaded, else starts loading it. While a chosen
    /// model loads, the default avatar stands in once that has loaded.
    private func useModel(for uid: UID) {
        guard let item = shown[uid] else { return }
        let key = modelKey(item)
        if let loaded = models[key] {
            attach(loaded, key: key, to: uid)
            return
        }
        load(key)
        if key != "", let fallback = models[""], item.model == nil {
            attach(fallback, key: "", to: uid)
        }
    }

    private func load(_ key: String) {
        guard !loading.contains(key), !failed.contains(key) else { return }
        loading.insert(key)
        let loader = self.loader
        Task { [weak self] in
            let result: Result<AvatarModel, Error>
            do {
                let bytes = key.isEmpty ? try AvatarModel.defaultMeshBytes() : try await loader!.data(for: key)
                result = .success(try await Task.detached(priority: .utility) {
                    try AvatarModel(meshBytes: bytes, animations: try SharedAnimations.load())
                }.value)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.loading.remove(key)
            switch result {
            case .success(let model):
                do {
                    self.models[key] = (model, try SkinnedAvatar.meshResource(model))
                    let bytes = Self.bytes(of: model)
                    self.modelSizes[key] = bytes
                    self.countMemory()
                    self.onNote?("avatar model \(key.isEmpty ? "(default)" : key): \(model.mesh.vertexCount) vertices, \(model.mesh.triangleCount) triangles, \(model.animation?.animations.count ?? 0) animations, \(Self.megabytes(bytes)); \(self.memoryUse.models) models \(Self.megabytes(self.memoryUse.modelBytes)) in all")
                } catch {
                    self.fail(key)
                    return
                }
                for uid in self.shown.keys { self.useModel(for: uid) }
                // Its wearer may have left or gone far off while it loaded.
                self.letGoOfUnused()
            case .failure:
                self.fail(key)
            }
        }
    }

    /// A model that can't be had: its avatars fall back to the default one.
    private func fail(_ key: String) {
        failed.insert(key)
        guard key != "" else { return }
        for uid in shown.keys { useModel(for: uid) }
    }

    private func attach(_ loaded: (model: AvatarModel, mesh: MeshResource), key: String, to uid: UID) {
        guard var item = shown[uid] else { return }
        let settingsKey = modelKey(item)
        // Already showing this model with these settings' materials.
        if item.modelKey == key, item.model != nil, key == settingsKey { return }
        item.model?.removeFromParent()
        // Gather first: removing a child while walking `children` skips the next one.
        let figure = item.entity.children.filter { Self.figureParts.contains($0.name) }
        for child in figure { child.removeFromParent() }

        // The default avatar wears the default materials, unless the avatar chose it with its own.
        let useOwn = !item.far && (key != "" || Self.defaultModelInOwnColours(item.settings))
        let worldMaterials = useOwn ? item.settings.materials : AvatarModel.defaultMaterials
        let materialCount = max(loaded.model.mesh.materialCount, 1)
        let materials: [any RealityKit.Material] = (0..<materialCount).map { i in
            let style = i < worldMaterials.count ? MaterialStyle(worldMaterials[i]) : .missing
            let texture = textureResources[pictureKey(textureURL(style, worldMaterials, i), for: uid)]
            return texture == nil ? RealityMesh.material(for: style)
                : RealityMesh.material(for: style, colourTexture: texture, textureScale: style.textureScale)
        }
        let model = ModelEntity(mesh: loaded.mesh, materials: materials)
        model.name = "avatar-model"
        let pre = key == "" && !useOwn ? AvatarModel.defaultPreObjectToWorld : AvatarModel.preObjectToWorld(item.settings)
        model.transform = Transform(matrix: AvatarModel.modelToFeet(pre))
        item.entity.addChild(model)
        item.model = model
        item.modelKey = key
        item.skinned = loaded.model.isSkinned ? loaded.model : nil
        item.gesturePlaying = nil
        if let skinned = item.skinned {
            let animator = AvatarAnimator(animationNames: skinned.animation?.animations.map(\.name) ?? [])
            item.animator = animator
            model.jointTransforms = Self.poses(skinned, animator).map(SkinnedAvatar.transform)
        } else {
            item.animator = nil
        }
        shown[uid] = item
        applyGesture(for: uid)
        if useOwn { loadTextures(worldMaterials, for: uid) }
    }

    private static func poses(_ model: AvatarModel, _ animator: AvatarAnimator) -> [AvatarModel.JointPose] {
        model.jointPoses(animation: animator.current, time: Float(animator.animationTime), next: animator.next, transition: animator.transition)
    }

    // MARK: - Gestures

    /// Plays or stops the avatar's gesture, as upstream `AvatarGraphics::performGesture`: the
    /// gesture's animation is added to the avatar's own animations the first time, once
    /// downloaded, and plays from where everyone else has got to.
    private func applyGesture(for uid: UID) {
        guard var item = shown[uid], var animator = item.animator, var skinned = item.skinned,
              item.gesturePlaying != item.gesture else { return }
        guard let gesture = item.gesture else {
            animator.stopGesture()
            item.animator = animator
            item.gesturePlaying = nil
            shown[uid] = item
            return
        }
        var names = skinned.animation?.animations.map(\.name) ?? []
        var index = names.firstIndex(of: gesture.name)
        if index == nil, let data = gestureAnimations[gesture.url], skinned.animation != nil {
            let before = names.count
            skinned.animation!.append(data)
            names = skinned.animation!.animations.map(\.name)
            index = names.firstIndex(of: gesture.name) ?? (names.count > before ? before : nil)
            item.skinned = skinned
        }
        guard let index else {
            if gesturesFailed.contains(gesture.url) {
                noteGesture("\(gesture.name): \(gesture.url) couldn't be loaded")
            } else if skinned.animation == nil {
                noteGesture("\(gesture.name): this avatar has no animations")
            }
            loadGesture(gesture.url)
            return
        }
        let length = Double(skinned.animation?.animations[index].length ?? 1)
        let elapsed = globalTimeAhead.map { max(0, $0 + ProcessInfo.processInfo.systemUptime - gesture.startGlobalTime) } ?? 0
        animator.performGesture(index, length: length, loops: gesture.loops, elapsed: elapsed)
        item.animator = animator
        item.gesturePlaying = gesture
        shown[uid] = item
        noteGesture("\(gesture.name) playing, \(String(format: "%.1f", elapsed)) s in")
    }

    private func loadGesture(_ url: String) {
        guard let loader, !gesturesLoading.contains(url), !gesturesFailed.contains(url) else { return }
        gesturesLoading.insert(url)
        Task { [weak self] in
            let result: Result<AnimationData, Error>
            do {
                let bytes = try await loader.data(for: url, urgent: true)
                result = .success(try await Task.detached(priority: .utility) { try AnimationData.decodeSubanim(bytes) }.value)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.gesturesLoading.remove(url)
            let data: AnimationData
            switch result {
            case .success(let d): data = d
            case .failure(let error):
                self.noteGesture("\(url) failed: \(error)")
                switch error {
                case ResourceLoader.LoadError.connectionFailed, ResourceLoader.LoadError.beingProcessed:
                    // Worth another go in a moment, if someone is still making the gesture.
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(5))
                        guard let self, self.shown.values.contains(where: { $0.gesture?.url == url }) else { return }
                        self.loadGesture(url)
                    }
                default:
                    self.gesturesFailed.insert(url)
                }
                return
            }
            self.gestureAnimations[url] = data
            for (uid, item) in self.shown where item.gesture?.url == url { self.applyGesture(for: uid) }
        }
    }

    private func textureURL(_ style: MaterialStyle, _ materials: [WorldMaterial], _ i: Int) -> String {
        guard !style.colourTextureURL.isEmpty, i < materials.count else { return "" }
        return AssetURLs.textureURL(base: style.colourTextureURL, minLODLevel: ObjectDependencies.minLODLevel(of: materials[i]),
                                    lodLevel: 0, hasAlpha: style.colourTextureHasAlpha, basis: basisTextures)
    }

    /// Fetches the avatar's colour textures, then redraws it with them.
    private func loadTextures(_ materials: [WorldMaterial], for uid: UID) {
        guard let textures else { return }
        for (i, material) in materials.enumerated() {
            let url = textureURL(MaterialStyle(material), materials, i)
            let key = pictureKey(url, for: uid)
            let full = uid == own
            guard !url.isEmpty, textureResources[key] == nil, !texturesLoading.contains(key) else { continue }
            texturesLoading.insert(key)
            Task { [weak self] in
                let whole = try? await textures.texture(url: url)
                // The file holds its smaller versions; the large ones are simply not sent
                // to the GPU for other people's avatars.
                let texture = full ? whole : whole?.limited(toSide: Self.othersPictureSide)
                guard let self else { return }
                self.texturesLoading.remove(key)
                await textures.forgetTexture(url: url)
                guard let texture, let whole, let resource = try? RealityTexture.resource(for: texture, srgb: true) else { return }
                self.textureResources[key] = resource
                self.textureSizes[key] = texture.data.count
                self.countMemory()
                let from = texture.width == whole.width ? "" : " (from \(whole.width) x \(whole.height), \(Self.megabytes(whole.data.count)))"
                self.onNote?("avatar picture \(url): \(texture.width) x \(texture.height), \(Self.megabytes(texture.data.count))\(from); \(self.memoryUse.textures) pictures \(Self.megabytes(self.memoryUse.textureBytes)) in all")
                // Redraw everyone wearing it.
                for (uid, item) in self.shown where !item.far && item.settings.materials.contains(where: { $0.colourTextureURL == material.colourTextureURL }) {
                    var cleared = item
                    cleared.modelKey = nil
                    self.shown[uid] = cleared
                    self.useModel(for: uid)
                }
                // Its wearer may have left or gone far off while it loaded.
                self.letGoOfUnused()
            }
        }
    }

    // MARK: - Stand-in figure

    /// Upstream's player capsule is 1.3 m of cylinder plus two 0.35 m half-spheres: 2 m tall
    /// and 0.7 m wide. The figure is a little slimmer, so it doesn't look like a wall.
    nonisolated static let bodyHeight: Float = 1.45
    nonisolated static let headRadius: Float = 0.16
    private static let figureParts: Set<String> = ["body", "head", "visor"]

    private static var meshes: (body: MeshResource, head: MeshResource, visor: MeshResource)?

    private static func sharedMeshes() -> (body: MeshResource, head: MeshResource, visor: MeshResource) {
        if let meshes { return meshes }
        let made = (
            body: MeshResource.generateBox(width: 0.5, height: bodyHeight, depth: 0.32, cornerRadius: 0.15),
            head: MeshResource.generateSphere(radius: headRadius),
            // Facing +x, which heading 0 points along.
            visor: MeshResource.generateBox(width: 0.06, height: 0.07, depth: 0.22, cornerRadius: 0.03)
        )
        meshes = made
        return made
    }

    private static func makeFigure(name: String) -> Entity {
        let meshes = sharedMeshes()
        let figure = Entity()
        figure.name = "avatar"

        let body = ModelEntity(mesh: meshes.body, materials: [bodyMaterial(name)])
        body.name = "body"
        body.position = SIMD3(0, bodyHeight / 2, 0)
        figure.addChild(body)

        let head = ModelEntity(mesh: meshes.head, materials: [SimpleMaterial(color: .init(white: 0.92, alpha: 1), roughness: 0.5, isMetallic: false)])
        head.name = "head"
        head.position = SIMD3(0, bodyHeight + headRadius + 0.04, 0)
        figure.addChild(head)

        let visor = ModelEntity(mesh: meshes.visor, materials: [SimpleMaterial(color: .init(white: 0.1, alpha: 1), roughness: 0.2, isMetallic: false)])
        visor.name = "visor"
        visor.position = head.position + SIMD3(headRadius * 0.85, 0.02, 0)
        figure.addChild(visor)
        return figure
    }

    private static func bodyMaterial(_ name: String) -> SimpleMaterial {
        SimpleMaterial(color: RealityMesh.color(NameColour.rgb(for: name)), roughness: 0.6, isMetallic: false)
    }

    private static func recolour(_ figure: Entity, name: String) {
        guard let body = figure.findEntity(named: "body") as? ModelEntity else { return }
        body.model?.materials = [bodyMaterial(name)]
    }

    /// Shows what the avatar said in a bubble over its name for `bubbleSeconds`, replacing
    /// any bubble it had.
    public func say(_ text: String, by uid: UID) {
        guard let item = shown[uid] else { return }
        bubbles[uid]?.entity.removeFromParent()
        let (bubble, height) = Self.makeBubble(text)
        bubble.position = item.tag.position + SIMD3(0, 0.16 + height / 2, 0)
        item.entity.addChild(bubble)
        bubbles[uid] = (bubble, clock + Self.bubbleSeconds)
    }

    /// A white speech bubble with the text wrapped, always turned to the camera, and its height.
    private static func makeBubble(_ text: String) -> (Entity, Float) {
        let bubble = Entity()
        bubble.name = "chatbubble"
        bubble.components.set(BillboardComponent())
        let mesh = MeshResource.generateText(
            String(text.prefix(160)),
            extrusionDepth: 0.001,
            font: .systemFont(ofSize: 0.1),
            containerFrame: CGRect(x: 0, y: 0, width: 1.5, height: 0.7),
            alignment: .center,
            lineBreakMode: .byWordWrapping
        )
        let bounds = mesh.bounds
        let label = ModelEntity(mesh: mesh, materials: [UnlitMaterial(color: .black)])
        label.position = SIMD3(-bounds.center.x, -bounds.center.y, 0.002)
        label.components.set(DynamicLightShadowComponent(castsShadow: false))
        bubble.addChild(label)

        var plateMaterial = UnlitMaterial(color: .white)
        plateMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.9))
        let height = bounds.extents.y + 0.08
        let plate = ModelEntity(
            mesh: .generatePlane(width: bounds.extents.x + 0.14, height: height, cornerRadius: 0.05),
            materials: [plateMaterial]
        )
        plate.components.set(DynamicLightShadowComponent(castsShadow: false))
        bubble.addChild(plate)
        return (bubble, height)
    }

    /// The name over the head, always turned to the camera, with a robot face after a bot's.
    private static func makeTag(_ name: String, isBot: Bool) -> Entity {
        let tag = Entity()
        tag.name = "nametag"
        tag.position = SIMD3(0, bodyHeight + headRadius * 2 + 0.3, 0)
        tag.components.set(BillboardComponent())

        let text = MeshResource.generateText(
            String(name.prefix(40)),
            extrusionDepth: 0.001,
            font: .systemFont(ofSize: 0.14, weight: .semibold),
            containerFrame: .zero,
            alignment: .center,
            lineBreakMode: .byTruncatingTail
        )
        let label = ModelEntity(mesh: text, materials: [UnlitMaterial(color: .white)])
        let bounds = text.bounds
        // Text meshes have no colour emoji (the emoji font has no outlines), so the robot face
        // is a small picture to the right of the name, and the two together are centred.
        let badge = isBot ? botBadge() : nil
        let badgeWidth: Float = badge == nil ? 0 : botBadgeSize + botBadgeGap
        // Text meshes start at the baseline's left end; centre it over the head.
        label.position = SIMD3(-bounds.center.x - badgeWidth / 2, -bounds.center.y, 0.002)
        label.components.set(DynamicLightShadowComponent(castsShadow: false))
        tag.addChild(label)
        if let badge {
            badge.position = SIMD3(bounds.extents.x / 2 + botBadgeGap + botBadgeSize / 2 - badgeWidth / 2, 0, 0.003)
            tag.addChild(badge)
        }

        // A dark backing so white names read against bright sky and sand.
        var plateMaterial = UnlitMaterial(color: .black)
        plateMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.55))
        let size = bounds.extents
        let plate = ModelEntity(
            mesh: .generatePlane(width: size.x + badgeWidth + 0.12, height: max(size.y, badge == nil ? 0 : botBadgeSize) + 0.06,
                                 cornerRadius: 0.04),
            materials: [plateMaterial]
        )
        plate.components.set(DynamicLightShadowComponent(castsShadow: false))
        tag.addChild(plate)
        return tag
    }

    /// The robot face's height in a name tag, in metres, and its gap from the name.
    private static let botBadgeSize: Float = 0.17
    private static let botBadgeGap: Float = 0.03
    private static var botBadgeMaterial: UnlitMaterial?
    private static var botBadgeMesh: MeshResource?

    /// A square showing `Avatar.botMark`, shared by every bot's tag. Nil if the picture can't be made.
    private static func botBadge() -> ModelEntity? {
        if botBadgeMaterial == nil {
            botBadgeMaterial = try? makeBotBadgeMaterial()
            botBadgeMesh = .generatePlane(width: botBadgeSize, height: botBadgeSize)
        }
        guard let material = botBadgeMaterial, let mesh = botBadgeMesh else { return nil }
        let badge = ModelEntity(mesh: mesh, materials: [material])
        badge.components.set(DynamicLightShadowComponent(castsShadow: false))
        return badge
    }

    private enum BotBadgeError: Error { case noPicture }

    /// The emoji drawn with the system's colour emoji font. RealityKit takes an opacity
    /// picture's red channel, so the outline goes in a second picture with the alpha in
    /// every channel (as the snow's fade picture does).
    private static func makeBotBadgeMaterial() throws -> UnlitMaterial {
        let side = 128
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw BotBadgeError.noPicture }
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(side) * 0.8, nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: Avatar.botMark, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let drawn = glyphs.isEmpty ? CTLineGetBoundsWithOptions(line, []) : glyphs
        context.textPosition = CGPoint(x: (CGFloat(side) - drawn.width) / 2 - drawn.minX,
                                       y: (CGFloat(side) - drawn.height) / 2 - drawn.minY)
        CTLineDraw(line, context)
        guard let colour = context.makeImage(), let data = context.data else { throw BotBadgeError.noPicture }

        let rgba = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var mask = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<(side * side) {
            let a = rgba[i * 4 + 3]
            mask[i * 4] = a; mask[i * 4 + 1] = a; mask[i * 4 + 2] = a; mask[i * 4 + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData),
              let opacity = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw BotBadgeError.noPicture }

        var m = UnlitMaterial(applyPostProcessToneMap: false)
        m.color = .init(tint: .white, texture: .init(try TextureResource.generate(
            from: colour, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))))
        m.blending = .transparent(opacity: .init(scale: 1, texture: .init(try TextureResource.generate(
            from: opacity, options: .init(semantic: .raw, mipmapsMode: .allocateAndGenerateAll)))))
        return m
    }
}

/// The bundled movement animations, decoded once (a static is made once, on first use, and
/// safely across threads) and shared by every avatar.
enum SharedAnimations {
    private static let all: [AnimationData]? = try? AvatarModel.bundledAnimations()

    static func load() throws -> [AnimationData] {
        guard let all else { throw AvatarModel.LoadError.missingResource("movement animations") }
        return all
    }
}
#endif
