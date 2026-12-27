import SwiftUI
import SubstrataProtocol

/// Talking to an AI avatar: its replies and what we said since we met it, with a box to say
/// more. Replies only we can see (a private conversation) are marked.
struct BotChatPanel: View {
    @EnvironmentObject private var session: WorldSession
    let bot: Avatar
    let close: () -> Void
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        let lines = session.conversation(with: bot.uid)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(bot.name.isEmpty ? "AI avatar" : bot.name) \(Avatar.botMark)").font(.headline)
                    // Typing, the keyboard leaves little room: one line will do.
                    if !typing {
                        Text(lines.contains(where: \.isPrivate) ? "Private conversation" : "AI avatar, everyone nearby can hear")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.bold))
                        .padding(8)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, typing ? 6 : 10)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if lines.isEmpty {
                            Text("Face \(bot.name.isEmpty ? "it" : bot.name) for a moment and it will greet you, or say hello.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(lines) { line in
                            BotChatBubble(line: line).id(line.id)
                        }
                    }
                    .padding(12)
                }
                // Dragging the conversation down puts the keyboard away.
                .dismissesKeyboardOnScroll()
                .onChange(of: lines.last?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
            Divider()
            if let reason = session.chatUnavailableReason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                HStack {
                    TextField("Say something", text: $draft)
                        .focused($typing)
                        .submitLabel(.send)
                        .onSubmit(send)
                    #if canImport(UIKit)
                    if typing { HideKeyboardButton() }
                    #endif
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                // A swipe down on the box puts the keyboard away too, without sending.
                .gesture(DragGesture(minimumDistance: 20).onEnded { value in
                    if value.translation.height > 30 { typing = false }
                })
            }
        }
        .frame(width: 320)
        .frame(maxHeight: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
    }

    private func send() {
        session.sendChat(draft)
        draft = ""
        Haptics.tap()
    }
}

private struct BotChatBubble: View {
    let line: WorldSession.ChatLine

    var body: some View {
        let own = line.kind == .message(isOwn: true)
        HStack {
            if own { Spacer(minLength: 40) }
            VStack(alignment: own ? .trailing : .leading, spacing: 2) {
                if line.isPrivate {
                    Label("Only you", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(line.text)
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(own ? AnyShapeStyle(Color.accentColor.opacity(0.85)) : AnyShapeStyle(.quaternary),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(own ? .white : .primary)
            }
            if !own { Spacer(minLength: 40) }
        }
    }
}
