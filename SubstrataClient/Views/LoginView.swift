import SwiftUI

/// The first screen: connects to the server by itself and asks you to log in, sign up, or carry on
/// as a guest. Once logged in (by hand or with the saved login) it calls `onEnter`.
struct LoginView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case logIn = "Log In"
        case signUp = "Sign Up"
        var id: String { rawValue }
    }

    @EnvironmentObject private var session: WorldSession
    @Environment(\.openURL) private var openURL
    let onEnter: () -> Void

    @State private var mode = Mode.logIn
    @State private var username = ""
    @State private var email = ""
    @State private var password = ""
    @State private var remember = true
    @AppStorage(BiometricUnlock.settingKey) private var unlockWithBiometrics = true
    /// Face ID has been asked once this launch, so it isn't asked again by itself.
    @State private var askedBiometrics = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var showsServer = false
    @State private var showsReset = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case username, email, password }

    /// A phone held sideways: short and wide.
    private var isCompact: Bool { verticalSizeClass == .compact }

    var body: some View {
        ZStack {
            LoginBackground()
            GeometryReader { proxy in
                ScrollViewReader { scroller in
                    ScrollView {
                        Group {
                            if isCompact { landscapeLayout } else { portraitLayout }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, isCompact ? 12 : 32)
                        // Centred when it fits; scrolls when the keyboard leaves too little room.
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                    #endif
                    .onChange(of: focus) { _, field in
                        guard let field else { return }
                        withAnimation { scroller.scrollTo(field, anchor: .center) }
                    }
                }
            }
        }
        // Black and white, like the app icon: dark materials and controls, white accents.
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .onAppear {
            username = session.savedUsername ?? ""
            // With Face ID on, the saved login waits for a face before it goes out.
            if !askedBiometrics {
                session.savedLoginNeedsUnlock = BiometricUnlock.isOn && BiometricUnlock.isAvailable
            }
            connectIfNeeded()
            unlockIfReady()
        }
        .onChange(of: session.state) { _, _ in unlockIfReady() }
        .onChange(of: session.loggedInUser) { _, user in
            if user != nil {
                session.savedLoginNeedsUnlock = false
                Haptics.success()
                onEnter()
            }
        }
        .onChange(of: session.accountRequest) { _, request in
            if case .failed = request { Haptics.failure() }
        }
        .sheet(isPresented: $showsReset) {
            PasswordResetSheet(url: session.passwordResetURL)
                .tint(.accentColor)   // the login screen's white tint is for its own black page
        }
    }

    // MARK: - Parts

    /// Stacked: the title above one card with everything in it.
    private var portraitLayout: some View {
        VStack(spacing: 24) {
            header
            card
        }
        .frame(maxWidth: 400)
    }

    /// Side by side: the title, guest entry and server on the left, the form on the right, so
    /// it all fits the height of a phone held sideways.
    private var landscapeLayout: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(spacing: 14) {
                header
                connectionLine
            }
            .frame(maxWidth: 300)
            card
        }
        .frame(maxWidth: 760)
    }

    private var header: some View {
        VStack(spacing: isCompact ? 2 : 6) {
            Image("Visor")
                .resizable()
                .scaledToFit()
                .frame(width: isCompact ? 76 : 100)
                .foregroundStyle(.white)
                .padding(.bottom, isCompact ? 6 : 8)
                .accessibilityHidden(true)
            Text(AppName.display)
                .font(isCompact ? .title.weight(.heavy) : .largeTitle.weight(.heavy))
                .foregroundStyle(.white)
            Text(AppName.tagline)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 270)
        }
        .padding(.top, isCompact ? 0 : 8)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: isCompact ? 10 : 14) {
            if case .loggingIn(automatic: true) = session.accountRequest {
                savedLoginProgress
            } else {
                if waitsForUnlock { unlockButton }
                form
            }
            guestButton
            if !isCompact {
                Divider().padding(.vertical, 2)
                connectionLine
            }
        }
        .padding(isCompact ? 16 : 20)
        .frame(maxWidth: 400)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.22)))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
    }

    private var guestButton: some View {
        Button("Continue as guest", action: onEnter)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: .infinity)
            .disabled(session.state != .connected)
    }

    private var savedLoginProgress: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading) {
                Text("Logging in")
                    .font(.headline)
                Text(session.savedUsername ?? "Saved login")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var form: some View {
        Picker("Account", selection: $mode) {
            ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .onChange(of: mode) { _, _ in session.clearAccountError() }

        VStack(spacing: 10) {
            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .username)
                .id(Field.username)
                .onSubmit { focus = mode == .signUp ? .email : .password }
                .loginField(compact: isCompact)
            if mode == .signUp {
                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .id(Field.email)
                    .onSubmit { focus = .password }
                    .loginField(compact: isCompact)
            }
            SecureField(mode == .signUp ? "Password (6 or more characters)" : "Password", text: $password)
                .textContentType(mode == .signUp ? .newPassword : .password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .id(Field.password)
                .onSubmit(submit)
                .loginField(compact: isCompact)
        }

        if mode == .logIn {
            HStack {
                Toggle("Stay logged in", isOn: $remember)
                    .toggleStyle(MonoSwitch())
                    .font(.subheadline)
                    .fixedSize()
                Spacer()
                Button { showsReset = true } label: { Text("Forgot password?").underline() }
                    .font(.subheadline)
            }
            if remember && BiometricUnlock.isAvailable {
                Toggle("Ask for \(BiometricUnlock.name) to log in", isOn: $unlockWithBiometrics)
                    .toggleStyle(MonoSwitch())
                    .font(.subheadline)
            }
        }

        if case .failed(let message) = session.accountRequest {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }

        Button(action: submit) {
            HStack {
                if session.accountRequest.isPending { ProgressView().tint(.black) }
                Text(mode.rawValue).fontWeight(.bold)
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: isCompact ? 24 : 28)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(isCompact ? .regular : .large)
        .disabled(!canSubmit)
    }

    private var connectionLine: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                switch session.state {
                case .connecting:
                    ProgressView().controlSize(.small)
                    Text("Connecting to \(session.host)…")
                case .connected:
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.white)
                    Text("Connected to \(session.connectedHost)")
                case .failed(let reason):
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                    Text("Could not connect: \(reason)")
                        .lineLimit(2)
                case .disconnected:
                    Image(systemName: "circle.dashed").foregroundStyle(.secondary)
                    Text("Not connected")
                }
                Spacer(minLength: 4)
                if !session.state.isActive {
                    Button("Retry", action: connectIfNeeded).font(.footnote.weight(.semibold))
                }
                Button {
                    showsServer = true
                } label: {
                    Image(systemName: "server.rack")
                }
                .accessibilityLabel("Server and world")
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.7))
        }
        .sheet(isPresented: $showsServer) {
            ServerPicker { url in
                _ = session.visit(url)
                // That server's own saved login, if it has one.
                username = session.savedUsername ?? ""
                password = ""
                askedBiometrics = false
            }
            .tint(.accentColor)
        }
    }

    // MARK: - Actions

    private var canSubmit: Bool {
        guard session.state == .connected, !session.accountRequest.isPending else { return false }
        guard !username.isEmpty, !password.isEmpty else { return false }
        return mode == .logIn || !email.isEmpty
    }

    private func submit() {
        guard canSubmit else { return }
        focus = nil
        switch mode {
        case .logIn: session.logIn(username: username, password: password, remember: remember)
        case .signUp: session.signUp(username: username, email: email, password: password)
        }
    }

    /// A saved login is waiting for Face ID.
    private var waitsForUnlock: Bool {
        session.savedLoginNeedsUnlock && session.state == .connected && session.hasSavedLogin
            && session.loggedInUser == nil
    }

    private var unlockButton: some View {
        Button(action: unlock) {
            Label("Log in as \(session.savedUsername ?? "saved user") with \(BiometricUnlock.name)",
                  systemImage: BiometricUnlock.systemImage)
                .fontWeight(.semibold)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }

    /// Asks for Face ID by itself, once, as soon as we're connected with a saved login.
    private func unlockIfReady() {
        guard waitsForUnlock, !askedBiometrics else { return }
        unlock()
    }

    private func unlock() {
        askedBiometrics = true
        let name = session.savedUsername ?? "your saved login"
        Task {
            guard await BiometricUnlock.unlock(reason: "Log in to Substrata as \(name).") else { return }
            session.savedLoginNeedsUnlock = false
            session.logInWithSavedLogin()
        }
    }

    private func connectIfNeeded() {
        guard !session.state.isActive else { return }
        session.connect()
    }
}

