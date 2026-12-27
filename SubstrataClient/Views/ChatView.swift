import SwiftUI
import SubstrataProtocol
import SubstrataRender

/// The world's chat, and who is here. Chat needs a login, as the server refuses chat from
/// anyone who isn't logged in.
struct ChatView: View {
    @EnvironmentObject private var session: WorldSession
    @State private var tab: Tab = .chat
    @State private var draft = ""
    @FocusState private var typing: Bool
    /// Someone being reported, from a long press on their chat line.
    @State private var report: ReportTarget?

    enum Tab: Hashable { case chat, people }

    var body: some View {
        VStack(spacing: 0) {
            // Typing, the keyboard leaves little room for the chat: the tabs make way.
            if !typing {
                Picker("Show", selection: $tab) {
                    Text("Chat").tag(Tab.chat)
                    Text("People (\(peopleCount))").tag(Tab.people)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }

            switch tab {
            case .chat:
                lines
                Divider()
                composer
            case .people:
                PeopleList()
            }
        }
        .navigationTitle("Chat")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onReceive(session.avatarChanges) { avatarTick &+= 1 }
        .sheet(item: $report) { ReportSheet(target: $0) }
        .onAppear { session.chatIsVisible = true }
        .onDisappear { session.chatIsVisible = false }
    }

    /// Counts avatar changes, so the people count follows them.
    @State private var avatarTick = 0

    private var peopleCount: Int {
        let _ = avatarTick
        return session.otherAvatars.count
    }

    private var lines: some View {
        ScrollViewReader { proxy in
            List(session.chat) { line in
                ChatLineRow(line: line)
                    .listRowSeparator(.hidden)
                    // A long press on someone's line reports or blocks them.
                    .contextMenu {
                        if case .message(isOwn: false) = line.kind {
                            PersonSafetyMenu(name: line.sender, said: line.text, report: $report)
                        }
                    }
                    .id(line.id)
            }
            .listStyle(.plain)
            // Dragging the chat down puts the keyboard away.
            .dismissesKeyboardOnScroll()
            .overlay {
                if session.chat.isEmpty {
                    ContentUnavailableView(
                        "No messages yet",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(session.state == .connected
                                          ? "Chat from everyone in this world shows up here."
                                          : "Connect to a server to see the chat.")
                    )
                }
            }
            .onChange(of: session.chat.last?.id, initial: true) { _, last in
                guard let last else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        let reason = session.chatUnavailableReason
        return HStack(spacing: 8) {
            TextField(reason ?? "Say something", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .submitLabel(.send)
                .onSubmit(send)
                .disabled(reason != nil)
            #if canImport(UIKit)
            if typing { HideKeyboardButton() }
            #endif
            Button("Send", systemImage: "paperplane.fill", action: send)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderedProminent)
                .disabled(reason != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal)
        .padding(.vertical, typing ? 8 : 16)
        // A swipe down on the box puts the keyboard away too, without sending.
        .gesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.height > 30 { typing = false }
        })
    }

    private func send() {
        session.sendChat(draft)
        draft = ""
        typing = true
    }
}

private struct ChatLineRow: View {
    let line: WorldSession.ChatLine

    var body: some View {
        switch line.kind {
        case .notice:
            Text("\(Text(line.sender).bold()) \(line.text)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        case .message(let isOwn):
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(line.shownSender)
                        .font(.subheadline.bold())
                        .foregroundStyle(isOwn ? Color.accentColor : NameColour.colour(for: line.sender))
                    Spacer()
                    Text(line.date, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(line.text)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Everyone else in the world, nearest first, with how far away they are.
struct PeopleList: View {
    @EnvironmentObject private var session: WorldSession
    @State private var report: ReportTarget?
    /// Counts avatar changes, so the list follows them.
    @State private var avatarTick = 0

    var body: some View {
        let _ = avatarTick
        let me = session.ownAvatarPosition
        let people = session.world.otherAvatars(nearestTo: me)
        List {
            Section {
                ForEach(people, id: \.uid) { avatar in
                    HStack {
                        Image(systemName: avatar.isChatBot ? "bubble.left.circle.fill" : "person.circle.fill")
                            .foregroundStyle(NameColour.colour(for: avatar.name))
                        VStack(alignment: .leading) {
                            Text(avatar.displayName)
                            if avatar.isChatBot {
                                Text("Chatbot").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(distance(from: me, to: avatar.position))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        // Reaching Report and Block without a long press.
                        Menu {
                            PersonSafetyMenu(name: avatar.name, report: $report)
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Report or block \(avatar.displayName)")
                    }
                    .opacity(session.isBlocked(avatar.name) ? 0.4 : 1)
                    .contextMenu { PersonSafetyMenu(name: avatar.name, report: $report) }
                }
            } footer: {
                if people.isEmpty {
                    Text(session.state == .connected ? "Nobody else is here right now." : "Connect to a server to see who is here.")
                } else {
                    Text("Tap \(Image(systemName: "ellipsis.circle")) to report or block someone.")
                }
            }
            BlockedPeopleSection()
        }
        .sheet(item: $report) { ReportSheet(target: $0) }
        .onReceive(session.avatarChanges) { avatarTick &+= 1 }
    }

    private func distance(from a: SIMD3<Double>, to b: SIMD3<Double>) -> String {
        let d = b - a
        let metres = (d * d).sum().squareRoot()
        return metres < 1000 ? "\(Int(metres.rounded())) m" : String(format: "%.1f km", metres / 1000)
    }
}

/// A steady colour per name, the same as the person's figure in the 3D view.
enum NameColour {
    static func colour(for name: String) -> Color {
        let c = SubstrataRender.NameColour.rgb(for: name)
        return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))
    }
}
