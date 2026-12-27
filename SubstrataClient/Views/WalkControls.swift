import SwiftUI
import SubstrataProtocol
import SubstrataWorld

#if os(iOS)

/// The controls while walking, laid out as mobile games lay theirs out: the left half of the
/// screen is an invisible move stick (`MoveArea`), and Jump is at the bottom right with Fly
/// right above it and smaller buttons in a row to its left. Dragging on the right half turns
/// the view.

/// The camera switch, on the left, outside play mode (where the action menu has it). The stick
/// itself is `MoveArea`.
struct MoveControls: View {
    let scene: World3DScene

    var body: some View {
        RoundButton(systemImage: scene.firstPerson ? "person.fill" : "eye",
                    label: scene.firstPerson ? "Third Person" : "First Person", size: 44) {
            scene.setFirstPerson(!scene.firstPerson)
        }
    }
}

/// The left half of the screen as an invisible stick: touch anywhere there and drag to walk,
/// from where the finger came down. A faint ring shows only while touching. Pushed up past
/// the ring, we run. A tap still uses what is under it.
struct MoveArea: View {
    let scene: World3DScene
    /// A tap, in the area's own coordinates (the same as the 3D view's).
    let onTap: (CGPoint) -> Void
    /// Off while filming: the stick works the same with nothing drawn.
    var showsRing = true
    var radius: CGFloat = 60
    @State private var origin: CGPoint?
    @State private var knob: CGSize = .zero
    @State private var sprinting = false
    /// True while a finger is on the stick. SwiftUI resets it when the drag is cancelled
    /// without ending (another gesture taking the touch, a system swipe), which `onEnded`
    /// never hears of: the stick then let go of nothing and the last push stayed held.
    @GestureState private var touching = false

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let origin, showsRing {
                    ZStack {
                        Circle()
                            .strokeBorder(.white.opacity(sprinting ? 0.6 : 0.3), lineWidth: 2)
                            .background(Circle().fill(.black.opacity(0.08)))
                            .frame(width: radius * 2, height: radius * 2)
                        Circle()
                            .fill(.white.opacity(0.4))
                            .frame(width: radius * 0.7, height: radius * 0.7)
                            .overlay {
                                if sprinting {
                                    Image(systemName: "figure.run").foregroundStyle(.black.opacity(0.6))
                                }
                            }
                            .offset(knob)
                    }
                    .position(origin)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { value in
                        scene.stickHeld = true
                        if origin == nil { withAnimation(.easeOut(duration: 0.1)) { origin = value.startLocation } }
                        // The ring follows a finger that runs past it, so coming back responds
                        // at once: it used to stay where the finger came down, and a thumb that
                        // had wandered far out had to travel all the way back before the stick
                        // moved again, as if it had lost the finger.
                        let reach = radius * Joystick.followDistance
                        var centre = origin ?? value.startLocation
                        let away = CGSize(width: value.location.x - centre.x, height: value.location.y - centre.y)
                        let distance = (away.width * away.width + away.height * away.height).squareRoot()
                        if distance > reach {
                            let pull = 1 - reach / distance
                            centre.x += away.width * pull
                            centre.y += away.height * pull
                            origin = centre
                        }
                        let t = CGSize(width: value.location.x - centre.x, height: value.location.y - centre.y)
                        let input = Joystick.input(translation: t, radius: radius)
                        let run = Joystick.isSprinting(translation: t, radius: radius)
                        if run != sprinting {
                            sprinting = run
                            if run { Haptics.tick() }
                        }
                        knob = CGSize(width: input.y * radius, height: -input.x * radius)
                        scene.walkInput = input
                        scene.running = run
                    }
                    .onEnded { value in
                        let t = value.translation
                        if abs(t.width) < 6 && abs(t.height) < 6 { onTap(value.startLocation) }
                        letGo()
                    }
            )
            .onChange(of: touching) { _, now in if !now { letGo() } }
            .accessibilityElement()
            .accessibilityLabel("Walk")
            .accessibilityHint("Touch and drag on the left of the screen to walk. Push up further to run.")
    }
}

