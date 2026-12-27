import XCTest
import SubstrataAssets
import SubstrataNet
import SubstrataProtocol
import SubstrataWorld
@testable import SubstrataClient

/// App-level tests. The protocol and network layers have their own tests
/// in Packages/SubstrataKit (run with `swift test`).
/// A channel that never connects, so `connect()` in tests stays offline.
/// The tests drive the session by calling `handle(_:)` with events directly.
final class OfflineChannel: ByteChannel, Sendable {
    func open() async throws { try await Task.sleep(for: .seconds(3600)) }
    func send(_ bytes: [UInt8]) async throws { throw ByteChannelError.notConnected }
    func receive(exactly count: Int) async throws -> [UInt8] { throw ByteChannelError.notConnected }
    func close() {}
}

@MainActor
final class WorldSessionTests: XCTestCase {
    /// A fresh settings store for each test, so settings don't leak between tests or into the app.
    private var testDefaults: UserDefaults {
        let name = "WorldSessionTests"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func makeSession(_ store: InMemoryCredentialStore = InMemoryCredentialStore(),
                             upload: WorldSession.Uploader? = nil) -> WorldSession {
        WorldSession(credentialStore: store, defaults: testDefaults, makeConnection: { config in
            WorldConnection(configuration: config, makeChannel: { _ in OfflineChannel() })
        }, makeResourceLoader: { config in
            let dir = FileManager.default.temporaryDirectory.appending(path: "WorldSessionTests-\(UUID().uuidString)")
            return ResourceLoader(cache: ResourceCache(directory: dir)) {
                ResourceDownloadConnection(configuration: config, makeChannel: { _ in OfflineChannel() })
            }
        }, upload: upload ?? { _, _, _, _ in throw ByteChannelError.notConnected })
    }

    private let handshake = ServerHandshake(
        serverProtocolVersion: 60, serverCapabilities: [], meshOptimisationVersion: 4, clientAvatarUID: UID(1)
    )

    func testDefaultsPointAtTheMainWorld() {
        let session = makeSession()
        XCTAssertEqual(session.host, "substrata.info")
        XCTAssertEqual(session.port, 7600)
        XCTAssertEqual(session.worldName, "")
        XCTAssertEqual(session.state, .disconnected)
        XCTAssertNil(session.loggedInUser)
    }

    func testSavedLoginIsUsedAutomaticallyOnConnect() {
        let store = InMemoryCredentialStore(["substrata.info": Credentials(username: "steady", password: "pw123456")])
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.accountRequest, .loggingIn(automatic: true))

        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        XCTAssertEqual(session.loggedInUser?.username, "steady")
        XCTAssertEqual(session.accountRequest, .none)
    }

    func testSavedLoginWaitsForUnlockWhenAsked() {
        let store = InMemoryCredentialStore(["substrata.info": Credentials(username: "steady", password: "pw123456")])
        let session = makeSession(store)
        session.savedLoginNeedsUnlock = true
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.accountRequest, .none)
        XCTAssertTrue(session.hasSavedLogin)

