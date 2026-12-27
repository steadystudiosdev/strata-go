import SwiftUI
import SubstrataProtocol

/// Gestures our avatar can perform, as the desktop client's gesture buttons: everyone here
/// sees it wave, clap, dance or sit. Looping gestures play until stopped.
struct GestureButton: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        HStack(spacing: 8) {
            if let gesture = session.ownGesture {
                Button {
                    session.stopGesture()
                } label: {
                    Label("Stop \(gesture.name)", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
            }
            Menu {
                ForEach(AvatarGesture.defaults, id: \.gesture.name) { item in
                    Button(item.gesture.name) { session.performGesture(item.gesture) }
                }
            } label: {
                Label("Gestures", systemImage: "hand.wave")
            }
            .buttonStyle(.borderedProminent)
        }
        .labelStyle(.titleAndIcon)
        .font(.callout)
    }
}