/// Explains that passwords are reset on the website, and opens it.
private struct PasswordResetSheet: View {
    let url: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "key.horizontal.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                Text("Reset your password")
                    .font(.title2.weight(.semibold))
                Text("Enter your account's email address on the Substrata website and it will send you a link to choose a new password. Then come back and log in.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                if let url {
                    Button {
                        openURL(url)
                        dismiss()
                    } label: {
                        Text("Open the reset page").fontWeight(.semibold).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    Text(url.absoluteString)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 420)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The world in black and white, faded, behind the login card: it carries on from the launch
/// screen's pictures and matches the black and white app icon.
private struct LoginBackground: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                Image(WorldShots.name(0))
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .saturation(0)
                    .opacity(0.55)
                LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .black.opacity(0.7)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// A switch drawn in black and white: a white track with a black knob when on, grey when off.
/// (The system switch's knob is always white, so a white tint would hide it.)
private struct MonoSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { configuration.isOn.toggle() }
        } label: {
            HStack {
                configuration.label
                Spacer(minLength: 8)
                Capsule()
                    .fill(configuration.isOn ? Color.white : Color.white.opacity(0.22))
                    .frame(width: 46, height: 28)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Color.black : Color.white)
                            .padding(3)
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

private extension View {
    func loginField(compact: Bool = false) -> some View {
        self
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 8 : 10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

#Preview {
    LoginView(onEnter: {})
        .environmentObject(WorldSession(credentialStore: InMemoryCredentialStore()))
}
