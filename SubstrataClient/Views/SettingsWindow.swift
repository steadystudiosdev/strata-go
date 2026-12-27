import SwiftUI
#if canImport(SafariServices)
import SafariServices
#endif

/// Settings, in a small window that opens from the button at the top left of the world:
/// account, display, AR, and the way to the map, chat and the other pages.
struct SettingsWindow: View {
    @EnvironmentObject private var session: WorldSession
    @Binding var showsDiagnostics: Bool
    /// The buttons over the world, out of sight but working, for filming the screen.
    @Binding var hidesButtons: Bool
    @AppStorage(BiometricUnlock.settingKey) private var unlockWithBiometrics = true
    let canOpenAR: Bool
    let close: () -> Void
    let openTuning: () -> Void
    let openAR: () -> Void
    let openServerPicker: () -> Void
    let openMenu: (() -> Void)?
    @State private var showsParcelAuctions = false
    /// Log in here, as a guest on a server just switched to, say.
    @State private var accountSheet: AccountSheet?
    @State private var asksToDeleteAccount = false
    @State private var noMailFor: String?
    @Environment(\.openURL) private var openURL

    /// The server's list of parcels up for auction, where a parcel can be bought.
    private var parcelAuctionsURL: URL {
        let host = session.connectedHost.isEmpty ? "substrata.info" : session.connectedHost
        return URL(string: "https://\(host)/parcel_auction_list") ?? URL(string: "https://substrata.info/parcel_auction_list")!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Settings").font(.headline)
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
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            // Scrolls only when the screen is too short for it (a phone held sideways).
            ViewThatFits(in: .vertical) {
                items
                ScrollView { items }
            }
        }
        .frame(width: 300)
        .frame(maxHeight: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
        .accountSheet($accountSheet, session: session)
        #if canImport(SafariServices) && !os(visionOS)
        .sheet(isPresented: $showsParcelAuctions) {
            SafariView(url: parcelAuctionsURL).ignoresSafeArea()
        }
        #endif
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 14) {
            account
            Divider()
            Toggle("Show diagnostics", isOn: $showsDiagnostics)
            Toggle("Hide buttons for filming", isOn: $hidesButtons)
            if BiometricUnlock.isAvailable {
                Toggle("\(BiometricUnlock.name) to log in", isOn: $unlockWithBiometrics)
            }
            row("Lighting and detail", systemImage: "slider.horizontal.3", action: openTuning)
            if canOpenAR {
                row("View in AR", systemImage: "arkit", action: openAR)
            }
            Button(action: openServerPicker) {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Server and world")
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
            row("Buy a parcel", systemImage: "cart", action: openParcelAuctions)
            if let openMenu {
                Divider()
                row("Map, chat and more", systemImage: "sidebar.left", action: openMenu)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var account: some View {
        if let user = session.loggedInUser {
            HStack {
                Image(systemName: "person.crop.circle.fill").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text(user.username).font(.subheadline.weight(.semibold))
                    Text(session.connectedHost).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Log Out", role: .destructive) { session.logOut() }
                    .font(.subheadline)
            }
            Button("Delete Account…", role: .destructive) { asksToDeleteAccount = true }
                .disabled(Safety.deletionAddress(host: session.connectedHost) == nil)
                .font(.footnote)
                .confirmationDialog("Delete your account?", isPresented: $asksToDeleteAccount, titleVisibility: .visible) {
                    Button("Email a Deletion Request", role: .destructive) { requestDeletion(of: user.username) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(deletionMessage)
                }
            if let address = noMailFor {
                Text("No email app is set up. Ask \(address) to delete your account, from the address you signed up with.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } else {
            HStack {
                Image(systemName: "person.crop.circle.badge.questionmark").font(.title2).foregroundStyle(.secondary)
                Text("Exploring as a guest").font(.subheadline)
                Spacer()
                if session.state == .connected {
                    Button("Log In") { session.clearAccountError(); accountSheet = .logIn }
                        .font(.subheadline)
                }
            }
        }
    }

    /// Accounts live on the server, so deleting one is a request to whoever runs it.
    private var deletionMessage: String {
        let host = session.connectedHost.isEmpty ? "substrata.info" : session.connectedHost
        if host == "substrata.info" {
            return "Accounts on substrata.info are run by Glare Technologies, the makers of Substrata. This opens an email asking them to delete your account and its data."
        }
        return "Your account belongs to \(host). This opens an email asking for it to be deleted."
    }

    private func requestDeletion(of username: String) {
        guard let url = Safety.deletionURL(username: username, host: session.connectedHost) else { return }
        openURL(url) { opened in
            if opened {
                // Nothing of the account stays on this phone.
                session.logOut()
            } else {
                noMailFor = Safety.deletionAddress(host: session.connectedHost)
            }
        }
    }

    /// In-app Safari view on iPhone and iPad; the system browser where there is none.
    private func openParcelAuctions() {
        #if canImport(SafariServices) && !os(visionOS)
        showsParcelAuctions = true
        #else
        openURL(parcelAuctionsURL)
        #endif
    }

    private func row(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#if canImport(SafariServices) && !os(visionOS)
/// A web page in Safari's own in-app view, shown as a sheet.
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
