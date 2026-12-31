import Foundation
import Hummingbird
import PostgresNIO

func makeApplication(
    port: Int = 18080,
    database: PostgresClient? = nil,
    auth: EmailAuth? = nil,
    lookup: UserBearerLookup? = nil
) -> some ApplicationProtocol {
    let router = Router()
    registerMissionUploads(on: router, database: database)
    registerDiscoveries(on: router, database: database)
    registerMissionReads(on: router, database: database, auth: lookup == nil ? nil : auth)
    registerPairing(on: router, database: database, auth: lookup == nil ? nil : auth)
    registerEmailAuth(on: router, auth: lookup == nil ? nil : auth)
    registerPasskeys(on: router, database: database, auth: lookup == nil ? nil : auth)
    router.get("health") { _, _ in
        ["status": "ok"]
    }
    router.get("v1/me") { request, context in
        let authorization = request.headers[.authorization]
        let token = authorization == nil && auth != nil ? sessionCookie(request.headers) : bearerToken(authorization)
        guard let token, let lookup,
              let access = await lookup(token),
              access.kind == .user, !access.revoked, access.expiresAt > .now else {
            return Response(status: .unauthorized, headers: [.cacheControl: "no-store"])
        }
        var response = try context.responseEncoder.encode(["id": access.id], from: request, context: context)
        response.headers[.cacheControl] = "no-store"
        return response
    }
    var app = Application(
        router: router,
        configuration: .init(address: .hostname("127.0.0.1", port: port))
    )
    if let database { app.addServices(database) }
    return app
}

@main
struct Server {
    private struct InvalidPort: Error {}
    private static func allowed(_ origin: String) -> Bool {
        if origin == "https://staging.jetpack.bobvoorneveld.nl" { return true }
        guard let match = origin.wholeMatch(of: /https:\/\/(?:localhost|127\.0\.0\.1)(?::([1-9][0-9]{0,4}))?/) else {
            return false
        }
        return match.1.map { UInt16($0) != nil } ?? true
    }

    static func main() async throws {
        let database = identityDatabase()
        let env = ProcessInfo.processInfo.environment
        let auth: EmailAuth?
        if let database, env["JETPACK_EMAIL_AUTH"] == "1",
           let origin = env["JETPACK_AUTH_ORIGIN"], allowed(origin) {
            let store = PostgresEmailStore(database: database)
            auth = EmailAuth(origin: origin, credentials: store, sessions: store)
        } else {
            auth = nil
        }
        let port = Int(env["JETPACK_TEST_PORT"] ?? "18080")
        guard let port, (1024...65535).contains(port) else { throw InvalidPort() }
        let app = makeApplication(port: port, database: database, auth: auth) { token in
            await database?.access(for: token)
        }
        try await app.runService()
    }
}