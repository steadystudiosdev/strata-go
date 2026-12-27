import SwiftUI

@main
struct SubstrataClientApp: App {
    @StateObject private var session = WorldSession()
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #endif

    var body: some Scene {
        WindowGroup {
            AppFlowView()
                .environmentObject(session)
                #if os(iOS)
                // A benchmark connects and loads before the 3D view opens; keep the screen on
                // from launch so the phone doesn't lock part way.
                .onAppear { if BenchmarkConfig.current != nil { UIApplication.shared.isIdleTimerDisabled = true } }
                #endif
        }
    }
}

/// Launch shows pictures of the world and tips while the world loads behind them, then the
/// login screen over the loaded world, then straight into the world (full screen, walking).
/// The menu (the old sidebar and pages) is one button away. A benchmark launch goes straight
/// to the menu, which runs it.
struct AppFlowView: View {
    enum Stage { case login, play, menu }

    @EnvironmentObject private var session: WorldSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var stage: Stage = BenchmarkConfig.current != nil ? .menu : .login
    /// The last automatic reconnect, so a server that keeps refusing isn't hammered.
    @State private var lastReconnect = Date.distantPast
    /// The launch screen shows (over the login screen) until the world has loaded once.
    @State private var showsPreload = Self.preloads
    /// How loading the world behind the launch screen is going.
    @State private var preload: LoadingProgress?
    @State private var canSkipPreload = false

    /// The 3D view loads the world behind the launch screen on iPhone and iPad.
    #if os(iOS)
    private static let preloads = BenchmarkConfig.current == nil
    #else
    private static let preloads = false
    #endif

    var body: some View {
        ZStack {
            if stage != .menu {
                // One 3D view from launch: it loads the world behind the launch and login
                // screens, and is the world we walk in once logged in. A new connection gets a
                // new 3D view, camera and all, as going to the menu and back does; reusing the
                // old one after a reconnect left it black.
                World3DView(playMode: true, waitsForLogin: stage != .play,
                            openMenu: { go(.menu) },
                            reportLoading: { progress in
                                guard showsPreload else { return }
                                preload = progress
                                if progress.isReady { finishPreload() }
                            })
                    .id(session.connectionGeneration)
            }
            switch stage {
            case .login:
                if showsPreload {
                    PreloadScreen(progress: preload, canSkip: canSkipPreload, skip: finishPreload)
                        .transition(.opacity)
                } else {
                    LoginView { go(.play) }
                        .transition(.opacity)
                }
            case .play:
                EmptyView()
            case .menu:
                RootView()
                    .environment(\.enterWorld, { go(.play) })
            }
        }
        .transition(.opacity)
        #if os(iOS)
        .onChange(of: stage, initial: true) { _, stage in
            OrientationLock.set(stage == .play ? .landscape : .all)
        }
        #endif
        .task {
            // Connect at launch, so the world loads while the launch screen shows. With
            // Face ID on, the saved login waits for a face on the login screen (LoginView).
            guard showsPreload else { return }
            if !session.state.isActive {
                session.savedLoginNeedsUnlock = BiometricUnlock.isOn && BiometricUnlock.isAvailable
                session.connect()
            }
            try? await Task.sleep(for: .seconds(8))
            canSkipPreload = true
        }
        // A connection that fails at launch: the login screen says so and can retry.
        .onChange(of: session.state) { _, state in
            if case .failed = state, showsPreload { finishPreload() }
        }
        // Logging out goes back to the login screen.
        .onChange(of: session.loggedInUser) { old, new in
            if old != nil && new == nil && session.state == .connected { go(.login) }
        }
        // iOS drops the connection while the app is in the background (error 53, connection
        // aborted). Let go of it cleanly on the way out, and connect again on the way back;
        // the login used this run goes again by itself.
        .onChange(of: scenePhase) { _, phase in
            guard BenchmarkConfig.current == nil, stage != .login else { return }
            switch phase {
            case .background:
                if session.state.isActive { session.disconnect() }
            case .active:
                reconnect(now: true)
            default:
                break
            }
        }
        // A connection lost while in use: try again, at most every 10 seconds.
        .onChange(of: session.state) { _, state in
            guard case .failed = state, scenePhase == .active, stage == .play else { return }
            reconnect()
        }
    }

    /// Connects again, unless connected or (without `now`) tried in the last 10 seconds.
    private func reconnect(now: Bool = false) {
        guard !session.state.isActive, !session.switchingWorlds,
              now || Date.now.timeIntervalSince(lastReconnect) > 10 else { return }
        lastReconnect = .now
        session.connect()
    }

    /// Leaves the launch screen: for the world if the saved login has already gone in (no
    /// Face ID), for the login screen otherwise. The world keeps loading if it hasn't finished.
    private func finishPreload() {
        guard showsPreload else { return }
        withAnimation(.easeInOut(duration: 0.5)) { showsPreload = false }
        if session.loggedInUser != nil { go(.play) }
    }

    private func go(_ next: Stage) {
        withAnimation(.easeInOut(duration: 0.35)) { stage = next }
    }
}

extension EnvironmentValues {
    /// Goes from the menu into the world, full screen.
    @Entry var enterWorld: (@MainActor @Sendable () -> Void)?
}
