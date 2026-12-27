import SwiftUI
import SubstrataProtocol
import SubstrataWorld

/// A small round map of the parcels around us, north up, with their names, the people nearby
/// and us in the middle. Tap a spot to teleport there.
struct MiniMap: View {
    @EnvironmentObject private var session: WorldSession
    /// Teleports to a point (the world's x and y).
    let teleport: (SIMD2<Double>) -> Void
    var size: CGFloat = 132
    /// Metres from the middle to the edge.
    var range: Double = 60

    var body: some View {
        // Our position isn't published every step, so redraw a few times a second.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            Canvas { context, canvasSize in
                draw(in: &context, size: canvasSize)
            }
        }
        .frame(width: size, height: size)
        .background(Color.black.opacity(0.4))
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 1))
        .overlay(alignment: .top) {
            Text("N").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.7)).padding(.top, 3)
        }
        .contentShape(Circle())
        .onTapGesture { point in
            teleport(transform.world(point))
        }
        .accessibilityLabel("Mini-map")
        .accessibilityHint("Tap a spot to teleport there.")
    }

    private var here: SIMD2<Double> {
        let p = session.ownAvatarPosition
        return SIMD2(p.x, p.y)
    }

    private var transform: MapTransform {
        MapTransform(centre: here, zoom: Double(size) / (2 * range), size: CGSize(width: size, height: size))
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let map = transform
        let world = session.world
        let reach = range * 1.5
        var named: [(distance: Double, parcel: Parcel)] = []
        for parcel in world.parcels.values where parcel.vertices.count >= 3 {
            let gap = parcel.centre - here
            let distance = (gap * gap).sum().squareRoot()
            guard distance < reach + 40 else { continue }
            var path = Path()
            path.move(to: map.screen(parcel.vertices[0]))
            for v in parcel.vertices.dropFirst() { path.addLine(to: map.screen(v)) }
            path.closeSubpath()
            context.fill(path, with: .color(.white.opacity(0.06)))
            context.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 0.75)
            if distance < range { named.append((distance, parcel)) }
        }
        // Names of the nearest few, so they don't pile up.
        named.sort { $0.distance < $1.distance }
        for entry in named.prefix(6) {
            let title = entry.parcel.title.isEmpty ? "\(entry.parcel.id.value)" : entry.parcel.title
            let text = Text(String(title.prefix(18)))
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
            context.draw(text, at: map.screen(entry.parcel.centre))
        }
        // Everyone else: bots yellow, people red.
        let own = session.handshake?.clientAvatarUID
        for avatar in world.avatars.values where avatar.uid != own {
            let p = map.screen(SIMD2(avatar.position.x, avatar.position.y))
            let dot = Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
            context.fill(dot, with: .color(avatar.isChatBot ? .yellow : .red))
        }
        // Us, pointing the way we face.
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let heading = Double(session.walking?.heading ?? 0)
        var arrow = Path()
        arrow.move(to: CGPoint(x: 7, y: 0))
        arrow.addLine(to: CGPoint(x: -5, y: 4.5))
        arrow.addLine(to: CGPoint(x: -2.5, y: 0))
        arrow.addLine(to: CGPoint(x: -5, y: -4.5))
        arrow.closeSubpath()
        // The world's y is north, the screen's y is down.
        let turned = arrow.applying(CGAffineTransform(rotationAngle: -heading))
            .applying(CGAffineTransform(translationX: centre.x, y: centre.y))
        context.fill(turned, with: .color(.accentColor))
        context.stroke(turned, with: .color(.white), lineWidth: 1)
    }
}
