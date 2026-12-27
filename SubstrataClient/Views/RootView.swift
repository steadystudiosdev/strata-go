import SwiftUI

/// What the detail column shows.
enum DetailPage: Hashable {
    /// `world3D` is the old viewer layout, reached only by benchmark launches (no menu row):
    /// people enter the world through "Enter the World".
    case map, world3D, chat, assets, log, avatar
}

struct RootView: View {
    @EnvironmentObject private var session: WorldSession
    /// Starts as nil (showing the map) so that on iPhone the app opens on the connect screen,
    /// and tapping World Map there counts as a change of selection.
    @State private var page: DetailPage? = BenchmarkConfig.current == nil ? nil : .world3D
    /// A benchmark measures the 3D view on its own: with the sidebar open (as a big landscape
    /// phone can restore it) it covered 40% of the screen and SwiftUI cost time every frame.
    @State private var columns: NavigationSplitViewVisibility = BenchmarkConfig.current == nil ? .automatic : .detailOnly

    var body: some View {
        // NavigationSplitView gives a sidebar on iPad and Vision Pro and a stack on iPhone.
        NavigationSplitView(columnVisibility: $columns) {
            ConnectView(page: $page)
                .navigationTitle(AppName.display)
        } detail: {
            NavigationStack {
                switch page {
                case .log: ConnectionLogView()
                case .assets: AssetCheckView()
                // Afresh for each connection (see AppFlowView), but not mid-benchmark.
                case .world3D: World3DView().id(BenchmarkConfig.current == nil ? session.connectionGeneration : 0)
                case .chat: ChatView()
                case .avatar: AvatarSettingsView()
                case .map, nil: WorldMapView()
                }
            }
        }
        .task { startBenchmarkIfAsked() }
    }

    /// The benchmark launch mode connects and turns objects on by itself.
    private func startBenchmarkIfAsked() {
        guard let config = BenchmarkConfig.current, !session.state.isActive else { return }
        if let host = config.host { session.host = host }
        if let world = config.worldName { session.worldName = world }
        session.setLoadsObjects(true)
        BenchmarkLog.note("connecting to \(session.host)")
        session.connect()
    }
}

struct ConnectView: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.enterWorld) private var enterWorld
    @Binding var page: DetailPage?
    @State private var accountSheet: AccountSheet?
    @State private var showsServerPicker = false
    /// Counts world and avatar changes, so the counts below follow them.
    @State private var worldTick = 0

    var body: some View {
        let _ = worldTick
        // A List rather than a Form, so the rows below can select the detail page.
        List(selection: $page) {
            if let enterWorld {
                Section {
                    Button(action: enterWorld) {
                        Label("Enter the World", systemImage: "figure.walk")
                            .font(.headline)
                    }
                    .disabled(session.state != .connected)
                }
            }
            Section("Server") {
                Button {
                    showsServerPicker = true
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Server and world").foregroundStyle(.primary)
                                ServerWorldSummary().font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "globe")
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.state == .connecting)
            }

            Section {
                Button(session.state.isActive ? "Disconnect" : "Connect") {
                    session.state.isActive ? session.disconnect() : session.connect()
                }
            } footer: {
                Text(statusText)
            }

            if session.state == .connected {
                AccountSection(sheet: $accountSheet)
            }

            Section("View") {
                NavigationLink(value: DetailPage.map) {
                    Label("World Map", systemImage: "map")
                }
                NavigationLink(value: DetailPage.chat) {
                    Label("Chat", systemImage: "bubble.left.and.bubble.right")
                }
                .badge(session.unreadChat)
                NavigationLink(value: DetailPage.assets) {
                    Label("Models and Textures", systemImage: "cube.transparent")
                }
                NavigationLink(value: DetailPage.log) {
                    Label("Connection Log", systemImage: "list.bullet.rectangle")
                }
            }

            if let handshake = session.handshake {
                Section("Server") {
                    LabeledContent("Protocol", value: "\(handshake.serverProtocolVersion)")
                    LabeledContent("Your avatar", value: "\(handshake.clientAvatarUID)")
                    if let rtt = session.roundTripTime {
                        LabeledContent("Ping", value: rtt.formatted(.units(allowed: [.milliseconds], width: .narrow)))
                    }
                    LabeledContent("Messages received", value: session.messagesReceived.formatted())
                }
            }

            if let details = session.worldDetails {
                Section("World") {
                    LabeledContent("Name", value: details.name.isEmpty ? "Main world" : details.name)
                    if !details.description.isEmpty {
                        Text(details.description).font(.footnote)
                    }
                    LabeledContent("Parcels", value: session.world.parcels.count.formatted())
                    LabeledContent("Objects loaded", value: session.world.objects.count.formatted())
                    LabeledContent("People here", value: peopleHere.formatted())
                }
            }
        }
        .accountSheet($accountSheet, session: session)
        .sheet(isPresented: $showsServerPicker) {
            // Connects there (the picker asks first for another server); the world opens
            // afresh for the new connection when we go back in.
            ServerPicker { url in _ = session.visit(url) }
        }
        .onReceive(session.worldChanges) { worldTick &+= 1 }
        .onReceive(session.avatarChanges) { worldTick &+= 1 }
    }

    /// Everyone else in the world.
    private var peopleHere: Int {
        return session.otherAvatars.count
    }

    private var statusText: String {
        switch session.state {
        case .disconnected: "Not connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .failed(let reason): "Failed: \(reason)"
        }
    }
}

/// Shows what the connection has done so far. Stands in for the 3D world view
/// until the RealityKit renderer arrives.
struct ConnectionLogView: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        if session.log.isEmpty {
            ContentUnavailableView(
                "Not connected",
                systemImage: "globe",
                description: Text("Connect to a server to see the handshake and world details here. The 3D world view comes later.")
            )
        } else {
            List(session.log) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.text).font(.callout.monospaced())
                    Text(line.date, format: .dateTime.hour().minute().second())
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Connection")
        }
    }
}

#Preview {
    RootView().environmentObject(WorldSession(credentialStore: InMemoryCredentialStore()))
}
