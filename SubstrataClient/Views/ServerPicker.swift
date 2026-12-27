import SwiftUI
import SubstrataProtocol
import SubstrataWorld

/// Picks the server and world to be in: the main Substrata server or another one typed in,
/// and its main world, your own world or anyone's by name, or a pasted `sub://` link.
/// Opens from Settings in the world, from the menu ("Map, chat and more") and from the login
/// screen. `go` gets the place as a `sub://` link, which the caller follows as it would a
/// tapped one; going to another server is asked first, as a tapped link to one is.
struct ServerPicker: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.dismiss) private var dismiss
    let go: (SubURL) -> Void

    @State private var selectedHost = WireProtocol.defaultHost
    @State private var typesOtherHost = false
    @State private var otherHost = ""
    @State private var world = ""
    @State private var link = ""
    @State private var recents: [String] = []
    /// A place on another server, waiting for a yes.
    @State private var confirming: SubURL?
    @FocusState private var otherHostFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                serverSection
                worldSection
                linkSection
            }
            .navigationTitle("Server and World")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Go", action: tryGo)
                        .fontWeight(.semibold)
                        .disabled(destination == nil || isHere)
                }
            }
            .confirmationDialog("Switch to another server?",
                                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                                titleVisibility: .visible, presenting: confirming) { url in
                Button("Go to \(url.host)") { finish(url) }
            } message: { url in
                Text("You'll leave \(session.connectedHost) for \(url.host), a different Substrata server. Your login for \(session.connectedHost) isn't sent there. Only log in there if you trust it.")
            }
        }
        .onAppear(perform: start)
    }

    // MARK: - Sections

    private var serverSection: some View {
        Section {
            ForEach([WireProtocol.defaultHost] + recents, id: \.self) { host in
                Button {
                    selectedHost = host
                    typesOtherHost = false
                    otherHostFocused = false
                } label: {
                    serverRow(host, selected: !typesOtherHost && selectedHost == host)
                }
                .buttonStyle(.plain)
                .swipeActions {
                    if host != WireProtocol.defaultHost && host != session.connectedHost {
                        Button("Forget", role: .destructive) { forget(host) }
                    }
                }
            }
            Button {
                typesOtherHost = true
                otherHostFocused = true
            } label: {
                HStack {
                    Label("Other server", systemImage: "server.rack")
                    Spacer()
                    if typesOtherHost { checkmark }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if typesOtherHost {
                TextField("example.com", text: $otherHost)
                    .focused($otherHostFocused)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit(tryGo)
            }
        } header: {
            Text("Server")
        } footer: {
            if typesOtherHost && !otherHost.isEmpty && SubURL.serverHost(otherHost) == nil {
                Text("Type a server name such as example.com, or an address such as 192.168.1.20, without a port or path.")
                    .foregroundStyle(.red)
            } else if let saved = chosenHost.flatMap { session.savedUsername(for: $0) } {
                Text("Logs in as \(saved) on this server. Logins are saved for each server separately.")
            } else {
                Text("Logins are saved for each server separately.")
            }
        }
    }

    private func serverRow(_ host: String, selected: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(host == WireProtocol.defaultHost ? "Substrata" : host)
                Text(subtitle(for: host))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if selected { checkmark }
        }
        .contentShape(Rectangle())
    }

    private func subtitle(for host: String) -> String {
        var parts = [host == WireProtocol.defaultHost ? "\(host), the main server" : "Used before"]
        if session.state.isActive && host.lowercased() == session.connectedHost.lowercased() { parts.append("you're here") }
        return parts.joined(separator: " · ")
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
    }

    private var worldSection: some View {
        Section {
            TextField("Main world", text: $world)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(tryGo)
            HStack {
                Button("Main world") { world = "" }
                    .disabled(world.isEmpty)
                if let me = myUsername {
                    Spacer()
                    Button("My world (\(me))") { world = me }
                        .disabled(world == me)
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        } header: {
            Text("World")
        } footer: {
            Text("Leave blank for the server's main world. Personal worlds are named after their owner, so type a username to visit theirs. You'll arrive at the world's spawn point.")
        }
        .disabled(pastedLink != nil)
    }

    private var linkSection: some View {
        Section {
            TextField("sub://substrata.info/name?x=0&y=0&z=2", text: $link)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(tryGo)
        } header: {
            Text("Or paste a link")
        } footer: {
            if !trimmedLink.isEmpty && pastedLink == nil {
                Text("This isn't a sub:// link to a server we can connect to.").foregroundStyle(.red)
            } else {
                Text("A sub:// link takes you to that server, world and place, and goes before the choices above.")
            }
        }
    }

    // MARK: - Choosing

    private var myUsername: String? {
        guard let user = session.loggedInUser, let host = chosenHost,
              host.lowercased() == session.connectedHost.lowercased() else { return nil }
        return user.username
    }

    /// The server picked above, checked; nil while a typed one isn't a server name.
    private var chosenHost: String? {
        typesOtherHost ? SubURL.serverHost(otherHost) : selectedHost
    }

    private var trimmedLink: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The pasted link, when it is a whole `sub://` link with a server we can connect to.
    private var pastedLink: SubURL? {
        guard !trimmedLink.isEmpty, let url = SubURL(trimmedLink),
              let host = SubURL.serverHost(url.host), host == url.host.lowercased() else { return nil }
        var tidied = url
        tidied.host = host
        return tidied
    }

    /// Where Go takes us, as a link.
    private var destination: SubURL? {
        if !trimmedLink.isEmpty { return pastedLink }
        guard let host = chosenHost else { return nil }
        return Self.link(host: host, world: world)
    }

    /// Whether Go would take us nowhere new: this server and world, with no place given.
    private var isHere: Bool {
        guard let url = destination else { return false }
        return url.position == nil && url.parcel == nil && session.isCurrent(host: url.host, world: url.world)
    }

    /// A `sub://` link to `world` on `host`, with no place in it (the spawn point).
    static func link(host: String, world: String) -> SubURL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let name = world.trimmingCharacters(in: .whitespaces)
        let path = name.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return SubURL("sub://\(host)/\(path)")
    }

    private func start() {
        recents = session.recentServers
        let current = session.state.isActive ? session.connectedHost : session.host.trimmingCharacters(in: .whitespaces)
        if current.lowercased() == WireProtocol.defaultHost || recents.contains(current.lowercased()) {
            selectedHost = current.lowercased()
        } else if let typed = SubURL.serverHost(current) {
            typesOtherHost = true
            otherHost = typed
        }
        world = session.worldName.trimmingCharacters(in: .whitespaces)
    }

    private func forget(_ host: String) {
        session.forgetServer(host)
        recents = session.recentServers
        if selectedHost == host { selectedHost = WireProtocol.defaultHost }
    }

    private func tryGo() {
        guard let url = destination, !isHere else { return }
        if session.state.isActive && url.host.lowercased() != session.connectedHost.lowercased() {
            confirming = url
        } else {
            finish(url)
        }
    }

    private func finish(_ url: SubURL) {
        dismiss()
        go(url)
    }
}

/// The current server and world in a line, for the rows that open the picker.
struct ServerWorldSummary: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        let host = session.state.isActive ? session.connectedHost : session.host.trimmingCharacters(in: .whitespaces)
        let world = session.worldName.trimmingCharacters(in: .whitespaces)
        Text("\(host) · \(world.isEmpty ? "main world" : world)")
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
