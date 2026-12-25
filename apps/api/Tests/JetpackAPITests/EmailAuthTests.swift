import Crypto
import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import JetpackAPI

private let origin = "https://jetpack.example"
private let headers: HTTPFields = [.origin: origin, .init("X-Jetpack-CSRF")!: "1", .contentType: "application/json"]
private let login = "/v1/auth/login"
private let logout = "/v1/auth/logout"
private let change = "/v1/auth/change-password"
private let valid = ByteBuffer(string: #"{"email":"Alice@example.test","password":"synthetic-only"}"#)

@Test func disabledAuthentication() async throws {
    try await makeApplication().test(.router) { client in
        for path in [login, logout, change] {
            let response = try await client.execute(uri: path, method: .post, headers: headers, body: valid)
            #expect(response.status == .serviceUnavailable)
            #expect(response.headers[.cacheControl] == "no-store")
            #expect(response.headers[.setCookie] == nil)
        }
        let registration = try await client.execute(uri: "/v1/auth/register", method: .post)
        #expect(registration.status == .notFound)
    }
}
private actor Sessions: SessionWriter {
    var rows: [Data: UserAccess] = [:]

    func insert(digest: Data, verified: EmailCredential, expiresAt: Date) -> Bool {
        rows[digest] = UserAccess(id: verified.userID, expiresAt: expiresAt, revoked: false, kind: .user)
        return true
    }

    func revoke(digest: Data) { rows[digest] = nil }

    func lookup(_ token: String) -> UserAccess? {
        rows[Data(SHA256.hash(data: Data(token.utf8)))]
    }
}

private struct Accounts: CredentialStore {
    let id = UUID()
    func credential(email: String) -> EmailCredential? {
        guard email == "alice@example.test" else { return nil }
        return EmailCredential(userID: id, hash: "$argon2id$v=19$m=65536,t=3,p=1$SiOXRybiJPz/PlnN9XqBmw$bc7LPfF/IpxRMo8ex7FzDCBC883FjeLnhFrbah901J0")
    }
}

private struct Fixture: Sendable {
    let accounts = Accounts()
    let sessions = Sessions()
    func app() -> some ApplicationProtocol {
        let auth = EmailAuth(origin: origin, credentials: accounts, sessions: sessions)
        return makeApplication(auth: auth) { await sessions.lookup($0) }
    }
}

@Test func onlyVerifiedCredentialsIssueCookie() async throws {
    let fixture = Fixture()
    try await fixture.app().test(.live) { client in
        for json in [#"{"email":"alice@example.test","password":"wrong"}"#,
                     #"{"email":"absent@example.test","password":"synthetic-only"}"#] {
            let denied = try await client.execute(uri: login, method: .post, headers: headers, body: .init(string: json))
            #expect(denied.status == .unauthorized)
            #expect(denied.headers[.cacheControl] == "no-store")
            #expect(denied.headers[.setCookie] == nil)
            #expect(denied.body.readableBytes == 0)
        }
        #expect(await fixture.sessions.rows.isEmpty)
        let response = try await client.execute(uri: login, method: .post, headers: headers, body: valid)
        try #require(response.status == .noContent)
        #expect(response.headers[.cacheControl] == "no-store")
        #expect(response.body.readableBytes == 0)
        let cookie = try #require(response.headers[.setCookie])
        let fields = cookie.components(separatedBy: "; ")
        #expect(Set(fields.dropFirst()) == ["Path=/", "Secure", "HttpOnly", "SameSite=Strict", "Max-Age=28800"])
        #expect(fields[0].hasPrefix("__Host-jetpack="))
        let token = String(fields[0].dropFirst("__Host-jetpack=".count))
        #expect(token.count >= 43)
        let row = try #require(await fixture.sessions.lookup(token))
        #expect(row.id == fixture.accounts.id)
        #expect(abs(row.expiresAt.timeIntervalSinceNow - 28800) < 10)
    }
}
private func signIn(_ client: any TestClientProtocol) async throws -> String {
    let response = try await client.execute(uri: login, method: .post, headers: headers, body: valid)
    let value = try #require(response.headers[.setCookie])
    return String(value.prefix { $0 != ";" })
}

@Test func cookieResolvesExistingIdentity() async throws {
    let fixture = Fixture()
    try await fixture.app().test(.live) { client in
        let cookie = try await signIn(client)
        let response = try await client.execute(uri: "/v1/me", method: .get, headers: [.cookie: "other=x; \(cookie)"])
        try #require(response.status == .ok)
        let result = try JSONDecoder().decode([String: UUID].self, from: Data(response.body.readableBytesView))
        #expect(result == ["id": fixture.accounts.id])
        for ambiguous: HTTPFields in [[.cookie: "\(cookie); \(cookie)"], [.cookie: cookie, .authorization: "invalid"]] {
            let rejected = try await client.execute(uri: "/v1/me", method: .get, headers: ambiguous)
            #expect(rejected.status == .unauthorized)
        }
    }
}
@Test func logoutRevokesOnlyCurrentCookie() async throws {
    try await Fixture().app().test(.live) { client in
        let first = try await signIn(client)
        let other = try await signIn(client)
        #expect(first != other)
        var request = headers
        request[.cookie] = first
        let response = try await client.execute(uri: logout, method: .post, headers: request)
        #expect(response.status == .noContent)
        #expect(response.headers[.cacheControl] == "no-store")
        #expect(response.headers[.setCookie] == "__Host-jetpack=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0")
        let replay = try await client.execute(uri: "/v1/me", method: .get, headers: [.cookie: first])
        #expect(replay.status == .unauthorized)
        let unaffected = try await client.execute(uri: "/v1/me", method: .get, headers: [.cookie: other])
        #expect(unaffected.status == .ok)
    }
}
@Test func mutationsRequireTrustedOriginAndCSRFHeader() async throws {
    let fixture = Fixture()
    try await fixture.app().test(.router) { client in
        let cookie = try await signIn(client)
        for path in [login, logout, change] {
            for (source, marker): (String?, String?) in [(nil, "1"), (origin + ".evil.test", "1"), (origin, nil)] {
                var forged = headers
                forged[.cookie] = cookie
                forged[.origin] = source
                forged[.init("X-Jetpack-CSRF")!] = marker
                let response = try await client.execute(uri: path, method: .post, headers: forged, body: valid)
                #expect(response.status == .forbidden)
                #expect(response.headers[.setCookie] == nil)
            }
        }
        let check = try await client.execute(uri: "/v1/me", method: .get, headers: [.cookie: cookie])
        #expect(check.status == .ok)
        #expect(await fixture.sessions.rows.count == 1)
    }
}
@Test func throttlesCanonicalEmailBeforeVerification() async throws {
    let fixture = Fixture()
    try await fixture.app().test(.router) { client in
        let wrong = ByteBuffer(string: #"{"email":" alice@EXAMPLE.test ","password":"invalid"}"#)
        for _ in 0..<5 {
            let response = try await client.execute(uri: login, method: .post, headers: headers, body: wrong)
            #expect(response.status == .unauthorized)
        }
        let blocked = try await client.execute(uri: login, method: .post, headers: headers, body: valid)
        #expect(blocked.status == .tooManyRequests)
        #expect(blocked.headers[.retryAfter] == "60")
        let payload = ByteBuffer(string: #"{"email":"Alice@example.test","password":"wrong","newPassword":"synthetic-only-change"}"#)
        let changeResponse = try await client.execute(uri: change, method: .post, headers: headers, body: payload)
        #expect(changeResponse.status == .tooManyRequests)
        #expect(await fixture.sessions.rows.isEmpty)
    }
}
@Test func missingSessionLookupDisablesLogin() async throws {
    let sessions = Sessions()
    let auth = EmailAuth(origin: origin, credentials: Accounts(), sessions: sessions)
    try await makeApplication(auth: auth).test(.router) { client in
        let response = try await client.execute(uri: login, method: .post, headers: headers, body: valid)
        #expect(response.status == .serviceUnavailable)
        #expect(await sessions.rows.isEmpty)
    }
}
@Test func processBudgetExpiresAfterOneMinute() async {
    let throttle = LoginThrottle()
    let now = ContinuousClock.now
    for index in 0..<30 {
        #expect(await throttle.admit("\(index)@example.test", now: now))
    }
    #expect(await !throttle.admit("other@example.test", now: now))
    #expect(await throttle.admit("other@example.test", now: now + .seconds(60)))
}

private struct UnavailableWriter: SessionWriter {
    struct Offline: Error {}
    func insert(digest: Data, verified: EmailCredential, expiresAt: Date) throws -> Bool { throw Offline() }
    func revoke(digest: Data) throws { throw Offline() }
}

@Test func failedWriteNeverIssuesCookie() async throws {
    let auth = EmailAuth(origin: origin, credentials: Accounts(), sessions: UnavailableWriter())
    try await makeApplication(auth: auth, lookup: { _ in nil }).test(.router) { client in
        let response = try await client.execute(uri: login, method: .post, headers: headers, body: valid)
        #expect(response.status == .serviceUnavailable)
        #expect(response.headers[.setCookie] == nil)
        #expect(response.body.readableBytes == 0)
    }
}
