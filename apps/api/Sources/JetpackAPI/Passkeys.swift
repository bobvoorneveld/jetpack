import Crypto
import Foundation
import Hummingbird
import PostgresNIO
#if os(Linux)
import Glibc
#else
import Darwin
#endif

private func encodeURL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "=", with: "")
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
}

private func nonce() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { encodeURL(Data($0)) }
}

struct Ceremony: Sendable {
    let challenge = nonce()
    let expires = ContinuousClock.now + .seconds(120)
    let binding: Data
    let owner: UUID?
}

// One API process. A restart invalidates pending ceremonies.
actor Pending {
    private var entries: [String: Ceremony] = [:]
    func take(_ id: String, binding: Data, registering: Bool,
              now: ContinuousClock.Instant = .now) -> Ceremony? {
        guard let value = entries[id], value.expires > now, value.binding == binding,
              registering == (value.owner != nil) else { return nil }
        return entries.removeValue(forKey: id)
    }

    func save(_ value: Ceremony) -> String? {
        entries = entries.filter { $0.value.expires > .now }
        // Reserve enrollment capacity: anonymous options cannot crowd it out.
        let registering = value.owner != nil
        let count = entries.values.filter { ($0.owner != nil) == registering }.count
        guard count < (registering ? 64 : 448) else { return nil }
        let id = nonce()
        entries[id] = value
        return id
    }
}

private struct Verified: Decodable, Sendable {
    let publicKey: Data?
    let count: Int64
}

// Off the cooperative executor. Only bounded JSON crosses stdin/stdout, never PG secrets.
private let verifier = DispatchQueue(label: "jetpack.webauthn")
private let verifierSlot = DispatchSemaphore(value: 1)
private enum VerifierError: Error { case busy }
private func verify(_ input: Data, python: String) async throws -> Verified? {
    // Never queue continuations or subprocesses behind an occupied worker.
    guard verifierSlot.wait(timeout: .now()) == .success else { throw VerifierError.busy }
    defer { verifierSlot.signal() }
    return try await withCheckedThrowingContinuation { continuation in
        verifier.async {
            do {
                let worker = Process(), stdin = Pipe(), stdout = Pipe()
                worker.executableURL = URL(fileURLWithPath: python)
                // Bundle.module traps when the bundle itself is missing. Resolve
                // only the deployed sibling, never SwiftPM's build-tree fallback.
                #if os(macOS)
                let resources = "JetpackAPI_JetpackAPI.bundle"
                #else
                let resources = "JetpackAPI_JetpackAPI.resources"
                #endif
                let location = Bundle.main.bundleURL.appendingPathComponent(resources)
                guard let script = Bundle(url: location)?.url(forResource: "verify", withExtension: "py"),
                      FileManager.default.isReadableFile(atPath: script.path) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                worker.arguments = ["-I", script.path]
                worker.environment = [:]
                worker.standardInput = stdin
                worker.standardOutput = stdout
                worker.standardError = FileHandle.nullDevice
                try worker.run()
                // Independent of Python startup/imports and its four-second alarm.
                let deadline = DispatchSource.makeTimerSource(queue: .global())
                deadline.setEventHandler {
                    if worker.isRunning { _ = kill(worker.processIdentifier, SIGKILL) }
                }
                deadline.schedule(deadline: .now() + .seconds(5))
                deadline.resume()
                defer {
                    deadline.cancel()
                    try? stdin.fileHandleForWriting.close()
                    worker.waitUntilExit()
                }
                try stdin.fileHandleForWriting.write(contentsOf: input)
                try stdin.fileHandleForWriting.close()
                let result = try stdout.fileHandleForReading.readToEnd() ?? Data()
                worker.waitUntilExit()
                if worker.terminationStatus == 2 { return continuation.resume(returning: nil) }
                continuation.resume(returning: try JSONDecoder().decode(Verified.self, from: result))
            } catch { continuation.resume(throwing: error) }
        }
    }
}

// Independent global rolling-window budget; never keyed by an attacker-controlled identifier.
private actor PasskeyOptionsThrottle {
    private var attempts: [ContinuousClock.Instant] = []
    func admit() -> Bool {
        let now = ContinuousClock.now
        attempts.removeAll { $0 + .seconds(60) <= now }
        guard attempts.count < 30 else { return false }
        attempts.append(now)
        return true
    }
}