extension MoveArea {
    /// The finger is off the stick: stop, and hide the ring.
    func letGo() {
        scene.walkInput = .zero
        scene.running = false
        scene.stickHeld = false
        sprinting = false
        knob = .zero
        withAnimation(.easeOut(duration: 0.25)) { origin = nil }
    }
}

/// How a drag on the move stick (`MoveArea`) turns into walking: forwards and right, each -1
/// to 1, and whether to run.
enum Joystick {
    /// Pushed up this far, in radii, we run.
    static let sprintDistance: CGFloat = 1.2
    /// The ring is dragged along by a finger further than this from its middle, in radii
    /// (past the sprint distance, so a run can still be held).
    static let followDistance: CGFloat = 1.4

    /// Pushed up well past the ring and not far sideways.
    static func isSprinting(translation t: CGSize, radius: CGFloat) -> Bool {
        -t.height / radius > sprintDistance && abs(t.width) < radius
    }

    /// Forwards (up the screen) and right, clamped to length 1.
    static func input(translation: CGSize, radius: CGFloat) -> SIMD2<Double> {
        var v = SIMD2(Double(-translation.height), Double(translation.width)) / Double(max(radius, 1))
        let length = (v * v).sum().squareRoot()
        if length > 1 { v /= length }
        return v
    }
}

/// Jump (Up while flying) at the bottom right with Fly right above it, and a row to its left:
/// Down while flying, then, outside play mode, Gestures and Stop Walking. While riding, the big
/// button gets off instead.
struct ActionButtons: View {
    let scene: World3DScene
    let stopWalking: () -> Void
    let leaveVehicle: () -> Void
    let summon: (SummonedVehicle) -> Void
    /// The gestures, vehicle and Stop Walking buttons; off where the action menu has them (its
    /// View item has the orbit view).
    var showsMenuItems = true
    /// How far left of Jump's middle Fly sits, to keep clear of a Dynamic Island on the right.
    var flyShift: CGFloat = 0

