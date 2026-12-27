import Combine
import Foundation
import SubstrataAssets
import SubstrataNet
import SubstrataProtocol
import SubstrataRender
import SubstrataWorld

/// The app's view of one Substrata world connection, for SwiftUI.
/// Owns a `WorldConnection` and turns its events into published state,
/// including the logged-in account.
@MainActor
final class WorldSession: ObservableObject {
    enum State: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)

        var isActive: Bool { self == .connecting || self == .connected }
    }

    /// Where a login or sign-up request stands.
    enum AccountRequest: Equatable {
        case none
        /// Waiting for the server. `automatic` is true for the login sent from saved credentials.
        case loggingIn(automatic: Bool)
        case signingUp
        /// The server refused; its message is shown to the user.
        case failed(String)

        var isPending: Bool {
            switch self {
            case .loggingIn, .signingUp: true
            case .none, .failed: false
            }
        }
    }

    @Published var host: String = WireProtocol.defaultHost
    @Published var port: UInt16 = WireProtocol.defaultPort
    @Published var worldName: String = ""

    @Published private(set) var state: State = .disconnected
    @Published private(set) var handshake: ServerHandshake?
    @Published private(set) var worldDetails: WorldDetails?
    @Published private(set) var worldSettings: WorldSettings?
    /// The server's global time minus this device's uptime, from the last time sync.
    private var globalTimeAhead: Double?
    /// The server's clock now, which object scripts run on (upstream `getCurrentGlobalTime`).
    /// Before the first time sync this is the device's own clock.
    var currentGlobalTime: Double {
        globalTimeAhead.map { $0 + ProcessInfo.processInfo.systemUptime } ?? Date().timeIntervalSince1970
    }
    @Published private(set) var roundTripTime: Duration?
    @Published private(set) var log: [LogLine] = []

    @Published private(set) var loggedInUser: LoggedInUser?
    @Published private(set) var accountRequest: AccountRequest = .none

    struct LogLine: Identifiable, Hashable {
        let id = UUID()
        let date = Date()
        let text: String
    }

    let credentialStore: any CredentialStore

    private var connection: WorldConnection?
    private var eventTask: Task<Void, Never>?
    /// How many of each not-yet-handled message type arrived. Not published: the main world
    /// sends hundreds of these a second, and publishing each one would flood SwiftUI.
    private(set) var unhandledCounts: [UInt32: Int] = [:]
    /// How many of each message type could not be read.
    private(set) var undecodableCounts: [UInt32: Int] = [:]
    private var messagesReceivedSinceRefresh = 0
    /// Total messages received, refreshed with each ping (every 2 s) rather than per message.
    @Published private(set) var messagesReceived = 0
    /// Credentials to save once the server accepts them.
    private var credentialsToSave: Credentials?
    /// The host of the current connection, as connected (trimmed).
    private(set) var connectedHost: String = ""
    /// The login sent last, and the one the server accepted. Uploads log in again with it.
    private var loginAttempt: Credentials?
    private var loginInUse: Credentials?

    /// Files our avatar refers to, by URL, kept until the server asks for them (`getFile`).
    private(set) var filesToOffer: [String: [UInt8]] = [:]
    typealias Uploader = @Sendable (_ data: [UInt8], _ url: String, _ login: Credentials,
                                    _ configuration: WorldConnection.Configuration) async throws -> Void
    private let upload: Uploader

    // MARK: World

    /// Parcels and the objects received so far. Not published, because objects arrive by the
    /// thousand; views watch `worldChanges`, which fires at most four times a second.
    private(set) var world = WorldState()
    /// Counts changes to the objects and parcels. Not published: the main world changes all the
    /// time, and a published change makes every view watching the session (the 3D view with
    /// all its controls) rebuild. Views that draw the world listen to `worldChanges`.
    private(set) var worldRevision = 0 { didSet { worldChanges.send() } }
    let worldChanges = PassthroughSubject<Void, Never>()
    /// Whether the server has sent every object it had for us at connection (`allObjectsSent`).
    @Published private(set) var allObjectsReceived = false
    /// Counts connections, so views drawn for an earlier one (the 3D view) start afresh.
    @Published private(set) var connectionGeneration = 0
    private var worldRefreshScheduled = false

    // MARK: People and chat

    /// Changes when someone arrives, leaves, renames or moves, at most four times a second.
    /// Kept apart from `worldRevision` so avatars moving don't make the 3D view rescan objects.
    /// Not published either; views listen to `avatarChanges`.
    private(set) var avatarRevision = 0 { didSet { avatarChanges.send() } }
    let avatarChanges = PassthroughSubject<Void, Never>()
    private var avatarRefreshScheduled = false

    /// Everyone here except us, by name.
    var otherAvatars: [Avatar] { world.otherAvatars() }

    /// One line in the chat panel.
    struct ChatLine: Identifiable, Hashable {
        enum Kind: Hashable {
            /// Someone said something. `isOwn` when it was us.
            case message(isOwn: Bool)
            /// Someone joined or left, or the server said something.
            case notice
        }
        let id = UUID()
        let date = Date()
        let sender: String
        let text: String
        let kind: Kind
        /// Only we can see it: a private conversation with an AI avatar.
        var isPrivate = false
        /// The avatar that said it, when the server says.
        var senderUID: UID?
        /// It came from a bot (AI avatar), noted on arrival so it stays marked after the bot leaves.
        var senderIsBot = false
        /// The sender's name as shown, with the robot face after a bot's.
        var shownSender: String { senderIsBot ? "\(sender) \(Avatar.botMark)" : sender }
    }

    /// The chat so far, oldest first, at most `maxChatLines`.
    @Published private(set) var chat: [ChatLine] = []
    nonisolated static let maxChatLines = 300

    /// Lines that arrived while the chat was not on screen.
    @Published private(set) var unreadChat = 0
    /// Set by the chat view while it is showing, so new lines don't count as unread.
    var chatIsVisible = false {
        didSet { if chatIsVisible { unreadChat = 0 } }
    }

    /// Why chat can't be sent right now, or nil when it can.
    var chatUnavailableReason: String? {
        if state != .connected { return "Connect to chat." }
        // The server refuses chat from anyone not logged in (server/WorkerThread.cpp).
        if loggedInUser == nil { return "Log in to chat." }
        return nil
    }

    /// Sends a chat line. The server sends it back to everyone, us included, so it shows up
    /// in `chat` when it returns.
    func sendChat(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, chatUnavailableReason == nil else { return }
        // Upstream's chat box caps lines at 1000 characters.
        send(.chat(String(text.prefix(1000))))
    }

    // MARK: Blocking

    /// People we have blocked, by user name: their chat and their avatar are hidden. Kept on
    /// this phone across sessions and servers, as names are what stay the same between visits.
    @Published private(set) var blockedNames: Set<String>
    nonisolated static let blockedNamesKey = "blockedPeople"

    func isBlocked(_ name: String) -> Bool { blockedNames.contains(name) }

    /// Hides `name`'s chat (what is already in the panel too) and their avatar.
    func block(_ name: String) {
        guard !name.isEmpty, name != loggedInUser?.username else { return }
        blockedNames.insert(name)
        defaults.set(blockedNames.sorted(), forKey: Self.blockedNamesKey)
        chat.removeAll { $0.sender == name && $0.kind == .message(isOwn: false) }
        avatarChanges.send()
    }

    func unblock(_ name: String) {
        blockedNames.remove(name)
        defaults.set(blockedNames.sorted(), forKey: Self.blockedNamesKey)
        avatarChanges.send()
    }

    /// Everyone to draw: all avatars but the ones we blocked.
    var shownAvatars: [UID: Avatar] {
        guard !blockedNames.isEmpty else { return world.avatars }
        return world.avatars.filter { !blockedNames.contains($0.value.name) }
    }

    private func addChat(_ line: ChatLine) {
        if line.kind == .message(isOwn: false), blockedNames.contains(line.sender) { return }
        chat.append(line)
        if chat.count > Self.maxChatLines { chat.removeFirst(chat.count - Self.maxChatLines) }
        if !chatIsVisible, line.kind == .message(isOwn: false) { unreadChat += 1 }
    }

    // MARK: Our avatar

    /// Where our avatar's eyes are: where we walked to, or else the point the map and 3D
    /// view are centred on.
    var ownAvatarPosition: SIMD3<Double> { walking?.position ?? cameraPosition }
    /// Our avatar while walking: where it is, which way it faces, and its animation state.
    private(set) var walking: (position: SIMD3<Double>, heading: Float, animState: UInt32)?
    /// How far we walk before the area around us is loaded again, in metres.
    nonisolated static let walkReloadDistance: Double = 4

    /// Moves our avatar, as the movement controls do every frame. The server hears of it ten
    /// times a second, and the objects around are queried as we go.
    func walk(to position: SIMD3<Double>, heading: Float, animState: UInt32) {
        // Standing still, nothing has changed to tell anyone.
        if let w = walking, w.position == position, w.heading == heading, w.animState == animState { return }
        walking = (position, heading, animState)
        let gap = position - cameraPosition
        if (gap * gap).sum() > Self.walkReloadDistance * Self.walkReloadDistance {
            moveCamera(to: position)
        } else {
            sendOwnAvatarTransform()
        }
    }

    /// Back to the avatar following the view.
    func stopWalking() {
        guard let walked = walking else { return }
        walking = nil
        moveCamera(to: walked.position)
        sendOwnAvatarTransform()
    }
    /// Upstream sends at most ten transform updates a second.
    nonisolated static let avatarUpdateInterval: Duration = .milliseconds(100)
    private var lastAvatarUpdate: ContinuousClock.Instant?
    private var avatarUpdateScheduled = false

    /// Tells the server where our avatar is, at most ten times a second.
    private func sendOwnAvatarTransform() {
        guard state == .connected, let uid = handshake?.clientAvatarUID else { return }
        let now = ContinuousClock.now
        if let last = lastAvatarUpdate, now - last < Self.avatarUpdateInterval {
            guard !avatarUpdateScheduled else { return }
            avatarUpdateScheduled = true
            Task { [weak self] in
                try? await Task.sleep(for: Self.avatarUpdateInterval - (now - last))
                guard let self else { return }
                self.avatarUpdateScheduled = false
                self.sendOwnAvatarTransform()
            }
            return
        }
        lastAvatarUpdate = now
        updateProximity()
        // Anim state 4 is upstream's ANIM_STATE_MOVE_IMPULSE_ZERO: standing still, on the ground.
        send(.avatarTransformUpdate(AvatarTransformUpdate(
            avatarUID: uid, position: ownAvatarPosition, rotation: SIMD3(0, 0, walking?.heading ?? 0),
            animStateAndInputFlags: walking?.animState ?? 4
        )))
    }

    /// Our avatar as upstream builds it for `createAvatar` and `avatarFullUpdate`.
    private func ownAvatar(uid: UID) -> Avatar {
        var avatar = Avatar(uid: uid, position: ownAvatarPosition)
        avatar.rotation = SIMD3(0, 0, walking?.heading ?? 0)
        if let user = loggedInUser {
            avatar.name = user.username
            avatar.settings = user.avatarSettings
            avatar.equippedGear = user.equippedGear
        }
        return avatar
    }

    /// Records each message sent, for tests.
    var onSend: ((ClientMessage) -> Void)?

    /// Where we are looking from. Until there is an avatar, this is the middle of the map.
    @Published private(set) var cameraPosition = WorldSession.startPosition
    nonisolated static let startPosition = SIMD3<Double>(0, 0, 2)
    /// How far around the camera to load objects, in metres. Upstream's desktop default is 2000.
    ///
    /// It has to reach as far as trees are drawn (`TreeRenderer.Reach.cool`): the parks between
    /// neighbourhoods are objects, left out of the server's far-away chunks, and both their
    /// grass and their trees need the object. At 500, neighbourhoods past that were drawn by
    /// their chunks with bare ground between them. The first query still covers only what is
    /// near (`ObjectQueryPlanner.nearDistance`), so going in takes no longer. The whole main
    /// world is about 22,600 objects, and 500 m round its centre already 19,200 of them.
    nonisolated static let objectLoadDistance: Double = 1500
    private var queryPlanner = ObjectQueryPlanner(loadDistance: WorldSession.objectLoadDistance)
    /// `-SubstrataLoadDistance 5000` at launch loads objects that far around the camera
    /// instead, to measure a device with the whole world loaded.
    nonisolated static let loadDistanceKey = "SubstrataLoadDistance"
    /// How far around the camera objects are loaded, in metres.
    var loadDistance: Double { queryPlanner.loadDistance }

    typealias ConnectionFactory = (WorldConnection.Configuration) -> WorldConnection
    private let makeConnection: ConnectionFactory
    typealias ResourceLoaderFactory = (WorldConnection.Configuration) -> ResourceLoader
    private let makeResourceLoader: ResourceLoaderFactory

    /// `makeConnection` lets tests supply a connection that never touches the network.
    private let defaults: UserDefaults

    init(
        credentialStore: any CredentialStore = KeychainCredentialStore(),
        defaults: UserDefaults = .standard,
        makeConnection: ConnectionFactory? = nil,
        makeResourceLoader: ResourceLoaderFactory? = nil,
        upload: Uploader? = nil
    ) {
        self.upload = upload ?? { data, url, login, configuration in
            try await ResourceUpload.upload(data, url: url, username: login.username, password: login.password,
                                            configuration: configuration)
        }
        self.credentialStore = credentialStore
        self.defaults = defaults
        self.blockedNames = Set(defaults.stringArray(forKey: Self.blockedNamesKey) ?? [])
        self.loadsObjects = defaults.bool(forKey: Self.loadsObjectsKey)
        if defaults.object(forKey: Self.loadDistanceKey) != nil {
            let distance = defaults.double(forKey: Self.loadDistanceKey)
            if distance.isFinite, distance > 0 { queryPlanner = ObjectQueryPlanner(loadDistance: min(distance, 100_000)) }
        }
        defaults.removeObject(forKey: Self.checksAssetsKey)
        self.makeConnection = makeConnection ?? { WorldConnection(configuration: $0) }
        self.makeResourceLoader = makeResourceLoader ?? { config in
            ResourceLoader(cache: ResourceCache(directory: ResourceCache.defaultDirectory)) {
                ResourceDownloadConnection(configuration: config)
            }
        }
        // Back to the server and world we were last in (a benchmark measures its own).
        if BenchmarkConfig.current == nil, let last = defaults.string(forKey: Self.lastHostKey),
           SubURL.serverHost(last) == last {
            host = last
            worldName = defaults.string(forKey: Self.lastWorldKey) ?? ""
        }
    }

    /// The saved username for the host in the text field, if any.
    var savedUsername: String? { credentialStore.load(host: trimmedHost)?.username }

    /// The website's password reset page for the current server.
    var passwordResetURL: URL? { URL(string: "https://\(trimmedHost)/reset_password") }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespaces) }

    // MARK: - Servers and worlds

    nonisolated static let lastHostKey = "SubstrataLastHost"
    nonisolated static let lastWorldKey = "SubstrataLastWorld"
    nonisolated static let recentServersKey = "SubstrataRecentServers"
    /// How many other servers the picker remembers.
    static let recentServerLimit = 5

    /// Servers connected to before, most recent first, without the main server (always offered).
    var recentServers: [String] {
        (defaults.stringArray(forKey: Self.recentServersKey) ?? []).filter {
            $0 != WireProtocol.defaultHost && SubURL.serverHost($0) == $0
        }
    }

    /// Whether there is a saved login for `host`, which the server picker shows.
    func savedUsername(for host: String) -> String? { credentialStore.load(host: host)?.username }

    /// Remembers the server and world we just connected to, so the next launch goes back there
    /// and the picker lists the server.
    private func rememberServer() {
        let world = worldName.trimmingCharacters(in: .whitespaces)
        defaults.set(connectedHost, forKey: Self.lastHostKey)
        defaults.set(world, forKey: Self.lastWorldKey)
        guard connectedHost != WireProtocol.defaultHost, SubURL.serverHost(connectedHost) == connectedHost else { return }
        var recents = recentServers.filter { $0 != connectedHost }
        recents.insert(connectedHost, at: 0)
        defaults.set(Array(recents.prefix(Self.recentServerLimit)), forKey: Self.recentServersKey)
    }

    /// Forgets a server from the picker's list (its saved login stays until logged out).
    func forgetServer(_ host: String) {
        defaults.set(recentServers.filter { $0 != host }, forKey: Self.recentServersKey)
    }

    /// Whether `host` and `world` are where we are now (or are connecting to).
    func isCurrent(host: String, world: String) -> Bool {
        state.isActive && host.lowercased() == connectedHost.lowercased()
            && world.trimmingCharacters(in: .whitespaces) == worldName.trimmingCharacters(in: .whitespaces)
    }

    /// Leaves this world and connects to `world` on `host`, arriving at the world's spawn
    /// point, as following a `sub://` link there does. The saved login for that server (and
    /// only that server's) goes in by itself.
    func switchTo(host: String, world: String) {
        let world = world.trimmingCharacters(in: .whitespaces)
        switchWorld(host: host, world: world, position: nil, parcel: nil)
    }

    private func switchWorld(host: String, world: String, position: SIMD3<Double>?, parcel: Int?) {
        disconnect()
        switchingWorlds = true
        self.host = host
        worldName = world
        goToSpawnPoint = position == nil
        visitParcel = parcel
        cameraPosition = position ?? Self.startPosition
        connect()
    }

    // MARK: - Connection

    func connect() {
        guard !state.isActive else { return }
        reset()
        state = .connecting
        connectedHost = trimmedHost

        let connection = makeConnection(.init(
            host: connectedHost,
            port: port,
            worldName: worldName.trimmingCharacters(in: .whitespaces),
            // Objects come back zstd-compressed in one message rather than one message each.
            // We tell the server when we come near other avatars, so AI avatars greet us, and
            // read the private flag on their replies.
            clientCapabilities: [.streamingCompressedObjects, .sendsUserMovedChatbotMessages, .privateChatSupport]
        ))
        self.connection = connection

        eventTask = Task { [weak self] in
            for await event in connection.events {
                self?.handle(event)
            }
        }
        Task { await connection.start() }
    }

    /// Disconnects straight away. Events still queued from the server are dropped,
    /// so the UI never waits behind a backlog.
    func disconnect() {
        guard let connection else { return }
        eventTask?.cancel()
        eventTask = nil
        Task { await connection.stop() }
        handle(.disconnected(reason: nil))
    }

    private func reset() {
        handshake = nil
        nearAvatars = []
        nearbyBotUID = nil
        botMetAt = [:]
        allObjectsReceived = false
        worldDetails = nil
        ownGesture = nil
        worldSettings = nil
        roundTripTime = nil
        loggedInUser = nil
        accountRequest = .none
        credentialsToSave = nil
        loginAttempt = nil
        loginInUse = nil
        sentGestureWithoutStop = false
        unhandledCounts = [:]
        undecodableCounts = [:]
        messagesReceivedSinceRefresh = 0
        messagesReceived = 0
        log = []
        chat = []
        unreadChat = 0
        lastAvatarUpdate = nil
        walking = nil
        riding = nil
        lastSentVehicleTransform = nil
        world = WorldState()
        queryPlanner.reset()
        furtherColumnsTask?.cancel()
        furtherColumnsTask = nil
        worldRevision &+= 1
        avatarRevision &+= 1
        stopAssetChecks()
        if let loader = resourceLoader {
            Task { await loader.disconnect() }
        }
        resourceLoader = nil
    }

    /// The last send, so each send waits for the one before it and messages go out in order
    /// (the server must see the login before the object query, for example).
    private var lastSend: Task<Void, Never>?

    private func send(_ message: ClientMessage) {
        guard let connection else { return }
        onSend?(message)
        let previous = lastSend
        lastSend = Task { [weak self] in
            await previous?.value
            do {
                try await connection.send(message)
            } catch {
                self?.append("Could not send \(message): \(error)")
            }
        }
    }

    // MARK: - Accounts

    /// Logs in. With `remember`, the login is saved in the Keychain once the server accepts it,
    /// and sent automatically on later connections to the same server.
    func logIn(username: String, password: String, remember: Bool) {
        guard state == .connected, !accountRequest.isPending else { return }
        let username = username.trimmingCharacters(in: .whitespaces)
        credentialsToSave = remember ? Credentials(username: username, password: password) : nil
        loginAttempt = Credentials(username: username, password: password)
        accountRequest = .loggingIn(automatic: false)
        append("Logging in as \(username)…")
        send(.logIn(username: username, password: password))
    }

    /// Creates an account. The server logs the new user in, and the login is saved.
    func signUp(username: String, email: String, password: String) {
        guard state == .connected, !accountRequest.isPending else { return }
        let username = username.trimmingCharacters(in: .whitespaces)
        let email = email.trimmingCharacters(in: .whitespaces)
        if let problem = Self.signUpProblem(username: username, email: email, password: password) {
            accountRequest = .failed(problem)
            return
        }
        credentialsToSave = Credentials(username: username, password: password)
        loginAttempt = credentialsToSave
        accountRequest = .signingUp
        append("Signing up as \(username)…")
        send(.signUp(username: username, email: email, password: password))
    }

    /// Logs out and forgets the saved login for this server. The UI updates straight away;
    /// the server confirms with `loggedOut`.
    func logOut() {
        try? credentialStore.delete(host: connectedHost)
        loginThisRun = nil
        guard state == .connected, loggedInUser != nil else { return }
        loggedInUser = nil
        loginInUse = nil
        accountRequest = .none
        append("Logging out…")
        send(.logOut)
    }

    func clearAccountError() {
        if case .failed = accountRequest { accountRequest = .none }
    }

    /// The same rules the server applies (server/WorkerThread.cpp), checked before sending.
    static func signUpProblem(username: String, email: String, password: String) -> String? {
        if username.count < 3 { return "Username is too short, must have at least 3 characters." }
        if !email.contains("@") { return "Please enter a valid email address." }
        if password.count < 6 { return "Password is too short, must have at least 6 characters." }
        return nil
    }

    // MARK: - World streaming

    /// Asks for the objects around the camera, if objects are on, as upstream does on connect
    /// (after any automatic login, so the login reply comes before the flood of objects).
    /// Parcels need no asking: the server sends them all, compressed, straight after the handshake.
    private func startWorldStreaming() {
        queryObjectsIfNeeded()
    }

    /// Whether to load objects. Off by default, as on the website map: parcels are always
    /// loaded, objects only when asked for. Remembered between launches.
    @Published private(set) var loadsObjects: Bool
    nonisolated static let loadsObjectsKey = "map.showObjects"

    func setLoadsObjects(_ on: Bool) {
        guard on != loadsObjects else { return }
        loadsObjects = on
        defaults.set(on, forKey: Self.loadsObjectsKey)
        queryObjectsIfNeeded()
    }

    /// Moves the camera, and asks for the objects in any area that came into range.
    func moveCamera(to position: SIMD3<Double>) {
        guard position != cameraPosition else { return }
        cameraPosition = position
        queryObjectsIfNeeded()
        sendOwnAvatarTransform()
    }

    /// Asks for the objects around the camera that haven't been asked for yet, if objects are on.
    private func queryObjectsIfNeeded() {
        guard state == .connected, loadsObjects, !holdsObjectQueries else { return }
        if queryPlanner.cameraPosition == nil {
            send(queryPlanner.start(at: cameraPosition))
            queryFurtherColumns()
        } else if let query = queryPlanner.move(to: cameraPosition) {
            send(query)
        }
    }

    /// A benchmark that goes to a parcel (`-SubstrataBenchParcel`) asks for no objects until
    /// it is there. The server answers queries in the order they were asked, so a first
    /// query from the spawn point (the middle of the city, most of the world's objects) kept
    /// the parcel's own objects waiting for minutes.
    private var holdsObjectQueries = BenchmarkConfig.current?.parcel != nil

    /// Lets object queries go, from wherever the camera is now.
    func releaseObjectQueries() {
        guard holdsObjectQueries else { return }
        holdsObjectQueries = false
        queryObjectsIfNeeded()
    }

    /// With a long load distance, the first query covers only what is near the camera. This
    /// asks for the rest two columns at a time, nearest to the camera as it is by then, so
    /// going somewhere else part way brings that place's objects next.
    ///
    /// The server answers in the order asked, so asking for everything at once would fix the
    /// order then. The next columns are asked for once objects have stopped arriving for a
    /// moment (the last answer is in), or after 3 seconds anyway.
    private func queryFurtherColumns() {
        furtherColumnsTask?.cancel()
        guard queryPlanner.pendingColumnCount > 0 else { return }
        furtherColumnsTask = Task { [weak self] in
            var lastCount = -1, waited = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.state == .connected, self.loadsObjects else { return }
                let count = self.world.objects.count
                waited += 1
                if count != lastCount, waited < 12 {
                    lastCount = count
                    continue
                }
                waited = 0
                for query in self.queryPlanner.next(2, near: self.cameraPosition) { self.send(query) }
                if self.queryPlanner.pendingColumnCount == 0 { return }
            }
        }
    }

    private var furtherColumnsTask: Task<Void, Never>?

    private func avatarsChanged() {
        guard !avatarRefreshScheduled else { return }
        avatarRefreshScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.avatarRefreshScheduled = false
            self.avatarRevision &+= 1
            self.updateProximity()
        }
    }

    // MARK: AI avatars

    /// Within this many metres of another avatar, we tell the server we're near it (upstream
    /// `AVATAR_NEARBY_DIST`), and an AI avatar there can hear us.
    nonisolated static let avatarNearbyDistance: Double = 6
    /// The avatars we have told the server we're near.
    private var nearAvatars: Set<UID> = []
    /// The nearest AI avatar within `avatarNearbyDistance`, to talk to.
    @Published private(set) var nearbyBotUID: UID?

    var nearbyBot: Avatar? { nearbyBotUID.flatMap { world.avatars[$0] } }

    /// Tells the server which avatars we have come near or moved away from, as desktop does
    /// each frame, and notes the nearest AI avatar.
    func updateProximity() {
        guard state == .connected, let handshake, handshake.serverProtocolVersion >= 46 else { return }
        let here = ownAvatarPosition
        let limit = Self.avatarNearbyDistance * Self.avatarNearbyDistance
        var near: Set<UID> = []
        var nearestBot: UID?
        var nearestBotDistance = limit
        for avatar in world.avatars.values where avatar.uid != handshake.clientAvatarUID {
            let gap = avatar.position - here
            let distance = (gap * gap).sum()
            guard distance < limit else { continue }
            near.insert(avatar.uid)
            if avatar.isChatBot && distance < nearestBotDistance {
                nearestBot = avatar.uid
                nearestBotDistance = distance
            }
        }
        for uid in near.subtracting(nearAvatars) { send(.userMovedNearToAvatar(uid)) }
        for uid in nearAvatars.subtracting(near) where world.avatars[uid] != nil { send(.userMovedAwayFromAvatar(uid)) }
        nearAvatars = near
        if let nearestBot, botMetAt[nearestBot] == nil { botMetAt[nearestBot] = .now }
        if nearbyBotUID != nearestBot { nearbyBotUID = nearestBot }
    }

    /// The chat with one AI avatar: what it said, and what we said while near it.
    func conversation(with bot: UID) -> [ChatLine] {
        chat.filter { line in
            line.senderUID == bot || (line.kind == .message(isOwn: true) && line.date >= (botMetAt[bot] ?? .distantFuture))
        }
    }

    /// When we first came near each AI avatar this connection, so its conversation starts there.
    private var botMetAt: [UID: Date] = [:]

    private func worldChanged() {
        guard !worldRefreshScheduled else { return }
        worldRefreshScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self else { return }
            self.worldRefreshScheduled = false
            self.worldRevision &+= 1
            self.checkNewObjectAssets()
        }
    }

    // MARK: - Assets

    /// Whether to download and decode the models and textures of loaded objects, and tally
    /// the results (the Phase 5 on-device check). Off at every launch: left on, it downloads
    /// and decodes every object in range on all cores, which starves the 3D view.
    @Published private(set) var checksAssets = false
    /// Where earlier builds remembered `checksAssets`; cleared at launch.
    nonisolated static let checksAssetsKey = "assets.check"

    /// The tally so far, refreshed every half second while checks run.
    @Published private(set) var assetReport = AssetChecker.Report()

    private var assetChecker: AssetChecker?
    private var resourceLoader: ResourceLoader?
    private var assetCheckedObjects: Set<UID> = []
    private var assetReportTask: Task<Void, Never>?

    func setChecksAssets(_ on: Bool) {
        guard on != checksAssets else { return }
        checksAssets = on
        if on {
            checkNewObjectAssets()
        } else {
            stopAssetChecks()
        }
    }

    /// Empties the downloaded-resource cache, so the next check downloads everything again.
    func clearResourceCache() {
        Task {
            await ResourceCache(directory: ResourceCache.defaultDirectory).removeAll()
        }
    }

    /// Hands the resources of objects not checked yet to the checker.
    private func checkNewObjectAssets() {
        guard checksAssets, state == .connected, let handshake else { return }
        let checker = assetChecker ?? startAssetChecker()
        let options = ObjectDependencies.Options(handshake: handshake)
        var urls: [String] = []
        for (uid, ob) in world.objects where !assetCheckedObjects.contains(uid) {
            assetCheckedObjects.insert(uid)
            let level = ObjectDependencies.lodLevel(of: ob, cameraPosition: cameraPosition)
            urls += ObjectDependencies.urls(for: ob, lodLevel: level, options: options)
            if ob.type == .voxelGroup, !ob.compressedVoxels.isEmpty {
                let compressed = ob.compressedVoxels
                let id = "voxels of object \(uid)"
                Task { await checker.checkVoxelGroup(id: id, compressed: compressed, lodLevel: level) }
            }
        }
        guard !urls.isEmpty else { return }
        Task { await checker.check(urls) }
    }

    /// The resource loader for this connection, shared by the asset check and the 3D view.
    func sharedResourceLoader() -> ResourceLoader {
        if let loader = resourceLoader { return loader }
        let loader = makeResourceLoader(WorldConnection.Configuration(host: connectedHost, port: port))
        resourceLoader = loader
        // Hoverboards are drawn with a model servers don't have: it's in the app.
        if let file = SummonedVehicle.hoverboardModelFile {
            Task { await loader.provide(file, for: SummonedVehicle.hoverboardModelURL) }
        }
        return loader
    }

    private func startAssetChecker() -> AssetChecker {
        let loader = sharedResourceLoader()
        let checker = AssetChecker(loader: loader)
        assetChecker = checker
        assetReportTask = Task { [weak self] in
            while !Task.isCancelled {
                let report = await checker.report
                guard let self, self.assetChecker === checker else { return }
                if report != self.assetReport { self.assetReport = report }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        return checker
    }

    private func stopAssetChecks() {
        assetReportTask?.cancel()
        assetReportTask = nil
        if let checker = assetChecker {
            Task { await checker.cancelQueued() }
        }
        assetChecker = nil
        assetCheckedObjects = []
        assetReport = AssetChecker.Report()
    }

    // MARK: - Events

    func handle(_ event: WorldConnection.Event) {
        switch event {
        case let .connecting(host, port):
            append("Connecting to \(host):\(port)…")

        case let .connected(handshake):
            connectionGeneration &+= 1
            switchingWorlds = false
            self.handshake = handshake
            state = .connected
            append("Connected. Server protocol \(handshake.serverProtocolVersion), avatar \(handshake.clientAvatarUID), capabilities 0x\(String(handshake.serverCapabilities.rawValue, radix: 16)).")
            world.ownAvatarUID = handshake.clientAvatarUID
            rememberServer()
            autoLogIn()
            // As upstream: log in, then create our avatar, then ask for objects. The server
            // names the avatar from the account when we are logged in, "Anonymous" otherwise.
            send(.createAvatar(ownAvatar(uid: handshake.clientAvatarUID)))
            startWorldStreaming()

        case let .message(message):
            messagesReceivedSinceRefresh += 1
            handle(message)

        case let .roundTripTime(rtt):
            roundTripTime = rtt
            messagesReceived += messagesReceivedSinceRefresh
            messagesReceivedSinceRefresh = 0

        case let .disconnected(reason):
            if reason != nil { switchingWorlds = false }
            connection = nil
            stopAssetChecks()
            loggedInUser = nil
            loginInUse = nil
            accountRequest = .none
            credentialsToSave = nil
            if let reason {
                state = .failed(reason)
                append("Disconnected: \(reason)")
            } else {
                state = .disconnected
                append("Disconnected.")
            }
        }
    }

    /// Whether the saved login waits for `logInWithSavedLogin()` (after Face ID, say) rather
    /// than going out as soon as we connect.
    var savedLoginNeedsUnlock = false

    /// Whether there is a saved login for the server we are connected to.
    var hasSavedLogin: Bool { credentialStore.load(host: connectedHost) != nil }

    /// Upstream logs in straight after connecting when it has a saved login for the server.
    private func autoLogIn() {
        guard !savedLoginNeedsUnlock else { return }
        logInWithSavedLogin()
    }

    /// Logs in with the login saved for this server, if there is one.
    func logInWithSavedLogin() {
        guard state == .connected, loggedInUser == nil, !accountRequest.isPending,
              let saved = loginToReuse else { return }
        accountRequest = .loggingIn(automatic: true)
        loginAttempt = saved
        append("Logging in as \(saved.username) (saved login)…")
        send(.logIn(username: saved.username, password: saved.password))
    }

    private func handle(_ message: ServerMessage) {
        if case let .avatarDestroyed(uid) = message { departing = world.avatars[uid] } else { departing = nil }
        let change = world.apply(message)
        if !change.isDisjoint(with: [.objects, .parcels, .lodChunks]) { worldChanged() }
        if !change.isDisjoint(with: [.avatars, .avatarTransforms]) { avatarsChanged() }
        if change.contains(.avatars) { refreshOwnGesture() }

        switch message {
        case let .loggedIn(user):
            loggedInUser = user
            accountRequest = .none
            acceptLogin(for: user.username)
            saveCredentialsIfAccepted(for: user.username)
            append("Logged in as \(user.username).")
            sendOwnAvatarFullUpdate()

        case let .signedUp(userID, username):
            loggedInUser = LoggedInUser(userID: userID, username: username)
            accountRequest = .none
            acceptLogin(for: username)
            saveCredentialsIfAccepted(for: username)
            append("Signed up and logged in as \(username).")
            sendOwnAvatarFullUpdate()

        case .loggedOut:
            loggedInUser = nil
            loginInUse = nil
            accountRequest = .none
            append("Logged out.")

        case let .error(text):
            // The server reports a refused login or sign-up as an error message.
            if accountRequest.isPending {
                accountRequest = .failed(text)
                credentialsToSave = nil
            }
            append("Server error: \(text)")

        case let .worldDetails(details):
            worldDetails = details
            append("World: \(details.name.isEmpty ? "(main world)" : details.name), owner \(details.ownerID).")
        case let .worldSettings(settings, isInitialSend, _):
            worldSettings = settings
            if isInitialSend, goToSpawnPoint {
                goToSpawnPoint = false
                if settings.flags & WorldSettings.useSpawnPointFlag != 0 { moveCamera(to: settings.spawnPoint) }
            }
            append("World settings: \(settings.terrain.sections.count) terrain sections, water at \(settings.terrain.waterZ) m, spawn \(settings.spawnPoint).")
        case let .timeSync(globalTime):
            globalTimeAhead = globalTime - ProcessInfo.processInfo.systemUptime
            append("Server time \(globalTime).")
        case let .chat(line):
            let isOwn = line.senderAvatarUID != nil && line.senderAvatarUID == handshake?.clientAvatarUID
            let isBot = line.senderAvatarUID.flatMap { world.avatars[$0] }?.isChatBot ?? false
            addChat(ChatLine(sender: line.senderName, text: line.text, kind: .message(isOwn: isOwn),
                             isPrivate: line.isPrivate, senderUID: line.senderAvatarUID, senderIsBot: isBot))
        case let .info(text):
            append(text)
        case let .serverAdmin(text):
            append(text)
            addChat(ChatLine(sender: "Server", text: text, kind: .notice))
        case let .avatarCreated(avatar):
            // Upstream shows "joined" for everyone but us; avatarIsHere (already here when we
            // arrived) shows nothing.
            if avatar.uid != handshake?.clientAvatarUID, !isBlocked(avatar.name) {
                addChat(ChatLine(sender: displayName(avatar), text: "joined", kind: .notice))
            }
        case let .avatarDestroyed(uid):
            // `world` has already removed it, so the name comes from `departing`.
            if let avatar = departing, avatar.uid == uid, uid != handshake?.clientAvatarUID, !isBlocked(avatar.name) {
                addChat(ChatLine(sender: displayName(avatar), text: "left", kind: .notice))
            }
        case .avatarIsHere, .avatarFullUpdate, .avatarPerformGesture, .avatarStopGesture:
            break
        case .pong, .avatarTransformUpdate:
            break // Too frequent to log.
        case let .parcelList(parcels):
            append("Received \(parcels.count) parcels.")
            if let n = visitParcel {
                visitParcel = nil
                if let parcel = self.parcel(numbered: n) { moveCamera(to: SubURL.visitPosition(of: parcel)) }
            }
        case .objectInitialSend, .objectCreated, .objectFullUpdate, .objectDestroyed, .objectTransformUpdate,
             .objectPhysicsTransformUpdate, .objectPhysicsOwnershipTaken, .avatarEnteredVehicle, .avatarExitedVehicle,
             .parcelCreated, .parcelFullUpdate, .parcelDestroyed:
            break // Applied to `world` above; too many to log.
        case .lodChunk:
            // One per 128 m square, all at once on connecting: log the first only.
            if world.lodChunks.count == 1 { append("The server sends merged far-away models (LOD chunks).") }
        case .allObjectsSent:
            allObjectsReceived = true
            append("All objects sent.")
        case .summonObject:
            break // Applied to `world` above.
        case let .createObjectResponse(result, _, uid, error):
            if result == 0 {
                append("Created object \(uid).")
            } else {
                append("Couldn't create the object: \(error.isEmpty ? "result \(result)" : error)")
                addChat(ChatLine(sender: "Server", text: error.isEmpty ? "Couldn't create the object." : error, kind: .notice))
            }
        case let .getFile(url):
            uploadRequestedFile(url)
        case let .undecodable(raw, reason):
            let count = undecodableCounts[raw.type, default: 0] + 1
            undecodableCounts[raw.type] = count
            if count == 1 {
                append("Could not read message type \(raw.type), skipped: \(reason). Later ones of this type are counted, not logged.")
            }
        case let .unhandled(raw):
            let count = unhandledCounts[raw.type, default: 0] + 1
            unhandledCounts[raw.type] = count
            if count == 1 {
                append("Not handled yet: message type \(raw.type). Later ones of this type are counted, not logged.")
            }
        }
    }

    /// The avatar an `avatarDestroyed` message is about, looked up before `world` drops it.
    private var departing: Avatar?

    private func displayName(_ avatar: Avatar) -> String { avatar.displayName }

    /// Upstream sends this after logging in, so the name tag changes from "Anonymous".
    private func sendOwnAvatarFullUpdate() {
        guard let uid = handshake?.clientAvatarUID else { return }
        // A coloured robot worn before it was uploaded named the server's own copy, which
        // desktop can't draw: wear the uploaded one instead.
        if var user = loggedInUser, let fixed = AvatarModel.repaired(user.avatarSettings) {
            offerFiles(AvatarModel.defaultModelFiles(for: fixed))
            user.avatarSettings = fixed
            loggedInUser = user
            append("Moved your coloured robot avatar to the uploaded robot, so desktop clients can draw it.")
        }
        send(.avatarFullUpdate(ownAvatar(uid: uid)))
    }

    private func acceptLogin(for username: String) {
        loginInUse = loginAttempt?.username.lowercased() == username.lowercased() ? loginAttempt : nil
        loginAttempt = nil
        if let loginInUse { loginThisRun = (connectedHost, loginInUse) }
    }

    /// The login the server last accepted while the app has been open, even one not saved in
    /// the Keychain, so a dropped connection logs back in by itself. Forgotten on Log Out.
    private var loginThisRun: (host: String, credentials: Credentials)?

    /// The saved login for this server, or else the one used since the app opened.
    private var loginToReuse: Credentials? {
        if let saved = credentialStore.load(host: connectedHost) { return saved }
        guard let run = loginThisRun, run.host == connectedHost else { return nil }
        return run.credentials
    }

    // MARK: - Using objects

    /// Uses an object, as desktop's E key or a click: says what to do with its link, or has
    /// the server run its script's `onUserUsedObject`.
    func use(_ uid: UID) -> ObjectUse {
        guard let ob = world.objects[uid] else { return .nothing }
        let use = ObjectUse(ob)
        if use == .runScript { send(.userUsedObject(uid)) }
        return use
    }

    /// Where a `sub://` link took us.
    enum Visit: Equatable {
        /// Somewhere in this world: our eyes now there, facing `heading` (radians from the x axis).
        case here(SIMD3<Double>, heading: Double?)
        /// Another world or server, which we are connecting to.
        case elsewhere(String)
        /// A parcel we don't know of.
        case noSuchParcel(Int)
    }

    /// Whether following `link` would connect to a different server from this one.
    func isOtherServer(_ link: SubURL) -> Bool {
        !link.host.isEmpty && link.host.lowercased() != connectedHost.lowercased()
    }

    /// Follows a `sub://` link, as upstream `visitSubURL`: within this world we just move
    /// there; another world or server means connecting to it, and arriving at the link's spot
    /// or else the world's spawn point.
    func visit(_ link: SubURL) -> Visit {
        let heading = link.headingGiven ? link.heading * .pi / 180 : nil
        let host = link.host.isEmpty ? connectedHost : link.host
        let name = link.world.trimmingCharacters(in: .whitespaces)
        // Not connected (a failed connection, say), going anywhere means connecting.
        if !state.isActive || host.lowercased() != connectedHost.lowercased()
            || name != worldName.trimmingCharacters(in: .whitespaces) {
            switchWorld(host: host, world: name, position: link.position, parcel: link.parcel)
            return .elsewhere(name.isEmpty ? host : name)
        }
        let position: SIMD3<Double>
        if let n = link.parcel {
            guard let parcel = self.parcel(numbered: n) else { return .noSuchParcel(n) }
            position = SubURL.visitPosition(of: parcel)
        } else if let p = link.position {
            position = p
        } else if let settings = worldSettings, settings.flags & WorldSettings.useSpawnPointFlag != 0 {
            position = settings.spawnPoint
        } else {
            position = Self.startPosition
        }
        if walking != nil { walking?.position = position }
        moveCamera(to: position)
        return .here(position, heading: heading)
    }

    private func parcel(numbered n: Int) -> Parcel? {
        guard let id = UInt32(exactly: n) else { return nil }
        return world.parcels[ParcelID(id)]
    }

    /// Between leaving one world through a link and arriving in the next, so the 3D view
    /// stays up rather than showing "Not connected".
    @Published private(set) var switchingWorlds = false

    /// After following a link to another world: go to its spawn point when its settings come,
    /// or to a parcel once the parcels have come.
    private var goToSpawnPoint = false
    private var visitParcel: Int?

    // MARK: - Vehicles

    /// The vehicle we ride and our seat in it (0 drives).
    private(set) var riding: WorldState.Riding?

    enum Boarding: Equatable {
        case aboard(seat: Int, script: VehicleScript)
        case full
        /// A vehicle, but its owner hasn't ticked Dynamic, which upstream needs to drive it.
        case notDynamic
        case notAVehicle
    }

    /// The seat we would take in the vehicle `uid` (its first free one), without getting on:
    /// what a tap offers before we ride.
    func seatFree(in uid: UID) -> Boarding {
        guard riding == nil, let ob = world.objects[uid], let script = VehicleScript(script: ob.script) else { return .notAVehicle }
        guard ob.isDynamic else { return .notDynamic }
        let taken = Set(world.avatarVehicles.values.filter { $0.vehicle == uid }.map { Int($0.seat) })
        guard let seat = script.seats.indices.first(where: { !taken.contains($0) }) else { return .full }
        return .aboard(seat: seat, script: script)
    }

    /// Gets on the vehicle `uid`, in its first free seat, as upstream `useActionTriggered`:
    /// the driver takes over simulating it, and everyone is told we're aboard.
    func board(_ uid: UID) -> Boarding {
        guard case let .aboard(seat, script) = seatFree(in: uid) else { return seatFree(in: uid) }
        riding = WorldState.Riding(vehicle: uid, seat: UInt32(seat))
        let time = currentGlobalTime
        if seat == 0 { takePhysicsOwnership(of: uid, time: time, renewal: false) }
        if let own = handshake?.clientAvatarUID {
            send(.avatarEnteredVehicle(avatar: own, vehicle: uid, seat: UInt32(seat), renewal: false))
        }
        lastVehicleRenewal = time
        return .aboard(seat: seat, script: script)
    }

    /// Gets off, as upstream: everyone is told, and the vehicle stays where we left it.
    func leaveVehicle() {
        guard riding != nil else { return }
        riding = nil
        lastSentVehicleTransform = nil
        if let own = handshake?.clientAvatarUID { send(.avatarExitedVehicle(own)) }
    }

    /// While driving, each frame: the vehicle's new place, and our eyes on it. The server hears
    /// of the vehicle ten times a second (as upstream sends all transforms), and our hold on
    /// simulating it and being aboard are renewed every few seconds, so that anyone arriving
    /// sees us on it.
    func ride(vehicle transform: ObjectPhysicsTransform?, eyes: SIMD3<Double>, heading: Float) {
        guard let riding else { return }
        let time = currentGlobalTime
        if let transform {
            world.moveLocally(transform)
            let due = lastSentVehicleTransform.map { time - $0.time >= 0.1 } ?? true
            let moved = lastSentVehicleTransform.map { $0.transform.position != transform.position || $0.transform.rotation != transform.rotation } ?? true
            if due, moved || time - (lastSentVehicleTransform?.time ?? 0) > 1 {
                var update = transform
                update.clientTime = time
                send(.objectPhysicsTransformUpdate(update))
                lastSentVehicleTransform = (update, time)
            }
            if let ob = world.objects[riding.vehicle], time - ob.lastPhysicsOwnershipChangeGlobalTime > Self.physicsOwnershipPeriod / 2 {
                takePhysicsOwnership(of: riding.vehicle, time: time, renewal: true)
            }
        }
        if time - lastVehicleRenewal > 4, let own = handshake?.clientAvatarUID {
            send(.avatarEnteredVehicle(avatar: own, vehicle: riding.vehicle, seat: riding.seat, renewal: true))
            lastVehicleRenewal = time
        }
        // Seated, not trying to move, so others' clients don't play walking for us.
        walk(to: eyes, heading: heading, animState: 4) // ANIM_STATE_MOVE_IMPULSE_ZERO
    }

    enum Summoning: Equatable {
        /// Asked the server for a new one; it appears when the server sends it.
        case created
        /// Moved the one we summoned before.
        case moved(UID)
        case notLoggedIn
    }

    /// The last vehicle of that kind we summoned, unless someone else is driving it.
    func summoned(_ vehicle: SummonedVehicle) -> UID? {
        guard let user = loggedInUser else { return nil }
        let drivenByOthers = Set(world.avatarVehicles.filter { $0.key != handshake?.clientAvatarUID && $0.value.seat == 0 }.map(\.value.vehicle))
        let mine = world.objects.values.filter { vehicle.isSummoned($0, by: user.userID) && !drivenByOthers.contains($0.uid) }
        return mine.max(by: { $0.uid.value < $1.uid.value })?.uid
    }

    /// Summons a vehicle in front of us, as upstream `summonBike` and friends: the last one of
    /// that kind we summoned (not being driven by someone else) jumps here, or else the
    /// server is asked to make a new one.
    func summon(_ vehicle: SummonedVehicle, eyes: SIMD3<Double>, heading: Double) -> Summoning {
        guard loggedInUser != nil else { return .notLoggedIn }
        if let uid = summoned(vehicle), let existing = world.objects[uid] {
            let t = vehicle.transform(eyes: eyes, heading: heading)
            world.summon(existing.uid, position: t.position, axis: t.axis, angle: t.angle)
            worldChanged()
            send(.summonObject(existing.uid, position: t.position, axis: t.axis, angle: t.angle))
            // As upstream, take it over, so it's ours to drive straight away.
            if existing.isDynamic { takePhysicsOwnership(of: existing.uid, time: currentGlobalTime, renewal: false) }
            return .moved(existing.uid)
        }
        send(.createObject(vehicle.newObject(eyes: eyes, heading: heading)))
        return .created
    }

    /// Upstream `PHYSICS_ONWERSHIP_PERIOD`: a hold on simulating an object lasts this long.
    nonisolated static let physicsOwnershipPeriod: Double = 10
    private var lastVehicleRenewal: Double = 0
    private var lastSentVehicleTransform: (transform: ObjectPhysicsTransform, time: Double)?

    private func takePhysicsOwnership(of uid: UID, time: Double, renewal: Bool) {
        guard let own = handshake?.clientAvatarUID else { return }
        let owner = UInt32(truncatingIfNeeded: own.value)
        world.setPhysicsOwner(uid, owner: owner, time: time)
        send(.objectPhysicsOwnershipTaken(uid, ownerAvatarUID: owner, globalTime: time, renewal: renewal))
    }

    private var lastTouched: [UID: ContinuousClock.Instant] = [:]

    /// Our avatar touched these objects; those whose scripts listen for `onUserTouchedObject`
    /// are told to the server, at most twice a second each, as upstream.
    func touched(_ uids: Set<UID>) {
        guard !uids.isEmpty else { return }
        let now = ContinuousClock.now
        for uid in uids {
            guard let ob = world.objects[uid], ObjectUse.listens(ob, for: "onUserTouchedObject") else { continue }
            if let last = lastTouched[uid], now - last < .milliseconds(500) { continue }
            lastTouched[uid] = now
            send(.userTouchedObject(uid))
        }
    }

    // MARK: - Gestures

    /// The gesture our avatar is performing, if any.
    @Published private(set) var ownGesture: AvatarGesture?

    private func refreshOwnGesture() {
        let gesture = handshake.flatMap { world.avatarGestures[$0.clientAvatarUID] }
        if gesture != ownGesture { ownGesture = gesture }
    }
    /// Upstream only sends a stop after a perform, so a stop is never sent twice.
    private var sentGestureWithoutStop = false

    /// Performs a gesture with our avatar, starting now, as upstream `performGestureOnOurAvatar`.
    /// Everyone here sees it, ourselves included.
    func performGesture(_ gesture: AvatarGesture) {
        guard state == .connected, let uid = handshake?.clientAvatarUID else { return }
        var started = gesture
        started.startGlobalTime = currentGlobalTime
        send(.avatarPerformGesture(uid, started))
        sentGestureWithoutStop = true
        // Shown now rather than when the server passes it back.
        if !world.apply(.avatarPerformGesture(uid, started)).isEmpty { avatarsChanged() }
        refreshOwnGesture()
    }

    func stopGesture() {
        guard state == .connected, let uid = handshake?.clientAvatarUID else { return }
        if sentGestureWithoutStop {
            send(.avatarStopGesture(uid))
            sentGestureWithoutStop = false
        }
        if !world.apply(.avatarStopGesture(uid)).isEmpty { avatarsChanged() }
        refreshOwnGesture()
    }

    // MARK: - Uploads

    /// Keeps files our avatar refers to until the server asks for them. Upstream uploads a file
    /// only when the server sends `GetFile`, which it does for each one it doesn't have.
    func offerFiles(_ files: [String: [UInt8]]) {
        filesToOffer.merge(files) { _, new in new }
    }

    /// Wears an avatar: sends our avatar with these settings, which the server keeps with the
    /// account, so the avatar follows us to other sessions and devices. `files` are what the
    /// settings refer to; they go into the local cache, so we see the avatar straight away,
    /// and up to the server when it asks for them. Needs a login, as upstream.
    func wearAvatar(_ settings: AvatarSettings, files: [String: [UInt8]] = [:]) async -> Bool {
        guard state == .connected, loggedInUser != nil, let uid = handshake?.clientAvatarUID else { return false }
        // A coloured robot brings the robot's mesh, for a server that hasn't had it yet.
        let files = files.merging(AvatarModel.defaultModelFiles(for: settings)) { mine, _ in mine }
        offerFiles(files)
        let cache = await sharedResourceLoader().cache
        for (url, data) in files {
            try? await cache.store(data, for: url)
        }
        // The connection may have changed while storing.
        guard state == .connected, var user = loggedInUser, handshake?.clientAvatarUID == uid else { return false }
        user.avatarSettings = settings
        loggedInUser = user
        let avatar = ownAvatar(uid: uid)
        send(.avatarFullUpdate(avatar))
        // Shown now rather than when the server passes it back.
        if world.avatars[uid] != nil {
            _ = world.apply(.avatarFullUpdate(avatar))
            avatarsChanged()
        }
        append(settings.modelURL.isEmpty ? "Wearing the default avatar." : "Wearing \(settings.modelURL).")
        return true
    }

    /// Uploads a photo to the server's gallery (`/photos` on its website), as from desktop's
    /// photo mode. The parcel is the one the camera was in.
    func uploadPhoto(jpeg: [UInt8], caption: String, cameraPosition: SIMD3<Double>,
                     cameraAngles: SIMD3<Double>) async throws {
        guard let login = loginInUse else {
            throw PhotoUpload.Error.refused(code: 0, message: "Log in to upload photos.")
        }
        let here = SIMD2(cameraPosition.x, cameraPosition.y)
        let parcel = world.parcels.values.first { $0.vertices.count >= 3 && $0.contains(here) }
        let photo = PhotoUpload.Photo(jpeg: jpeg, worldName: worldName.trimmingCharacters(in: .whitespaces),
                                      parcelID: parcel?.id ?? .invalid, cameraPosition: cameraPosition,
                                      cameraAngles: cameraAngles, caption: caption)
        let configuration = WorldConnection.Configuration(host: connectedHost, port: port)
        append("Uploading a photo (\(max(1, jpeg.count / 1024)) KB)…")
        do {
            try await PhotoUpload.upload(photo, username: login.username, password: login.password,
                                         configuration: configuration)
            append("Uploaded the photo.")
        } catch {
            append("Could not upload the photo: \(error)")
            throw error
        }
    }

    private func uploadRequestedFile(_ url: String) {
        guard let data = filesToOffer[url] else {
            append("The server asked for \(url), which this client doesn't have.")
            return
        }
        guard let login = loginInUse else {
            append("Can't upload \(url): log in first.")
            return
        }
        let configuration = WorldConnection.Configuration(host: connectedHost, port: port)
        let upload = self.upload
        append("Uploading \(url) (\(max(1, data.count / 1024)) KB)…")
        Task { [weak self] in
            do {
                try await upload(data, url, login, configuration)
                self?.append("Uploaded \(url).")
            } catch {
                self?.append("Could not upload \(url): \(error)")
            }
        }
    }

    private func saveCredentialsIfAccepted(for username: String) {
        guard let credentials = credentialsToSave, credentials.username == username else {
            credentialsToSave = nil
            return
        }
        credentialsToSave = nil
        do {
            try credentialStore.save(credentials, host: connectedHost)
        } catch {
            append("Could not save login: \(error)")
        }
    }

    private func append(_ text: String) {
        log.append(LogLine(text: text))
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }
}
