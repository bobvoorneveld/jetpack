import Foundation
import Hummingbird
import PostgresNIO

func browserAccount(_ request: Request, auth: EmailAuth) -> (account: UUID, token: String)? {
    let fields = request.headers
    let site = fields[values: .init("Sec-Fetch-Site")!]
    let origin = fields[values: .origin]
    guard site.isEmpty || site == ["same-origin"],
          origin == [auth.origin] || (request.method == .get && origin.isEmpty),
          fields[values: .init("X-Jetpack-CSRF")!] == ["1"], fields[.authorization] == nil,
          let token = sessionCookie(fields),
          let account = fields[.init("X-Jetpack-Account")!].flatMap(UUID.init(uuidString:)) else { return nil }
    return (account, token)
}

enum P4 {
    static func json(_ object: Any, _ status: HTTPResponse.Status = .ok) -> Response {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return unavailable }
        return Response(status: status, headers: [.cacheControl: "no-store", .contentType: "application/json"],
                        body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }

    static let empty = Response(status: .noContent, headers: [.cacheControl: "no-store"])
    static let missing = json(["error": "unavailable"], .notFound)
    static let conflict = json(["error": "invalid_transition"], .conflict)
    static let closed = json(["error": "closed"], .gone)
    static let invalid = json(["error": "invalid_request"], .badRequest)
    static let unauthorized = json(["error": "unauthorized"], .unauthorized)
    static let failure = json(["error": "unavailable"], .serviceUnavailable)

    static func throttled(_ seconds: Int) -> Response {
        var response = json(["error": "throttled"], .tooManyRequests)
        response.headers[.retryAfter] = String(max(1, seconds))
        return response
    }

    static func source(_ fields: HTTPFields) -> Data? {
        let values = fields[values: .init("X-Real-IP")!]
        guard values.count == 1, let ip = values.first, !ip.utf8.contains(0) else { return nil }
        var address = in6_addr()
        if inet_pton(AF_INET6, ip, &address) == 1 { return withUnsafeBytes(of: address) { Data($0) } }
        var v4 = in_addr()
        guard inet_pton(AF_INET, ip, &v4) == 1 else { return nil }
        return Data(repeating: 0, count: 10) + Data([255, 255]) + withUnsafeBytes(of: v4) { Data($0) }
    }
}

enum PairingAction: Sendable {
    case token, challenge, cancel, revoke, inventory, invalidDevice, status, create, lookup, approve, confirm, pair

    var keys: Set<String> {
        switch self {
        case .token: ["nonce", "signature"]
        case .challenge: ["fingerprint"]
        case .create: ["publicKey", "name", "model"]
        case .lookup: ["code"]
        case .approve: ["id", "fingerprint"]
        case .confirm: ["id", "signature"]
        case .pair, .status, .cancel: ["id"]
        default: []
        }
    }

    func parse(_ request: Request) async -> [String: String]? {
        guard let buffer = try? await request.body.collect(upTo: 4096) else { return nil }
        if keys.isEmpty { return buffer.readableBytes == 0 ? [:] : nil }
        let data = Data(buffer.readableBytesView)
        guard request.headers[.contentType]?.lowercased().wholeMatch(of: /application\/json(?:; *charset=utf-8)?/) != nil,
              !data.contains(0), String(data: data, encoding: .utf8) != nil,
              let fields = try? JSONDecoder().decode([String: String].self, from: data),
              Set(fields.keys) == keys else { return nil }
        // All values are strings. Count separators outside strings before trusting
        // the decoder's deduplicated keys, and reject Foundation's trailing comma.
        var quoted = false, escaped = false, count = 0, comma = false
        for byte in data {
            if escaped { escaped = false; continue }
            if quoted && byte == 92 { escaped = true; continue }
            if byte == 34 { quoted.toggle(); comma = false }
            if !quoted {
                if byte == 58 { count += 1 }
                if byte == 44 { comma = true }
                if byte == 125 && comma { return nil }
            }
        }
        return count == keys.count ? fields : nil
    }
}

private struct SessionExpired: Error {}

// Only race the pool/BEGIN wait. Once admitted, the transaction alone decides
// the result. If the timeout wins, the closure cannot execute a single write.
private actor Admission {
    private var waiting = true

    func claim() -> Bool {
        guard waiting else { return false }
        waiting = false
        return true
    }
}

