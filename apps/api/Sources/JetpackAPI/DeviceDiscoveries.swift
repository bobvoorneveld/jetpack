import Foundation
import Hummingbird
import PostgresNIO

func registerDiscoveries(on router: Router<BasicRequestContext>, database: PostgresClient?) {
    router.get("v1/device/discoveries") { request, context -> Response in
        guard request.uri.string == "/v1/device/discoveries" else { return P4.missing }
        let fields = request.headers
        guard fields[.cookie] == nil, fields[.origin] == nil,
              fields[.init("Sec-Fetch-Site")!] == nil, fields[.init("X-Jetpack-CSRF")!] == nil,
              fields[.init("X-Jetpack-Account")!] == nil,
              let token = bearerToken(fields[.authorization]),
              token.wholeMatch(of: /[A-Za-z0-9+\/]{43}/) != nil else { return P4.unauthorized }
        guard let database else { return P4.failure }
        do {
            return try await database.withSyncAccess(
                token: token, expectedOwner: nil, operation: .syncDiscoveries, logger: context.logger
            ) { scope, connection -> Response in
                guard scope.device != nil else { return P4.unauthorized }
                // One statement snapshot: generation and coverage must see the same commits.
                let rows = try await connection.query("""
                    SELECT mission_id, original FROM public.missions
                    WHERE user_id = \(scope.owner) AND \(unescaped: SyncScope.visibleMissionSQL)
                    """, logger: context.logger)
                var snapshot = DiscoverySnapshot()
                for try await row in rows {
                    let (id, data) = try row.decode((UUID, Data).self)
                    let mission = try Mission(data)
                    guard mission.header.id == id else { throw MissionError.invalid }
                    do {
                        try snapshot.replay(mission.fixes)
                    } catch is DiscoverySnapshot.Overflow {
                        return Response(status: .unprocessableContent, headers: [.cacheControl: "no-store"])
                    }
                }
                let bytes = try snapshot.encoded()
                return Response(status: .ok, headers: [.cacheControl: "no-store", .contentType: "application/octet-stream"],
                                body: .init(byteBuffer: ByteBuffer(bytes: bytes)))
            } ?? P4.unauthorized
        } catch { return P4.failure }
    }
}