    /// The big button's size, and the gap between buttons.
    static let bigSize: CGFloat = 84
    static let gap: CGFloat = 12

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear.frame(width: 190, height: 190)
            if scene.riding?.seat == 0, scene.riding?.script.kind == .bike {
                // A motorbike: the big button under the right thumb is the gas, with Brake to
                // its left and Wheelie above; Get Off is the small one between those two.
                HoldButton(label: "Gas", size: Self.bigSize, icon: AnyView(GasIcon(size: Self.bigSize))) {
                    scene.gasHeld = true
                } onRelease: {
                    scene.gasHeld = false
                }
                HoldButton(label: "Brake", size: 64, icon: AnyView(StopSignIcon(size: 64))) {
                    scene.brakeHeld = true
                } onRelease: {
                    scene.brakeHeld = false
                }
                .offset(x: -(Self.bigSize + Self.gap), y: -(Self.bigSize - 64) / 2)
                HoldButton(label: "Wheelie", size: 56, icon: AnyView(WheelieIcon(size: 56))) {
                    scene.wheelieHeld = true
                } onRelease: {
                    scene.wheelieHeld = false
                }
                .offset(x: -(Self.bigSize - 56) / 2, y: -(Self.bigSize + Self.gap))
                RoundButton(systemImage: "figure.walk.departure", label: "Get Off", size: 44) { leaveVehicle() }
                    .offset(x: -(Self.bigSize + Self.gap), y: -(Self.bigSize + 6))
                if showsMenuItems {
                    RoundButton(systemImage: "xmark", label: "Stop Walking", size: 44) { stopWalking() }
                        .offset(x: -(Self.bigSize + Self.gap + 64 + Self.gap), y: -(Self.bigSize - 44) / 2)
                }
            } else if scene.riding?.seat == 0, scene.riding?.script.hovers == true {
                // A hoverboard: the big button jumps (hold to crouch lower and jump higher),
                // Kickflip above it (on the ground or in the air), Get Off to the left.
                HoldButton(systemImage: "arrow.up", label: "Jump", size: Self.bigSize) {
                    scene.boardJumpPressed()
                } onRelease: {
                    scene.boardJumpReleased()
                }
                RoundButton(systemImage: "arrow.2.circlepath", label: "Kickflip", size: 56) {
                    scene.boardJump(kickflip: true)
                }
                .offset(x: -(Self.bigSize - 56) / 2, y: -(Self.bigSize + Self.gap))
                RoundButton(systemImage: "figure.walk.departure", label: "Get Off", size: 56) { leaveVehicle() }
                    .offset(x: -(Self.bigSize + Self.gap), y: -(Self.bigSize - 56) / 2)
                if showsMenuItems {
                    RoundButton(systemImage: "xmark", label: "Stop Walking", size: 44) { stopWalking() }
                        .offset(x: -(Self.bigSize + Self.gap + 56 + Self.gap), y: -(Self.bigSize - 44) / 2)
                }
            } else if scene.riding?.seat == 0, scene.riding?.script.kind == .snowboard {
                // A snowboard: the big button jumps (hold to crouch lower and jump higher), with
                // the tricks round it: hold Grab in the air, 360 and Backflip in the air or from
                // the ground.
                HoldButton(systemImage: "arrow.up", label: "Jump", size: Self.bigSize) {
                    scene.boardJumpPressed()
                } onRelease: {
                    scene.boardJumpReleased()
                }
                HoldButton(systemImage: "hand.raised.fingers.spread.fill", label: "Grab", size: 56) {
                    scene.boardGrab(true)
                } onRelease: {
                    scene.boardGrab(false)
                }
                .offset(ringOffset(degrees: 180))
                RoundButton(systemImage: "", label: "360", size: 56, icon: AnyView(SpinIcon(size: 56))) {
                    scene.boardTrick(.spin360)
                }
                .offset(ringOffset(degrees: 135))
                RoundButton(systemImage: "", label: "Backflip", size: 56, icon: AnyView(BackflipIcon(size: 56))) {
                    scene.boardTrick(.backflip)
                }
                .offset(ringOffset(degrees: 90))
                RoundButton(systemImage: "figure.walk.departure", label: "Get Off", size: 44) { leaveVehicle() }
                    .offset(x: -(Self.bigSize + Self.gap + 56 + Self.gap), y: -(Self.bigSize - 44) / 2)
                if showsMenuItems {
                    RoundButton(systemImage: "xmark", label: "Stop Walking", size: 44) { stopWalking() }
                        .offset(x: -(Self.bigSize + Self.gap + 56 + Self.gap * 2 + 44), y: -(Self.bigSize - 44) / 2)
                }
            } else if scene.riding != nil {
                // Riding: the big button gets off (desktop's E again).
                RoundButton(systemImage: "figure.walk.departure", label: "Get Off", size: Self.bigSize) { leaveVehicle() }
                if scene.riding?.seat == 0, scene.riding?.script.kind == .hoverCar {
                    // A hover car climbs and sinks, as desktop's Space and C.
                    HoldButton(systemImage: "chevron.up", label: "Up", size: 56) {
                        scene.verticalInput = 1
                    } onRelease: {
                        scene.verticalInput = 0
                    }
                    .offset(x: -100, y: -8)
                    HoldButton(systemImage: "chevron.down", label: "Down", size: 56) {
                        scene.verticalInput = -1
                    } onRelease: {
                        scene.verticalInput = 0
                    }
                    .offset(x: -78, y: -78)
                }
                if showsMenuItems {
                    RoundButton(systemImage: "xmark", label: "Stop Walking", size: 44) { stopWalking() }
                        .offset(x: -20, y: -(Self.bigSize + Self.gap))
                }
            } else {
                walkingButtons
            }
        }
    }

    @ViewBuilder private var walkingButtons: some View {
        HoldButton(systemImage: scene.flying ? "chevron.up" : "arrow.up", label: scene.flying ? "Up" : "Jump",
                   size: Self.bigSize) {
            if scene.flying { scene.verticalInput = 1 } else { scene.jump() }
        } onRelease: {
            if scene.flying { scene.verticalInput = 0 }
        }
        // Fly, right above Jump.
        RoundButton(systemImage: scene.flying ? "bird.fill" : "bird", label: scene.flying ? "Land" : "Fly",
                    size: 56, highlighted: scene.flying) {
            scene.setFlying(!scene.flying)
        }
        .offset(x: -(Self.bigSize - 56) / 2 - flyShift, y: -(Self.bigSize + Self.gap))
        if showsMenuItems {
            // Desktop's vehicle buttons: bring one of ours here, or make one.
            Menu {
                ForEach(SummonedVehicle.allCases) { vehicle in
                    Button(vehicle.name) { summon(vehicle) }
                }
            } label: {
                RoundButtonFace(systemImage: "car.fill", size: 44)
            }
            .accessibilityLabel("Summon a Vehicle")
            .offset(x: -(Self.bigSize - 44) / 2, y: -(Self.bigSize + 56 + Self.gap * 2))
        }
        // The row to Jump's left, centred on it.
        if scene.flying {
            HoldButton(systemImage: "chevron.down", label: "Down", size: 56) {
                scene.verticalInput = -1
            } onRelease: {
                scene.verticalInput = 0
            }
            .offset(rowOffset(at: 0, size: 56))
        }
        if showsMenuItems {
            GestureCircle()
                .offset(rowOffset(at: scene.flying ? 56 + Self.gap : 0, size: 56))
            RoundButton(systemImage: "xmark", label: "Stop Walking", size: 44) { stopWalking() }
                .offset(rowOffset(at: (scene.flying ? 56 + Self.gap : 0) + 56 + Self.gap, size: 44))
        }
    }

    /// Where a 56 point button goes round the big one, `degrees` anticlockwise from its right.
    private func ringOffset(degrees: Double) -> CGSize {
        let size: CGFloat = 56, radius = (Self.bigSize + size) / 2 + Self.gap + 4
        let angle = degrees * .pi / 180
        return CGSize(width: -(Self.bigSize - size) / 2 + radius * CGFloat(cos(angle)), height: -(Self.bigSize - size) / 2 - radius * CGFloat(sin(angle)))
    }

    /// Where a button of `size` goes in the row left of Jump, `before` points of buttons and
    /// gaps after Jump's own gap, centred on Jump's height.
    private func rowOffset(at before: CGFloat, size: CGFloat) -> CGSize {
        CGSize(width: -(Self.bigSize + Self.gap + before), height: -(Self.bigSize - size) / 2)
    }
}

