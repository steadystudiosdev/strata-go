import SwiftUI

/// The world's chat in a drawer that slides out from the right edge of the world. Swipe it
/// back to the right, or tap Close, to put it away.
struct ChatDrawer: View {
    let close: () -> Void
    @State private var drag: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Chat").font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .padding(8)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Chat")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            ChatView()
        }
        .frame(width: 360)
        .frame(maxHeight: .infinity)
        .background(.regularMaterial)
        .offset(x: max(drag, 0))
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { drag = $0.translation.width }
                .onEnded { value in
                    if value.translation.width > 100 || value.predictedEndTranslation.width > 200 {
                        close()
                    }
                    withAnimation(.snappy) { drag = 0 }
                }
        )
    }
}

/// The tab at the right edge that pulls the chat drawer out, with the count of unread lines.
struct ChatDrawerTab: View {
    @EnvironmentObject private var session: WorldSession
    /// Smaller, for the corner under Settings.
    var compact = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(compact ? .footnote : .body)
                if session.unreadChat > 0 {
                    Text("\(min(session.unreadChat, 99))")
                        .font((compact ? Font.caption2 : .caption).weight(.bold).monospacedDigit())
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, compact ? 9 : 10)
            .frame(minWidth: compact ? 44 : nil, minHeight: compact ? 36 : nil)
            .foregroundStyle(.white)
            .background(session.unreadChat > 0 ? Color.accentColor.opacity(0.9) : Color.black.opacity(0.32),
                        in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(session.unreadChat > 0 ? "Chat, \(session.unreadChat) unread" : "Chat")
    }
}
