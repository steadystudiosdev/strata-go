import SwiftUI

/// Which account form is showing.
enum AccountSheet: String, Identifiable {
    case logIn, signUp
    var id: String { rawValue }
}

/// The account part of the connect screen: who is logged in, and buttons to log in, sign up or log out.
///
/// The sheet itself is presented by the screen (`accountSheet(_:)` on its List), not from inside
/// this section. List rows are lazily rebuilt as the session publishes (ping, message counts), and a
/// sheet attached to a row can be dismissed by that rebuild, which made the first Log In tap bounce.
struct AccountSection: View {
    @EnvironmentObject private var session: WorldSession
    @Binding var sheet: AccountSheet?

    var body: some View {
        Section("Account") {
            if let user = session.loggedInUser {
                LabeledContent("Logged in as", value: user.username)
                NavigationLink(value: DetailPage.avatar) {
                    Label("Avatar", systemImage: "person.crop.circle")
                }
                Button("Log Out", role: .destructive) { session.logOut() }
            } else if case .loggingIn(automatic: true) = session.accountRequest {
                HStack {
                    ProgressView()
                    Text("Logging in…").foregroundStyle(.secondary)
                }
            } else {
                Button("Log In") { session.clearAccountError(); sheet = .logIn }
                Button("Sign Up") { session.clearAccountError(); sheet = .signUp }
                if case .failed(let message) = session.accountRequest, sheet == nil {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .disabled(session.state != .connected)
    }
}

extension View {
    /// Presents the log-in and sign-up forms, and closes them once logged in or disconnected.
    func accountSheet(_ sheet: Binding<AccountSheet?>, session: WorldSession) -> some View {
        self
            .sheet(item: sheet) { which in
                NavigationStack {
                    switch which {
                    case .logIn: LogInForm()
                    case .signUp: SignUpForm()
                    }
                }
                .environmentObject(session)
            }
            .onChange(of: session.loggedInUser) { _, user in
                if user != nil { sheet.wrappedValue = nil }
            }
            .onChange(of: session.state) { _, state in
                if state != .connected { sheet.wrappedValue = nil }
            }
    }
}

struct LogInForm: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true

    var body: some View {
        Form {
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit(submit)
                Toggle("Stay logged in", isOn: $remember)
            } footer: {
                Text("Your login is saved in this device's Keychain.")
            }

            AccountRequestStatus()

            if let url = session.passwordResetURL {
                Section {
                    Button("Forgot password?") { openURL(url) }
                }
            }
        }
        .navigationTitle("Log In")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Log In", action: submit)
                    .disabled(username.isEmpty || password.isEmpty || session.accountRequest.isPending)
            }
        }
        .onAppear { username = session.savedUsername ?? "" }
    }

    private func submit() {
        guard !username.isEmpty, !password.isEmpty else { return }
        session.logIn(username: username, password: password, remember: remember)
    }
}

struct SignUpForm: View {
    @EnvironmentObject private var session: WorldSession
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        Form {
            Section {
                TextField("Username", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password (6 or more characters)", text: $password)
                    .textContentType(.newPassword)
                    .onSubmit(submit)
            } footer: {
                Text("Creates an account on \(session.connectedHost) and logs you in. Your login is saved in this device's Keychain.")
            }

            AccountRequestStatus()
        }
        .navigationTitle("Sign Up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sign Up", action: submit)
                    .disabled(username.isEmpty || email.isEmpty || password.isEmpty || session.accountRequest.isPending)
            }
        }
    }

    private func submit() {
        session.signUp(username: username, email: email, password: password)
    }
}

/// Progress or the server's error message, under a login or sign-up form.
private struct AccountRequestStatus: View {
    @EnvironmentObject private var session: WorldSession

    var body: some View {
        switch session.accountRequest {
        case .loggingIn, .signingUp:
            Section {
                HStack {
                    ProgressView()
                    Text("Waiting for the server…").foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        case .none:
            EmptyView()
        }
    }
}