/// A round button on the game controls.
struct RoundButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 56
    var highlighted = false
    /// A drawn icon, in place of the system image.
    var icon: AnyView?
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            RoundButtonFace(systemImage: systemImage, size: size, highlighted: highlighted, icon: icon)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct RoundButtonFace: View {
    var systemImage: String = ""
    var size: CGFloat = 56
    var highlighted = false
    var pressed = false
    /// A drawn icon, in place of the system image.
    var icon: AnyView?

    var body: some View {
        // A plain tinted fill rather than a blur material, which is redrawn every frame over
        // the 3D view, and reads more cleanly over the world.
        Circle()
            .fill(highlighted ? Color.accentColor.opacity(0.9) : Color.black.opacity(0.32))
            .overlay(Circle().strokeBorder(.white.opacity(highlighted ? 0.6 : 0.22), lineWidth: 1))
            .overlay {
                if let icon { icon } else {
                    Image(systemName: systemImage).font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .scaleEffect(pressed ? 0.9 : 1)
            .animation(.spring(duration: 0.15), value: pressed)
            .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
    }
}

/// A round button that acts while held: `onPress` when touched, `onRelease` when let go.
struct HoldButton: View {
    var systemImage: String = ""
    let label: String
    var size: CGFloat = 56
    /// A drawn icon, in place of the system image.
    var icon: AnyView?
    let onPress: () -> Void
    let onRelease: () -> Void
    @State private var pressed = false

    var body: some View {
        RoundButtonFace(systemImage: systemImage, size: size, pressed: pressed, icon: icon)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        Haptics.thump()
                        onPress()
                    }
                    .onEnded { _ in
                        pressed = false
                        onRelease()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                onPress()
                onRelease()
            }
    }
}

/// A stop sign, for the motorbike's Brake: a red octagon with a white rim and STOP.
struct StopSignIcon: View {
    let size: CGFloat

    var body: some View {
        Octagon()
            .fill(Color(red: 0.8, green: 0.1, blue: 0.1))
            .overlay(Octagon().inset(by: size * 0.03).stroke(.white, lineWidth: size * 0.03))
            .overlay(Text("STOP").font(.system(size: size * 0.2, weight: .heavy)).foregroundStyle(.white).fixedSize())
            .frame(width: size * 0.7, height: size * 0.7)
    }
}

/// A regular octagon with flat sides up, down, left and right.
struct Octagon: InsettableShape {
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        let radius = min(r.width, r.height) / 2 / cos(.pi / 8)
        var path = Path()
        for i in 0 ..< 8 {
            let angle = CGFloat(i) * .pi / 4 + .pi / 8
            let point = CGPoint(x: r.midX + cos(angle) * radius, y: r.midY + sin(angle) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> Octagon { Octagon(inset: inset + amount) }
}

/// A motorbike on its back wheel, for Wheelie: the system's motorbike (which faces right)
/// tipped back about its rear wheel, over a line of road.
struct WheelieIcon: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Image(systemName: "motorcycle.fill")
                .font(.system(size: size * 0.36, weight: .medium))
                .rotationEffect(.degrees(-35), anchor: .bottomLeading)
                .offset(x: size * 0.04, y: -size * 0.02)
            Capsule().frame(width: size * 0.5, height: size * 0.035).offset(y: size * 0.24)
        }
        .foregroundStyle(.white)
    }
}