        session.logInWithSavedLogin()
        XCTAssertEqual(session.accountRequest, .loggingIn(automatic: true))
    }

    func testAllObjectsReceivedIsResetOnConnect() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertFalse(session.allObjectsReceived)
        session.handle(.message(.allObjectsSent))
        XCTAssertTrue(session.allObjectsReceived)
        session.disconnect()
        session.connect()
        XCTAssertFalse(session.allObjectsReceived)
    }

    func testTellsTheServerWhenNearOtherAvatarsAndFindsTheNearestBot() {
        let session = makeSession()
        var sent: [ClientMessage] = []
        session.onSend = { sent.append($0) }
        session.connect()
        session.handle(.connected(handshake))
        var bot = Avatar(uid: UID(5), position: WorldSession.startPosition + SIMD3(3, 0, 0))
        bot.flags = Avatar.chatBotFlag
        let person = Avatar(uid: UID(6), position: WorldSession.startPosition + SIMD3(30, 0, 0))
        session.handle(.message(.avatarCreated(bot)))
        session.handle(.message(.avatarCreated(person)))
        session.updateProximity()
        XCTAssertTrue(sent.contains(.userMovedNearToAvatar(UID(5))))
        XCTAssertFalse(sent.contains(.userMovedNearToAvatar(UID(6))))
        XCTAssertEqual(session.nearbyBotUID, UID(5))

        session.walk(to: WorldSession.startPosition + SIMD3(-20, 0, 0), heading: 0, animState: 0)
        session.updateProximity()
        XCTAssertTrue(sent.contains(.userMovedAwayFromAvatar(UID(5))))
        XCTAssertNil(session.nearbyBotUID)
    }

    func testPrivateBotRepliesAreKeptApart() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.chat(ChatMessage(senderName: "Tutor", text: "Hi", senderAvatarUID: UID(5), isPrivate: true))))
        XCTAssertEqual(session.chat.last?.isPrivate, true)
        XCTAssertEqual(session.conversation(with: UID(5)).map(\.text), ["Hi"])
    }

    func testAReconnectLogsInAgainWithThisRunsLogin() {
        let store = InMemoryCredentialStore()
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.connectionGeneration, 1)
        session.logIn(username: "steady", password: "pw123456", remember: false)
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        XCTAssertNil(store.load(host: "substrata.info"))

        session.handle(.disconnected(reason: "POSIXErrorCode(rawValue: 53)"))
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.connectionGeneration, 2)
        XCTAssertEqual(session.accountRequest, .loggingIn(automatic: true))

        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        session.logOut()
        session.disconnect()
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.accountRequest, .none)
    }

    func testNoSavedLoginMeansNoAutomaticLogin() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        XCTAssertEqual(session.accountRequest, .none)
    }

    func testRememberedLoginIsSavedOnlyAfterTheServerAccepts() {
        let store = InMemoryCredentialStore()
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))

        session.logIn(username: "steady", password: "pw123456", remember: true)
        XCTAssertEqual(session.accountRequest, .loggingIn(automatic: false))
        XCTAssertNil(store.load(host: "substrata.info"))

        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        XCTAssertEqual(store.load(host: "substrata.info"), Credentials(username: "steady", password: "pw123456"))
    }

    func testRefusedLoginShowsTheServerMessageAndSavesNothing() {
        let store = InMemoryCredentialStore()
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))

        session.logIn(username: "steady", password: "wrong", remember: true)
        session.handle(.message(.error("Login failed: username or password incorrect.")))
        XCTAssertEqual(session.accountRequest, .failed("Login failed: username or password incorrect."))
        XCTAssertNil(session.loggedInUser)
        XCTAssertNil(store.load(host: "substrata.info"))
    }

    func testSignUpIsCheckedBeforeSending() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))

        session.signUp(username: "ab", email: "a@b.c", password: "123456")
        XCTAssertEqual(session.accountRequest, .failed("Username is too short, must have at least 3 characters."))
        session.signUp(username: "abc", email: "a@b.c", password: "12345")
        XCTAssertEqual(session.accountRequest, .failed("Password is too short, must have at least 6 characters."))
    }

    func testSignUpLogsInAndSaves() {
        let store = InMemoryCredentialStore()
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))

        session.signUp(username: "newuser", email: "new@example.com", password: "hunter22")
        XCTAssertEqual(session.accountRequest, .signingUp)
        session.handle(.message(.signedUp(userID: UserID(99), username: "newuser")))
        XCTAssertEqual(session.loggedInUser?.userID, UserID(99))
        XCTAssertEqual(store.load(host: "substrata.info")?.username, "newuser")
    }

    func testLogOutForgetsTheSavedLogin() {
        let store = InMemoryCredentialStore(["substrata.info": Credentials(username: "steady", password: "pw123456")])
        let session = makeSession(store)
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))

        session.logOut()
        XCTAssertNil(store.load(host: "substrata.info"))
        session.handle(.message(.loggedOut))
        XCTAssertNil(session.loggedInUser)
    }

    func testDisconnectClearsTheAccount() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        session.handle(.disconnected(reason: nil))
        XCTAssertNil(session.loggedInUser)
        XCTAssertEqual(session.state, .disconnected)
    }

    /// The main world streams hundreds of not-yet-handled messages a second. They must not
    /// each add a log line, or SwiftUI falls behind and buttons stop responding.
    func testFloodOfUnhandledMessagesAddsOneLogLinePerType() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        let before = session.log.count
        for i in 0..<10_000 {
            session.handle(.message(.unhandled(RawMessage(type: i % 2 == 0 ? 3002 : 3016, body: []))))
        }
        XCTAssertEqual(session.log.count, before + 2)
        XCTAssertEqual(session.unhandledCounts[3002], 5_000)
        XCTAssertEqual(session.unhandledCounts[3016], 5_000)
    }

    func testDisconnectTakesEffectImmediately() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))

        session.disconnect()
        XCTAssertEqual(session.state, .disconnected)
        XCTAssertNil(session.loggedInUser)
    }

    func testLogOutTakesEffectImmediately() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))

        session.logOut()
        XCTAssertNil(session.loggedInUser)
        XCTAssertEqual(session.state, .connected)
    }

    // MARK: World streaming

    func testObjectsAndParcelsGoIntoTheWorld() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))

        var parcel = Parcel(id: ParcelID(5))
        parcel.vertices = [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)]
        session.handle(.message(.parcelList([parcel])))
        var ob = WorldObject(uid: UID(100))
        ob.position = SIMD3(5, 5, 1)
        session.handle(.message(.objectInitialSend(ob)))

        XCTAssertEqual(session.world.parcels.count, 1)
        XCTAssertEqual(session.world.objects[UID(100)]?.position, SIMD3(5, 5, 1))
        XCTAssertEqual(session.world.ownAvatarUID, UID(1))

        // A new connection starts with an empty world.
        session.disconnect()
        session.connect()
        XCTAssertTrue(session.world.parcels.isEmpty)
        XCTAssertTrue(session.world.objects.isEmpty)
    }

    /// Objects arrive by the thousand. They must not each add a log line.
    func testObjectFloodAddsNoLogLines() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        let before = session.log.count
        for i in 0..<5_000 {
            session.handle(.message(.objectInitialSend(WorldObject(uid: UID(UInt64(i))))))
        }
        XCTAssertEqual(session.log.count, before)
        XCTAssertEqual(session.world.objects.count, 5_000)
    }

    func testMovingTheCameraUpdatesItsPosition() {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        session.moveCamera(to: SIMD3(1000, -500, 2))
        XCTAssertEqual(session.cameraPosition, SIMD3(1000, -500, 2))
    }

    func testObjectsAreOffByDefaultAndRemembered() {
        let session = makeSession()
        XCTAssertFalse(session.loadsObjects)
        session.connect()
        session.handle(.connected(handshake))
        session.setLoadsObjects(true)
        XCTAssertTrue(session.loadsObjects)
        session.moveCamera(to: SIMD3(1000, 0, 2))
        XCTAssertEqual(session.cameraPosition, SIMD3(1000, 0, 2))
    }

    // MARK: Assets

    func testAssetChecksAreOffByDefault() {
        let session = makeSession()
        XCTAssertFalse(session.checksAssets)
        session.connect()
        session.handle(.connected(handshake))
        var ob = WorldObject(uid: UID(100))
        ob.modelURL = "chair_1.bmesh"
        session.handle(.message(.objectInitialSend(ob)))
        XCTAssertEqual(session.assetReport.total.requested, 0)
    }

    func testAssetChecksStartOffEvenIfAnEarlierBuildRememberedThemOn() {
        let defaults = UserDefaults(suiteName: "WorldSessionTests.assetChecks")!
        defaults.removePersistentDomain(forName: "WorldSessionTests.assetChecks")
        defaults.set(true, forKey: WorldSession.checksAssetsKey)
        let session = WorldSession(credentialStore: InMemoryCredentialStore(), defaults: defaults,
                                   makeConnection: { _ in fatalError("not connecting") })
        XCTAssertFalse(session.checksAssets)
        XCTAssertNil(defaults.object(forKey: WorldSession.checksAssetsKey))
    }

    func testAssetChecksQueueEachObjectsResourcesOnce() async throws {
        let session = makeSession()
        session.connect()
        session.handle(.connected(handshake))
        var ob = WorldObject(uid: UID(100))
        ob.modelURL = "chair_1.bmesh"
        var m = WorldMaterial()
        m.colourTextureURL = "wood_2.jpg"
        ob.materials = [m]
        session.handle(.message(.objectInitialSend(ob)))
        session.handle(.message(.objectInitialSend(WorldObject(uid: UID(101))))) // Nothing to fetch.

        session.setChecksAssets(true)
        XCTAssertTrue(session.checksAssets)
        // The handshake above offers neither Basis textures nor optimised meshes, so these are
        // the original files. The server never answers, so both stay in flight.
        for _ in 0..<40 where session.assetReport.total.requested < 2 {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(session.assetReport.tallies[.mesh]?.requested, 1)
        XCTAssertEqual(session.assetReport.tallies[.imageTexture]?.requested, 1)

        session.setChecksAssets(false)
        XCTAssertEqual(session.assetReport, AssetChecker.Report())
        session.disconnect()
    }

    // MARK: Map tiles

    func testMapTileMaths() {
        // Zoom level 3 tiles are 640 m across; tile (0, 0) covers x and y from 0 to 640.
        XCTAssertEqual(MapTile.width(z: 3), 640)
        XCTAssertEqual(MapTile(x: 0, y: 0, z: 3).worldRect, CGRect(x: 0, y: 0, width: 640, height: 640))
        XCTAssertEqual(MapTile(x: -1, y: 2, z: 0).worldRect, CGRect(x: -5120, y: 10240, width: 5120, height: 5120))
        // The website flips y: tile y 0 is asked for as y = -1.
        XCTAssertEqual(MapTile(x: 2, y: 0, z: 3).url(host: "substrata.info")?.absoluteString, "https://substrata.info/tile?x=2&y=-1&z=3")
        // The level whose 256 px tiles are at least as sharp as the screen, clamped to the levels the server has.
        XCTAssertEqual(MapTile.zoomLevel(pointsPerMetre: 100), 6)
        XCTAssertEqual(MapTile.zoomLevel(pointsPerMetre: 0.001), 0)
        XCTAssertEqual(MapTile.zoomLevel(pointsPerMetre: 0.4), 3) // 256 px over 640 m
        let visible = MapTile.tiles(covering: CGRect(x: -10, y: -10, width: 20, height: 20), z: 3)
        XCTAssertEqual(Set(visible), [MapTile(x: -1, y: -1, z: 3), MapTile(x: 0, y: -1, z: 3), MapTile(x: -1, y: 0, z: 3), MapTile(x: 0, y: 0, z: 3)])
    }

    // MARK: Avatars and chat

    /// Connects offline and records what the session sends.
    private func connectedSession(_ store: InMemoryCredentialStore = InMemoryCredentialStore()) -> (WorldSession, Box) {
        let session = makeSession(store)
        let sent = Box()
        session.onSend = { sent.messages.append($0) }
        session.connect()
        session.handle(.connected(handshake))
        return (session, sent)
    }

    final class Box { var messages: [ClientMessage] = [] }

    func testConnectingCreatesOurAvatarAfterTheSavedLogin() {
        let store = InMemoryCredentialStore(["substrata.info": Credentials(username: "steady", password: "pw123456")])
        let (_, sent) = connectedSession(store)
        // Upstream order: log in, then create the avatar.
        XCTAssertEqual(sent.messages.first, .logIn(username: "steady", password: "pw123456"))
        guard sent.messages.count >= 2, case .createAvatar(let avatar) = sent.messages[1] else {
            return XCTFail("expected createAvatar second, got \(sent.messages)")
        }
        XCTAssertEqual(avatar.uid, handshake.clientAvatarUID)
        XCTAssertEqual(avatar.position, WorldSession.startPosition)
    }

    func testLoggingInSendsOurNameAndLooks() {
        let (session, sent) = connectedSession()
        var settings = AvatarSettings()
        settings.modelURL = "me.bmesh"
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady", avatarSettings: settings))))
        guard case .avatarFullUpdate(let avatar) = sent.messages.last else {
            return XCTFail("expected avatarFullUpdate, got \(String(describing: sent.messages.last))")
        }
        XCTAssertEqual(avatar.uid, handshake.clientAvatarUID)
        XCTAssertEqual(avatar.name, "steady")
        XCTAssertEqual(avatar.settings.modelURL, "me.bmesh")
    }

    func testChatNeedsALogin() {
        let (session, sent) = connectedSession()
        XCTAssertEqual(session.chatUnavailableReason, "Log in to chat.")
        session.sendChat("hello")
        XCTAssertFalse(sent.messages.contains(.chat("hello")))

        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        XCTAssertNil(session.chatUnavailableReason)
        session.sendChat("  hello  ")
        XCTAssertEqual(sent.messages.last, .chat("hello"))
        session.sendChat("   ")
        XCTAssertEqual(sent.messages.last, .chat("hello"))
    }

    func testChatLinesNoticesAndUnreadCount() {
        let (session, _) = connectedSession()
        // Already here when we arrived: no notice.
        session.handle(.message(.avatarIsHere(Avatar(uid: UID(5), name: "alice"))))
        session.handle(.message(.avatarCreated(Avatar(uid: UID(6), name: "bob"))))
        // Our own avatar arriving is not announced.
        session.handle(.message(.avatarCreated(Avatar(uid: handshake.clientAvatarUID, name: "steady"))))
        session.handle(.message(.chat(ChatMessage(senderName: "alice", text: "hi", senderAvatarUID: UID(5)))))
        session.handle(.message(.chat(ChatMessage(senderName: "steady", text: "hey", senderAvatarUID: handshake.clientAvatarUID))))
        session.handle(.message(.avatarDestroyed(UID(6))))

        XCTAssertEqual(session.chat.map(\.sender), ["bob", "alice", "steady", "bob"])
        XCTAssertEqual(session.chat.map(\.text), ["joined", "hi", "hey", "left"])
        XCTAssertEqual(session.chat.map(\.kind), [.notice, .message(isOwn: false), .message(isOwn: true), .notice])
        // Only other people's lines count as unread.
        XCTAssertEqual(session.unreadChat, 1)
        session.chatIsVisible = true
        XCTAssertEqual(session.unreadChat, 0)

        XCTAssertEqual(session.otherAvatars.map(\.name), ["alice"])
    }

    /// Blocking hides someone's chat, past and future, their comings and goings, and their
    /// avatar; unblocking shows them again.
    func testBlockingHidesChatAndAvatar() {
        let (session, _) = connectedSession()
        session.handle(.message(.avatarIsHere(Avatar(uid: UID(5), name: "alice"))))
        session.handle(.message(.avatarIsHere(Avatar(uid: UID(6), name: "bob"))))
        session.handle(.message(.chat(ChatMessage(senderName: "alice", text: "hi", senderAvatarUID: UID(5)))))
        session.handle(.message(.chat(ChatMessage(senderName: "bob", text: "yo", senderAvatarUID: UID(6)))))

        session.block("alice")
        XCTAssertTrue(session.isBlocked("alice"))
        XCTAssertEqual(session.chat.map(\.text), ["yo"])
        XCTAssertEqual(Set(session.shownAvatars.values.map(\.name)), ["bob"])

        session.handle(.message(.chat(ChatMessage(senderName: "alice", text: "again", senderAvatarUID: UID(5)))))
        session.handle(.message(.avatarDestroyed(UID(5))))
        XCTAssertEqual(session.chat.map(\.text), ["yo"])
        // A blocked person's lines don't count as unread either.
        XCTAssertEqual(session.unreadChat, 2)

        session.unblock("alice")
        session.handle(.message(.chat(ChatMessage(senderName: "alice", text: "back", senderAvatarUID: nil))))
        XCTAssertEqual(session.chat.map(\.text), ["yo", "back"])
    }

    func testMovingTheViewMovesOurAvatarTenTimesASecondAtMost() async throws {
        let (session, sent) = connectedSession()
        func transforms() -> [AvatarTransformUpdate] {
            sent.messages.compactMap { if case .avatarTransformUpdate(let u) = $0 { u } else { nil } }
        }
        session.moveCamera(to: SIMD3(10, 0, 2))
        session.moveCamera(to: SIMD3(20, 0, 2))
        session.moveCamera(to: SIMD3(30, 0, 2))
        XCTAssertEqual(transforms().map(\.position), [SIMD3(10, 0, 2)])
        // The last position goes out once the interval has passed.
        for _ in 0..<20 where transforms().count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(transforms().map(\.position), [SIMD3(10, 0, 2), SIMD3(30, 0, 2)])
        XCTAssertEqual(transforms().last?.avatarUID, handshake.clientAvatarUID)
    }

    /// Walking sends where we are, which way we face and how we move; the area around is
    /// loaded again only every few metres, and stopping leaves the view where we stood.
    func testWalkingSendsHeadingAndAnimState() async throws {
        let (session, sent) = connectedSession()
        func transforms() -> [AvatarTransformUpdate] {
            sent.messages.compactMap { if case .avatarTransformUpdate(let u) = $0 { u } else { nil } }
        }
        session.walk(to: SIMD3(1, 0, 1.67), heading: 0.5, animState: 0)
        XCTAssertEqual(session.ownAvatarPosition, SIMD3(1, 0, 1.67))
        XCTAssertEqual(session.cameraPosition, WorldSession.startPosition)
        XCTAssertEqual(transforms().last?.position, SIMD3(1, 0, 1.67))
        XCTAssertEqual(transforms().last?.rotation, SIMD3(0, 0, 0.5))
        XCTAssertEqual(transforms().last?.animStateAndInputFlags, 0)

        // Past the reload distance, the view follows.
        session.walk(to: SIMD3(5, 0, 1.67), heading: 0.5, animState: 1)
        XCTAssertEqual(session.cameraPosition, SIMD3(5, 0, 1.67))
        for _ in 0..<20 where transforms().last?.animStateAndInputFlags != 1 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(transforms().last?.position, SIMD3(5, 0, 1.67))
        XCTAssertEqual(transforms().last?.animStateAndInputFlags, 1)

        // Standing still sends nothing more.
        let count = transforms().count
        session.walk(to: SIMD3(5, 0, 1.67), heading: 0.5, animState: 1)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(transforms().count, count)

        session.walk(to: SIMD3(6, 0, 1.67), heading: 0.5, animState: 4)
        session.stopWalking()
        XCTAssertEqual(session.cameraPosition, SIMD3(6, 0, 1.67))
        XCTAssertEqual(session.ownAvatarPosition, SIMD3(6, 0, 1.67))
    }

    /// Using an object with a script tells the server; one with a link leaves it to the view.
    /// Touching a scripted object is told at most twice a second.
    func testUsingAndTouchingObjects() {
        let (session, sent) = connectedSession()
        var scripted = WorldObject(uid: UID(10))
        scripted.script = "function onUserUsedObject(a, o) end\nfunction onUserTouchedObject(a, o) end"
        var linked = WorldObject(uid: UID(11))
        linked.targetURL = "https://substrata.info"
        session.handle(.message(.objectInitialSend(scripted)))
        session.handle(.message(.objectInitialSend(linked)))

        XCTAssertEqual(session.use(UID(10)), .runScript)
        XCTAssertEqual(sent.messages.last, .userUsedObject(UID(10)))
        XCTAssertEqual(session.use(UID(11)), .openLink(URL(string: "https://substrata.info")!))
        XCTAssertEqual(session.use(UID(99)), .nothing)

        session.touched([UID(10), UID(11)])
        session.touched([UID(10)])
        XCTAssertEqual(sent.messages.filter { $0 == .userTouchedObject(UID(10)) }.count, 1)
        XCTAssertFalse(sent.messages.contains(.userTouchedObject(UID(11))))
    }

    /// A `sub://` link within this world moves us; one to another world connects there and
    /// starts at its spawn point.
    func testVisitingLinks() throws {
        let (session, _) = connectedSession()
        let here = try XCTUnwrap(SubURL("sub://substrata.info/?x=100&y=200&z=3&heading=180"))
        XCTAssertEqual(session.visit(here), .here(SIMD3(100, 200, 3), heading: 180 * Double.pi / 180))
        XCTAssertEqual(session.cameraPosition, SIMD3(100, 200, 3))
        XCTAssertEqual(session.visit(try XCTUnwrap(SubURL("sub://substrata.info/parcel/42"))), .noSuchParcel(42))

        XCTAssertEqual(session.visit(try XCTUnwrap(SubURL("sub://substrata.info/alice"))), .elsewhere("alice"))
        XCTAssertEqual(session.worldName, "alice")
        XCTAssertEqual(session.state, .connecting)
        session.handle(.connected(handshake))
        var settings = WorldSettings()
        settings.flags = WorldSettings.useSpawnPointFlag
        settings.spawnPoint = SIMD3(7, 8, 9)
        session.handle(.message(.worldSettings(settings, isInitialSend: true, senderAvatarUID: nil)))
        XCTAssertEqual(session.cameraPosition, SIMD3(7, 8, 9))
    }

    /// Switching server from the picker: the saved login that goes in is the new server's
    /// own, never the old one's, and the server and world are remembered for the next launch.
    func testSwitchingServerUsesThatServersLoginAndIsRemembered() throws {
        let store = InMemoryCredentialStore([
            "substrata.info": Credentials(username: "steady", password: "main-pw"),
            "fork.example.com": Credentials(username: "steadyfork", password: "fork-pw"),
        ])
        let (session, sent) = connectedSession(store)
        XCTAssertEqual(sent.messages.first, .logIn(username: "steady", password: "main-pw"))
        sent.messages = []

        session.switchTo(host: "fork.example.com", world: " alice ")
        XCTAssertEqual(session.state, .connecting)
        XCTAssertTrue(session.switchingWorlds)
        XCTAssertEqual(session.worldName, "alice")
        session.handle(.connected(handshake))
        XCTAssertEqual(session.connectedHost, "fork.example.com")
        XCTAssertFalse(session.switchingWorlds)
        XCTAssertEqual(sent.messages.first, .logIn(username: "steadyfork", password: "fork-pw"))
        XCTAssertFalse(sent.messages.contains(.logIn(username: "steady", password: "main-pw")))
        XCTAssertTrue(session.isCurrent(host: "Fork.Example.com", world: "alice"))
        XCTAssertFalse(session.isCurrent(host: "fork.example.com", world: ""))
        XCTAssertEqual(session.recentServers, ["fork.example.com"])
    }

    func testLastServerAndWorldComeBackAtLaunch() {
        let name = "WorldSessionTests.lastServer"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        func session() -> WorldSession {
            WorldSession(credentialStore: InMemoryCredentialStore(), defaults: defaults, makeConnection: { config in
                WorldConnection(configuration: config, makeChannel: { _ in OfflineChannel() })
            })
        }
        let first = session()
        first.switchTo(host: "fork.example.com", world: "bob")
        first.handle(.connected(handshake))
        first.disconnect()

        let second = session()
        XCTAssertEqual(second.host, "fork.example.com")
        XCTAssertEqual(second.worldName, "bob")
        second.switchTo(host: "substrata.info", world: "")
        second.handle(.connected(handshake))
        // The main server is always offered, so it isn't kept in the list.
        XCTAssertEqual(second.recentServers, ["fork.example.com"])
        second.forgetServer("fork.example.com")
        XCTAssertEqual(second.recentServers, [])

        // Something that isn't a server name is never connected to at launch.
        defaults.set("bad host/", forKey: WorldSession.lastHostKey)
        XCTAssertEqual(session().host, "substrata.info")
    }

    /// After a failed connection, going to the same world connects again rather than moving
    /// the camera in a world that isn't there.
    func testVisitingAfterAFailedConnectionConnects() throws {
        let (session, _) = connectedSession()
        session.handle(.disconnected(reason: "timed out"))
        XCTAssertEqual(session.visit(try XCTUnwrap(SubURL("sub://substrata.info/"))), .elsewhere("substrata.info"))
        XCTAssertEqual(session.state, .connecting)
    }

    func testPickerLinksKeepOddWorldNames() throws {
        let url = try XCTUnwrap(ServerPicker.link(host: "substrata.info", world: " some one?x=1 "))
        XCTAssertEqual(url.host, "substrata.info")
        XCTAssertEqual(url.world, "some one?x=1")
        XCTAssertNil(url.position)
        XCTAssertEqual(try XCTUnwrap(ServerPicker.link(host: "substrata.info", world: "")).world, "")
        XCTAssertEqual(try XCTUnwrap(ServerPicker.link(host: "substrata.info", world: "parcel/5")).parcel, nil)
    }

    /// Getting on a jet ski takes over simulating it and tells everyone; driving sends where it
    /// is; getting off says so.
    func testBoardingRidingAndLeavingAVehicle() throws {
        let (session, sent) = connectedSession()
        var jetSki = WorldObject(uid: UID(20))
        jetSki.script = "<script><boat><seat><seat_position>0 0 1</seat_position></seat></boat></script>"
        jetSki.flags = 1 << 3 // Dynamic.
        var parked = WorldObject(uid: UID(21))
        parked.script = jetSki.script
        session.handle(.message(.objectInitialSend(jetSki)))
        session.handle(.message(.objectInitialSend(parked)))

        XCTAssertEqual(session.use(UID(20)), .ride)
        XCTAssertEqual(session.board(UID(21)), .notDynamic)
        guard case .aboard(seat: 0, _) = session.board(UID(20)) else { return XCTFail("Not aboard") }
        XCTAssertTrue(sent.messages.contains { if case .objectPhysicsOwnershipTaken(UID(20), 1, _, false) = $0 { true } else { false } })
        XCTAssertTrue(sent.messages.contains(.avatarEnteredVehicle(avatar: UID(1), vehicle: UID(20), seat: 0, renewal: false)))
        XCTAssertEqual(session.world.objects[UID(20)]?.physicsOwnerID, 1)

        let moved = ObjectPhysicsTransform(uid: UID(20), position: SIMD3(5, 0, 0), rotation: SIMD4(0, 0, 0, 1), clientTime: 0)
        session.ride(vehicle: moved, eyes: SIMD3(5, 0, 2), heading: 0)
        XCTAssertTrue(sent.messages.contains { if case .objectPhysicsTransformUpdate(let t) = $0 { t.position == SIMD3(5, 0, 0) } else { false } })
        XCTAssertEqual(session.world.objects[UID(20)]?.position, SIMD3(5, 0, 0))
        XCTAssertEqual(session.ownAvatarPosition, SIMD3(5, 0, 2))

        session.leaveVehicle()
        XCTAssertEqual(sent.messages.last, .avatarExitedVehicle(UID(1)))
        XCTAssertNil(session.riding)
    }

    func testDisconnectClearsChatAndPeople() {
        let (session, _) = connectedSession()
        session.handle(.message(.avatarIsHere(Avatar(uid: UID(5), name: "alice"))))
        session.handle(.message(.chat(ChatMessage(senderName: "alice", text: "hi"))))
        session.disconnect()
        session.connect()
        XCTAssertTrue(session.chat.isEmpty)
        XCTAssertTrue(session.otherAvatars.isEmpty)
        session.disconnect()
    }

    // MARK: Uploads

    /// The server asks for a file our avatar refers to; it goes up with the login in use,
    /// even when that login isn't saved.
    func testRequestedFileIsUploadedWithTheLoginInUse() async {
        let uploaded = expectation(description: "upload")
        final class Got: @unchecked Sendable { var value: ([UInt8], String, Credentials, String)? }
        let box = Got()
        let session = makeSession(upload: { data, url, login, config in
            box.value = (data, url, login, config.host)
            uploaded.fulfill()
        })
        session.connect()
        session.handle(.connected(handshake))
        session.offerFiles(["me_1.bmesh": [1, 2, 3]])
        session.logIn(username: "steady", password: "pw123456", remember: false)
        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        session.handle(.message(.getFile(url: "me_1.bmesh")))
        await fulfillment(of: [uploaded], timeout: 5)
        XCTAssertEqual(box.value?.0, [1, 2, 3])
        XCTAssertEqual(box.value?.1, "me_1.bmesh")
        XCTAssertEqual(box.value?.2, Credentials(username: "steady", password: "pw123456"))
        XCTAssertEqual(box.value?.3, "substrata.info")
        session.disconnect()
    }

    func testUnknownOrLoggedOutFileRequestsUploadNothing() async throws {
        let session = makeSession(upload: { _, _, _, _ in XCTFail("nothing should be uploaded") })
        session.connect()
        session.handle(.connected(handshake))
        session.handle(.message(.getFile(url: "someone_else.bmesh")))
        session.offerFiles(["me_1.bmesh": [1]])
        session.handle(.message(.getFile(url: "me_1.bmesh")))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(session.log.contains { $0.text.contains("doesn't have") })
        XCTAssertTrue(session.log.contains { $0.text.contains("log in first") })
        session.disconnect()
    }

    func testWearingAnAvatarSendsItKeepsItAndOffersItsFiles() async throws {
        let (session, sent) = connectedSession()
        var settings = AvatarSettings()
        settings.modelURL = "me_1.bmesh"
        let notLoggedIn = await session.wearAvatar(settings, files: ["me_1.bmesh": [1, 2]])
        XCTAssertFalse(notLoggedIn)

        session.handle(.message(.loggedIn(LoggedInUser(userID: UserID(7), username: "steady"))))
        let worn = await session.wearAvatar(settings, files: ["me_1.bmesh": [1, 2]])
        XCTAssertTrue(worn)
        guard case .avatarFullUpdate(let avatar) = sent.messages.last else {
            return XCTFail("expected avatarFullUpdate, got \(String(describing: sent.messages.last))")
        }
        XCTAssertEqual(avatar.settings.modelURL, "me_1.bmesh")
        XCTAssertEqual(avatar.name, "steady")
        // Kept for later updates, offered for upload, and drawn from the cache.
        XCTAssertEqual(session.loggedInUser?.avatarSettings.modelURL, "me_1.bmesh")
        XCTAssertEqual(session.filesToOffer["me_1.bmesh"], [1, 2])
        let cached = await session.sharedResourceLoader().cache.data(for: "me_1.bmesh")
        XCTAssertEqual(cached, [1, 2])
        session.disconnect()
    }

    func testGesturesAreSentShownAndStoppedOnce() {
        let (session, sent) = connectedSession()
        let uid = handshake.clientAvatarUID
        session.handle(.message(.avatarCreated(Avatar(uid: uid, name: "steady"))))
        let wave = AvatarGesture.defaults.first { $0.gesture.name == "Waving 1" }!.gesture
        session.performGesture(wave)
        guard case let .avatarPerformGesture(sentUID, gesture) = sent.messages.last else {
            return XCTFail("expected avatarPerformGesture, got \(String(describing: sent.messages.last))")
        }
        XCTAssertEqual(sentUID, uid)
        XCTAssertEqual(gesture.name, "Waving 1")
        XCTAssertEqual(gesture.url, "Waving 1.subanim")
        XCTAssertEqual(gesture.startGlobalTime, session.currentGlobalTime, accuracy: 1)
        XCTAssertEqual(session.ownGesture, gesture)
        XCTAssertEqual(session.world.avatarGestures[uid], gesture)

        session.stopGesture()
        XCTAssertEqual(sent.messages.last, .avatarStopGesture(uid))
        XCTAssertNil(session.ownGesture)
        let count = sent.messages.count
        session.stopGesture()
        XCTAssertEqual(sent.messages.count, count)
        session.disconnect()
    }

    func testOthersGesturesGoIntoTheWorld() {
        let (session, _) = connectedSession()
        session.handle(.message(.avatarIsHere(Avatar(uid: UID(5), name: "alice"))))
        let clap = AvatarGesture(name: "Clapping", flags: AvatarGesture.loop, startGlobalTime: 5)
        session.handle(.message(.avatarPerformGesture(UID(5), clap)))
        XCTAssertEqual(session.world.avatarGestures[UID(5)], clap)
        XCTAssertNil(session.ownGesture)
        session.handle(.message(.avatarStopGesture(UID(5))))
        XCTAssertNil(session.world.avatarGestures[UID(5)])
        session.disconnect()
    }
}