func registerPairing(on router: Router<BasicRequestContext>, database: PostgresClient?, auth: EmailAuth?) {
    @Sendable func handle(_ action: PairingAction, _ request: Request, context: BasicRequestContext) async -> Response {
        guard let database, let auth else { return P4.failure }
        let fields = request.headers
        guard let source = P4.source(fields) else { return P4.invalid }
        let site = fields[values: .init("Sec-Fetch-Site")!]
        let origin = fields[values: .origin]
        let user: (UUID, Data)?
        let device = fields[.authorization]
        let alone = fields[.cookie] == nil && fields[.init("X-Jetpack-Account")!] == nil
            && fields[.init("X-Jetpack-CSRF")!] == nil
        let input = await action.parse(request)
        if action == .challenge || action == .token {
            guard alone, device == nil, site.isEmpty, origin.isEmpty else { return P4.unauthorized }
            user = nil
        } else if action == .invalidDevice {
            guard fields[.authorization] == nil, fields[.cookie] == nil, origin.isEmpty,
                  fields[.init("X-Jetpack-Account")!] == nil, fields[.init("X-Jetpack-CSRF")!] == nil,
                  input != nil else { return P4.invalid }
            user = nil
        } else if device != nil || action == .confirm || action == .create {
            user = nil
        } else {
            guard let (account, token) = browserAccount(request, auth: auth) else { return P4.unauthorized }
            user = (account, digest(token))
        }
        do {
            let admission = Admission()
            return try await withThrowingTaskGroup(of: Response?.self) { tasks in
                tasks.addTask {
                    try await database.withTransaction(logger: context.logger) { connection in
                        guard await admission.claim() else { throw CancellationError() }
                        let tx = PairingTransaction(connection: connection, logger: context.logger, source: source)
                        try await tx.begin()
                        if action == .invalidDevice { return try await tx.invalidDevice() }
                        if let (account, hash) = user {
                            guard try await tx.authorized(account, hash) else { return P4.unauthorized }
                        } else if device != nil {
                            guard alone, [.status, .cancel, .confirm].contains(action) else { return try await tx.invalidDevice() }
                        } else if ![.create, .challenge, .token].contains(action) || !alone { return P4.unauthorized }
                        guard let input else { return P4.invalid }
                        let response: Response
                        if action == .revoke, let account = user?.0 {
                            guard let id = context.parameters.get("id").flatMap(UUID.init(uuidString:)) else {
                                return P4.invalid
                            }
                            response = try await tx.revoke(id, account)
                        } else {
                            response = try await tx.perform(action, input, account: user?.0, device: device, origin: auth.origin)
                        }
                        // FOR SHARE blocks revocation, not the passage of time. A
                        // normal return here would commit even a denied mutation.
                        if let (account, hash) = user, try await !tx.authorized(account, hash) {
                            throw SessionExpired()
                        }
                        return response
                    }
                }
                tasks.addTask {
                    try await Task.sleep(for: .seconds(4))
                    guard await admission.claim() else { return nil }
                    throw CancellationError()
                }
                defer { tasks.cancelAll() }
                for try await result in tasks {
                    if let result { return result }
                }
                return P4.failure
            }
        } catch let error as PostgresTransactionError where error.closureError is SessionExpired && error.rollbackError == nil {
            return P4.unauthorized
        } catch let error as PostgresTransactionError where error.commitError != nil {
            // A deferred constraint can explicitly reject COMMIT. A disconnect,
            // timeout without acknowledgement or fatal error is not that proof.
            if let postgres = error.commitError as? PSQLError, postgres.serverInfo?[.severity] == "ERROR" {
                return P4.failure
            }
            return P4.json(["error": "outcome_unknown"], .gatewayTimeout)
        } catch { return P4.failure }
    }
    router.post("v1/devices/token") { request, context in await handle(.token, request, context: context) }
    router.post("v1/devices/challenge") { request, context in await handle(.challenge, request, context: context) }
    router.delete("v1/devices/:id") { request, context in await handle(.revoke, request, context: context) }
    router.get("v1/devices") { request, context in await handle(.inventory, request, context: context) }
    router.post("internal/pairing/invalid") { request, context in await handle(.invalidDevice, request, context: context) }
    router.post("v1/pairings") { request, context in await handle(.create, request, context: context) }
    router.post("v1/pairings/lookup") { request, context in await handle(.lookup, request, context: context) }
    router.post("v1/pairings/approve") { request, context in await handle(.approve, request, context: context) }
    router.post("v1/pairings/confirm") { request, context in await handle(.confirm, request, context: context) }
    router.post("v1/devices/pair") { request, context in await handle(.pair, request, context: context) }
    router.post("v1/pairings/cancel") { request, context in await handle(.cancel, request, context: context) }
    router.post("v1/pairings/status") { request, context in await handle(.status, request, context: context) }
}
