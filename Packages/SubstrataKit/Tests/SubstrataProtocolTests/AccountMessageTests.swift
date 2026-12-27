import Testing
import SubstrataTestFixtures
@testable import SubstrataProtocol

/// Login, log-out and sign-up messages checked against bytes from the upstream C++.
@Suite("Account messages")
struct AccountMessageTests {
    @Test func logInEncodesLikeUpstream() throws {
        let message = ClientMessage.logIn(username: "steady", password: "p@ssw0rd é")
        #expect(message.framed == (try GoldenFixtures.bytes("msg_log_in")))
    }

    @Test func logOutEncodesLikeUpstream() throws {
        #expect(ClientMessage.logOut.framed == (try GoldenFixtures.bytes("msg_log_out")))
    }

    @Test func signUpEncodesLikeUpstream() throws {
        let message = ClientMessage.signUp(username: "newuser", email: "newuser@example.com", password: "hunter22")
        #expect(message.framed == (try GoldenFixtures.bytes("msg_sign_up")))
    }

    @Test func descriptionNeverContainsThePassword() {
        let logIn = ClientMessage.logIn(username: "steady", password: "secret-123")
        let signUp = ClientMessage.signUp(username: "steady", email: "a@b.c", password: "secret-123")
        #expect(!String(describing: logIn).contains("secret-123"))
        #expect(!String(describing: signUp).contains("secret-123"))
    }

    @Test func loggedIn() throws {
        let message = try GoldenFixtureTests.decode("msg_logged_in")
        guard case .loggedIn(let user) = message else {
            Issue.record("expected loggedIn, got \(message)")
            return
        }
        #expect(user.userID == UserID(7))
        #expect(user.username == "steady")
        #expect(user.avatarSettings == AvatarMessageTests.sampleSettings)
        #expect(user.userFlags == 0x2)
        // Gesture settings are skipped; the gear after them is kept.
        #expect(user.equippedGear.itemCount == 1)
    }

    @Test func loggedOut() throws {
        #expect(try GoldenFixtureTests.decode("msg_logged_out") == .loggedOut)
    }

    @Test func signedUp() throws {
        #expect(try GoldenFixtureTests.decode("msg_signed_up") == .signedUp(userID: UserID(1234), username: "newuser"))
    }
}