/// A whole turn, for the snowboard's 360: the number in a circling arrow.
struct SpinIcon: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Image(systemName: "arrow.clockwise").font(.system(size: size * 0.6, weight: .light))
            Text("360").font(.system(size: size * 0.18, weight: .heavy)).fixedSize().offset(y: size * 0.02)
        }
        .foregroundStyle(.white)
    }
}

/// A snowboarder upside down under an arrow going over backwards, for Backflip.
struct BackflipIcon: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            Image(systemName: "arrow.counterclockwise").font(.system(size: size * 0.6, weight: .light))
            Image(systemName: "figure.snowboarding").font(.system(size: size * 0.26, weight: .semibold))
                .rotationEffect(.degrees(180))
                .offset(y: size * 0.02)
        }
        .foregroundStyle(.white)
    }
}

/// A foot pressing a pedal down, for Gas: a shoe tipped toe-down on a tilted pedal.
struct GasIcon: View {
    let size: CGFloat

    var body: some View {
        ZStack {
            // The pedal, hinged at the floor on the right.
            RoundedRectangle(cornerRadius: size * 0.02)
                .frame(width: size * 0.34, height: size * 0.05)
                .rotationEffect(.degrees(-28))
                .offset(x: size * 0.02, y: size * 0.13)
            Image(systemName: "shoe.fill")
                .font(.system(size: size * 0.3, weight: .medium))
                .rotationEffect(.degrees(-28))
                .offset(x: -size * 0.01, y: -size * 0.03)
            Capsule().frame(width: size * 0.46, height: size * 0.03).offset(y: size * 0.25)
        }
        .foregroundStyle(.white)
    }
}

/// The gestures, as a small round button: pick one to perform, or stop the one playing.
struct GestureCircle: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        Menu {
            if let gesture = session.ownGesture {
                Button("Stop \(gesture.name)", systemImage: "stop.fill") { session.stopGesture() }
            }
            ForEach(AvatarGesture.defaults, id: \.gesture.name) { item in
                Button(item.gesture.name) { session.performGesture(item.gesture) }
            }
        } label: {
            RoundButtonFace(systemImage: session.ownGesture == nil ? "hand.wave" : "hand.wave.fill", size: 56,
                            highlighted: session.ownGesture != nil)
        }
        .accessibilityLabel("Gestures")
    }
}
extension View {
    /// Fades out and lets touches through while `hidden`.
    func idleHidden(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1).allowsHitTesting(!hidden)
    }

    /// Too faint to see while `unseen`, but still there to touch. SwiftUI gives a view at
    /// opacity 0 no touches, so this keeps about a hundredth.
    func unseen(_ unseen: Bool) -> some View {
        opacity(unseen ? 0.011 : 1)
    }
}
#endif
