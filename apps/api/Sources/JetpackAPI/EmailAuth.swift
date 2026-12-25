import CArgon2
import Crypto
import Foundation
import Hummingbird

struct EmailCredential: Sendable {
    let userID: UUID
    let hash: String
    var temporaryExpiresAt: Date? = nil
}

protocol CredentialStore: Sendable {
    func credential(email: String) async throws -> EmailCredential?
}

protocol TemporaryPasswordStore: CredentialStore {
    func replaceTemporary(_ account: EmailCredential, newHash: String) async throws -> Bool
}

protocol SessionWriter: Sendable {
    func insert(digest: Data, verified: EmailCredential, expiresAt: Date) async throws -> Bool
    func revoke(digest: Data) async throws
}

// Shared by all requests to this application, not across processes.
actor LoginThrottle {
    private var attempts: [(key: Data, instant: ContinuousClock.Instant)] = []

    func admit(_ email: String, now: ContinuousClock.Instant = .now) -> Bool {
        attempts.removeAll { $0.instant + .seconds(60) <= now }
        let key = digest(email)
        guard attempts.count < 30, attempts.filter({ $0.key == key }).count < 5 else { return false }
        attempts.append((key, now))
        return true
    }
}

struct EmailAuth: Sendable {
    let throttle = LoginThrottle()
    let origin: String
    let credentials: any CredentialStore
    let sessions: any SessionWriter

    func permits(_ headers: HTTPFields) -> Bool {
        origin.hasPrefix("https://") && headers[values: .origin] == [origin]
            && headers[values: .init("X-Jetpack-CSRF")!] == ["1"]
    }
}

private struct Login: Decodable {
    let email: String
    let password: String
    let newPassword: String?
}

func digest(_ token: String) -> Data { Data(SHA256.hash(data: Data(token.utf8))) }
private let cookieName = "__Host-jetpack"
private let attributes = "Path=/; Secure; HttpOnly; SameSite=Strict"
private let lifetime = 28800
let unavailable = Response(status: .serviceUnavailable, headers: [.cacheControl: "no-store"])
let denied = Response(status: .unauthorized, headers: [.cacheControl: "no-store"])

// Keep memory-hard verification off the cooperative executor. Serialize to cap memory use.
private let verification = DispatchQueue(label: "jetpack.argon2id")
func verifies(_ password: String, hash: String?) async -> Bool {
    let dummy = "$argon2id$v=19$m=65536,t=3,p=1$pXj8srbnqdLeC9xtEB0zlw$2yrZ44+aXelaH+NZNdySws5gphqs3vQjMZbR1DQadkA"
    let encoded = hash ?? dummy
    guard !encoded.utf8.contains(0) else { return false }
    return await withCheckedContinuation { continuation in
        verification.async {
            let result = password.withCString { argon2id_verify(encoded, $0, password.utf8.count) }
            continuation.resume(returning: result == 0)
        }
    }
}

private func passwordHash(_ password: String) async -> String? {
    await withCheckedContinuation { continuation in
        verification.async {
            var encoded = [CChar](repeating: 0, count: 128)
            let result = SymmetricKey(size: .bits128).withUnsafeBytes { salt in
                password.withCString { bytes in
                    argon2id_hash_encoded(3, 65536, 1, bytes, password.utf8.count,
                                          salt.baseAddress, salt.count, 32, &encoded, 128)
                }
            }
            let hash = result == 0 ? encoded.withUnsafeBufferPointer { String(validatingCString: $0.baseAddress!) } : nil
            continuation.resume(returning: hash)
        }
    }
}

struct BrowserSession {
    let token = SymmetricKey(size: .bits256).withUnsafeBytes {
        Data($0).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
    let expiresAt = Date.now.addingTimeInterval(Double(lifetime))
    var tokenDigest: Data { digest(token) }
    var response: Response {
        Response(status: .noContent, headers: [
            .cacheControl: "no-store", .setCookie: "\(cookieName)=\(token); \(attributes); Max-Age=\(lifetime)"
        ])
    }
}

func registerEmailAuth(on router: Router<BasicRequestContext>, auth: EmailAuth?) {
    @Sendable func authenticate(_ request: Request, changing: Bool) async -> Response {
        guard let auth else { return unavailable }
        guard auth.permits(request.headers) else {
            return Response(status: .forbidden, headers: [.cacheControl: "no-store"])
        }
        guard let buffer = try? await request.body.collect(upTo: 4096),
              let input = try? JSONDecoder().decode(Login.self, from: Data(buffer.readableBytesView)),
              !input.password.isEmpty else { return denied }
        let email = input.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard await auth.throttle.admit(email) else {
            return Response(status: .tooManyRequests, headers: [.cacheControl: "no-store", .retryAfter: "60"])
        }
        do {
            let account = try await auth.credentials.credential(email: email)
            guard await verifies(input.password, hash: account?.hash), let account else { return denied }
            if changing {
                guard let expiry = account.temporaryExpiresAt, expiry > .now else { return denied }
                guard let password = input.newPassword, password.count >= 15, password != input.password else {
                    return Response(status: .badRequest, headers: [.cacheControl: "no-store"])
                }
                guard let store = auth.credentials as? any TemporaryPasswordStore,
                      let hash = await passwordHash(password) else { return unavailable }
                guard try await store.replaceTemporary(account, newHash: hash) else { return denied }
                return Response(status: .noContent, headers: [.cacheControl: "no-store"])
            }
            if let expiry = account.temporaryExpiresAt {
                guard expiry > .now else { return denied }
                return Response(status: .forbidden,
                                headers: [.cacheControl: "no-store", .contentType: "application/json"],
                                body: .init(byteBuffer: .init(string: #"{"mustChangePassword":true}"#)))
            }
            let session = BrowserSession()
            guard try await auth.sessions.insert(digest: session.tokenDigest, verified: account,
                                                 expiresAt: session.expiresAt) else { return denied }
            return session.response
        } catch { return unavailable }
    }
    router.post("v1/auth/login") { request, _ in
        await authenticate(request, changing: false)
    }
    router.post("v1/auth/change-password") { request, _ in
        await authenticate(request, changing: true)
    }
    router.post("v1/auth/logout") { request, _ -> Response in
        guard let auth else { return unavailable }
        guard auth.permits(request.headers) else {
            return Response(status: .forbidden, headers: [.cacheControl: "no-store"])
        }
        if let token = sessionCookie(request.headers) {
            do { try await auth.sessions.revoke(digest: digest(token)) }
            catch { return unavailable }
        }
        return Response(status: .noContent, headers: [
            .cacheControl: "no-store", .setCookie: "\(cookieName)=; \(attributes); Max-Age=0"
        ])
    }
}
func sessionCookie(_ headers: HTTPFields, name: String = cookieName) -> String? {
    let prefix = name + "="
    let fields = headers[values: .cookie].flatMap { $0.split(separator: ";") }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.hasPrefix(prefix) }
    guard fields.count == 1 else { return nil }
    let token = String(fields[0].dropFirst(prefix.count))
    guard token.utf8.count == 43, Data(base64Encoded: token + "=")?.count == 32 else { return nil }
    return token
}