#if os(iOS)
import SwiftUI
import SubstrataProtocol
import SubstrataWorld

/// One button at the bottom of the world that fans out the less frequent actions in an arc:
/// emotes, photo mode, vehicles, the view (first or third person, or the 3D orbit), AR and
/// build. Chat has its own button.
struct RadialMenu: View {
    @EnvironmentObject private var session: WorldSession
    let firstPerson: Bool
    let canOpenAR: Bool
    /// Filming: the button can't be seen until it is tapped open.
    let filming: Bool
    /// Switches between first and third person.
    let camera: () -> Void
    /// Stops walking, for the 3D orbit view around the world.
    let orbit: () -> Void
    let summon: (SummonedVehicle) -> Void
    let openAR: () -> Void
    let photo: () -> Void
    @State private var open = false

    /// Distance from the centre button to each item.
    static let radius: CGFloat = 104

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.clear.frame(width: Self.radius * 2 + 64, height: Self.radius + 64)
            if open {
                emotes.offset(Self.offset(0))
                item(1, "Photo", systemImage: "camera.fill", action: photo)
                vehicles.offset(Self.offset(2))
                views.offset(Self.offset(3))
                item(4, "AR", systemImage: "arkit", enabled: canOpenAR, action: openAR)
                item(5, "Build", systemImage: "hammer.fill", enabled: false, caption: "Soon") {}
            }
            Button {
                Haptics.tap()
                withAnimation(.spring(duration: 0.3, bounce: 0.3)) { open.toggle() }
            } label: {
                RoundButtonFace(systemImage: "plus", size: 52, highlighted: open)
                    .rotationEffect(.degrees(open ? 45 : 0))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Close Actions" : "Actions")
            .unseen(filming && !open)
        }
    }

    /// How many items fan out.
    static let count = 6

    /// Item `index`, from the left round to the right, above the centre button.
    static func offset(_ index: Int) -> CGSize {
        let angle = Double.pi - Double(index) * Double.pi / Double(count - 1)
        return CGSize(width: radius * cos(angle), height: -radius * sin(angle) - 4)
    }

    private func item(_ index: Int, _ label: String, systemImage: String, enabled: Bool = true,
                      caption: String? = nil, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            withAnimation(.snappy) { open = false }
            action()
        } label: {
            face(label: caption ?? label, systemImage: systemImage)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .offset(Self.offset(index))
        .transition(.scale(scale: 0.3).combined(with: .opacity))
    }

    private var emotes: some View {
        Menu {
            if let gesture = session.ownGesture {
                Button("Stop \(gesture.name)", systemImage: "stop.fill") {
                    session.stopGesture()
                    open = false
                }
            }
            ForEach(AvatarGesture.defaults, id: \.gesture.name) { entry in
                Button(entry.gesture.name) {
                    session.performGesture(entry.gesture)
                    open = false
                }
            }
        } label: {
            face(label: "Emotes", systemImage: session.ownGesture == nil ? "hand.wave" : "hand.wave.fill")
        }
        .accessibilityLabel("Emotes")
        .transition(.scale(scale: 0.3).combined(with: .opacity))
    }

    /// The other views: the other of first and third person, and the 3D orbit.
    private var views: some View {
        Menu {
            Button(firstPerson ? "Third Person" : "First Person",
                   systemImage: firstPerson ? "person.fill" : "eye.fill") {
                camera()
                open = false
            }
            Button("3D Orbit", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") {
                open = false
                orbit()
            }
        } label: {
            face(label: "View", systemImage: "eye.fill")
        }
        .accessibilityLabel("View")
        .transition(.scale(scale: 0.3).combined(with: .opacity))
    }

    /// Desktop's vehicle buttons: bring one of ours here, or make one.
    private var vehicles: some View {
        Menu {
            ForEach(SummonedVehicle.allCases) { vehicle in
                Button(vehicle.name) {
                    summon(vehicle)
                    open = false
                }
            }
        } label: {
            face(label: "Vehicle", systemImage: "car.fill")
        }
        .accessibilityLabel("Summon a Vehicle")
        .transition(.scale(scale: 0.3).combined(with: .opacity))
    }

    private func face(label: String, systemImage: String) -> some View {
        VStack(spacing: 3) {
            RoundButtonFace(systemImage: systemImage, size: 46)
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 2)
        }
    }
}
#endif