private struct Password: Decodable { let password: String }
private let forbidden = Response(status: .forbidden, headers: [.cacheControl: "no-store"])
private let limited = Response(status: .tooManyRequests, headers: [.cacheControl: "no-store"])

func registerPasskeys(on router: Router<BasicRequestContext>, database: PostgresClient?, auth: EmailAuth?) {
    let pending = Pending()
    let optionsThrottle = PasskeyOptionsThrottle()
    let python = ProcessInfo.processInfo.environment["JETPACK_WEBAUTHN_PYTHON"]
    // Email auth also permits an IP loopback origin, but WebAuthn requires a DNS RP.
    let rp = auth.flatMap { URL(string: $0.origin)?.host }.flatMap { host in
        host == "localhost" || host == "staging.jetpack.bobvoorneveld.nl" ? host : nil
    }
    router.post("v1/auth/passkey/register/options") { request, _ -> Response in
        guard let database, let auth, let rp, python?.hasPrefix("/") == true else { return unavailable }
        guard auth.permits(request.headers) else { return forbidden }
        guard request.headers[.authorization] == nil, let cookie = sessionCookie(request.headers),
              let body = try? await request.body.collect(upTo: 4096),
              let input = try? JSONDecoder().decode(Password.self, from: Data(body.readableBytesView)),
              !input.password.isEmpty else { return denied }
        let binding = digest(cookie)
        do {
            let rows = try await PostgresEmailStore(database: database).execute("""
                SELECT e.user_id, e.email, e.password_hash FROM public.sessions s
                JOIN public.email_credentials e ON e.user_id=s.user_id
                WHERE s.token_digest=\(binding) AND s.revoked_at IS NULL AND s.device_id IS NULL
                  AND s.expires_at>now() AND NOT e.must_change_password
                """)
            guard let row = rows.first else { return denied }
            let (user, email, hash) = try row.decode((UUID, String, String).self)
            guard await auth.throttle.admit(email) else { return limited }
            guard await verifies(input.password, hash: hash) else { return denied }
            let ceremony = Ceremony(binding: binding, owner: user)
            guard let id = await pending.save(ceremony) else { return limited }
            let options: [String: Any] = [
                "rp": ["id": rp, "name": "Jetpack"],
                "user": ["id": encodeURL(Data(user.uuidString.utf8)), "name": email, "displayName": email],
                "challenge": ceremony.challenge, "timeout": 120000, "attestation": "none",
                "pubKeyCredParams": [["type": "public-key", "alg": -7]],
                "authenticatorSelection": ["residentKey": "required", "requireResidentKey": true,
                                            "userVerification": "required"]
            ]
            let data = try JSONSerialization.data(withJSONObject: ["options": options, "challengeId": id])
            return Response(status: .ok, headers: [.cacheControl: "no-store", .contentType: "application/json"],
                            body: .init(byteBuffer: .init(bytes: data)))
        } catch { return unavailable }
    }
    router.post("v1/auth/passkey/register/verify") { request, _ -> Response in
        guard let database, let auth, let rp, let python, python.hasPrefix("/") else { return unavailable }
        guard auth.permits(request.headers) else { return forbidden }
        guard request.headers[.authorization] == nil, let cookie = sessionCookie(request.headers),
              let body = try? await request.body.collect(upTo: 32768),
              let input = try? JSONSerialization.jsonObject(with: Data(body.readableBytesView)) as? [String: Any],
              let id = input["challengeId"] as? String,
              let ceremony = await pending.take(id, binding: digest(cookie), registering: true),
              let owner = ceremony.owner, let credential = input["credential"] as? [String: Any],
              let key = credential["id"] as? String, key.utf8.count <= 1366 else { return denied }
        do {
            let data = try JSONSerialization.data(withJSONObject: ["origin": auth.origin, "rp": rp,
                "challenge": ceremony.challenge, "credential": credential])
            guard let checked = try await verify(data, python: python), let publicKey = checked.publicKey,
                  ceremony.expires > .now else { return denied }
            // Lock credentials before sessions, matching password recovery's order.
            // Separate lock stages avoid holding a session while waiting on a reset;
            // each locking read rechecks eligibility after a conflicting writer commits.
            let rows = try await PostgresEmailStore(database: database).execute("""
                WITH eligible AS MATERIALIZED (
                    SELECT user_id FROM public.email_credentials
                    WHERE user_id=\(owner) AND NOT must_change_password
                    FOR SHARE
                )
                INSERT INTO public.passkeys (credential_id, user_id, public_key, sign_count)
                SELECT \(key), s.user_id, \(publicKey), \(checked.count) FROM public.sessions s
                JOIN eligible e ON e.user_id=s.user_id
                WHERE s.user_id=\(owner) AND s.token_digest=\(ceremony.binding) AND s.device_id IS NULL
                  AND s.revoked_at IS NULL AND s.expires_at>now()
                FOR SHARE OF s
                ON CONFLICT DO NOTHING RETURNING user_id
                """)
            guard rows.count == 1 else { return denied }
            return Response(status: .noContent, headers: [.cacheControl: "no-store"])
        } catch VerifierError.busy { return limited }
        catch { return unavailable }
    }
    let browserCookie = "__Host-jetpack-challenge"
    router.post("v1/auth/passkey/login/options") { request, _ -> Response in
        guard database != nil, let auth, let rp, python?.hasPrefix("/") == true else { return unavailable }
        guard auth.permits(request.headers) else { return forbidden }
        guard let body = try? await request.body.collect(upTo: 4096),
              let input = try? JSONSerialization.jsonObject(with: Data(body.readableBytesView)) as? [String: Any],
              input.isEmpty else { return denied }
        guard await optionsThrottle.admit() else { return limited }
        let browser = BrowserSession().token
        let ceremony = Ceremony(binding: digest(browser), owner: nil)
        guard let id = await pending.save(ceremony) else { return limited }
        let options: [String: Any] = ["rpId": rp, "challenge": ceremony.challenge,
                                      "userVerification": "required", "timeout": 120000]
        let data = try JSONSerialization.data(withJSONObject: ["options": options, "challengeId": id])
        return Response(status: .ok, headers: [
            .cacheControl: "no-store", .contentType: "application/json",
            .setCookie: "\(browserCookie)=\(browser); Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=120"
        ], body: .init(byteBuffer: .init(bytes: data)))
    }
    router.post("v1/auth/passkey/login/verify") { request, _ -> Response in
        guard let database, let auth, let rp, let python, python.hasPrefix("/") else { return unavailable }
        guard auth.permits(request.headers) else { return forbidden }
        guard let cookie = sessionCookie(request.headers, name: browserCookie),
              let body = try? await request.body.collect(upTo: 32768),
              let input = try? JSONSerialization.jsonObject(with: Data(body.readableBytesView)) as? [String: Any],
              let id = input["challengeId"] as? String,
              let ceremony = await pending.take(id, binding: digest(cookie), registering: false),
              let credential = input["credential"] as? [String: Any],
              let key = credential["id"] as? String, key.utf8.count <= 1366 else { return denied }
        let store = PostgresEmailStore(database: database)
        do {
            let records = try await store.execute("""
                SELECT user_id, public_key, sign_count FROM public.passkeys WHERE credential_id=\(key)
                """)
            guard let record = records.first else { return denied }
            let (owner, publicKey, count) = try record.decode((UUID, Data, Int64).self)
            let data = try JSONSerialization.data(withJSONObject: ["origin": auth.origin, "rp": rp,
                "challenge": ceremony.challenge, "credential": credential, "count": count,
                "publicKey": publicKey.base64EncodedString(), "handle": encodeURL(Data(owner.uuidString.utf8))])
            guard let checked = try await verify(data, python: python), ceremony.expires > .now else { return denied }
            let session = BrowserSession()
            // Commit the counter and session together; a stale verification must not win a race.
            let rows = try await store.execute("""
                WITH eligible AS (
                    SELECT user_id FROM public.email_credentials
                    WHERE user_id=\(owner) AND NOT must_change_password
                    FOR SHARE
                ), accepted AS (
                    UPDATE public.passkeys p SET sign_count=\(checked.count)
                    FROM eligible e WHERE p.user_id=e.user_id
                      AND p.credential_id=\(key) AND p.public_key=\(publicKey)
                      AND p.sign_count=\(count) RETURNING p.user_id
                )
                INSERT INTO public.sessions(token_digest, user_id, expires_at)
                SELECT \(session.tokenDigest), user_id, \(session.expiresAt) FROM accepted RETURNING user_id
                """)
            guard rows.count == 1 else { return denied }
            return session.response
        } catch VerifierError.busy { return limited }
        catch { return unavailable }
    }
}
