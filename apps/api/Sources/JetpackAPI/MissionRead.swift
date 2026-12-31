import Foundation
import Hummingbird
import PostgresNIO

func registerMissionReads(on router: Router<BasicRequestContext>, database: PostgresClient?, auth: EmailAuth?) {
    @Sendable func read(_ request: Request, _ context: BasicRequestContext, id: UUID?) async -> Response {
        guard let database, let auth else { return P4.failure }
        guard let user = browserAccount(request, auth: auth) else { return P4.unauthorized }
        do {
            let response = try await database.withSyncAccess(
                token: user.token, expectedOwner: user.account, operation: .readTracks, logger: context.logger
            ) { scope, connection -> Response in
                if let id {
                    guard let stored = try await scope.originalMission(id, visibleOnly: true, on: connection, logger: context.logger) else {
                        return P4.missing
                    }
                    let track = MissionTrack(accountId: scope.owner, id: id, segments: stored.mission.segments)
                    return try context.responseEncoder.encode(track, from: request, context: context)
                }
                let rows = try await connection.query("""
                    SELECT mission_id, start_utc_ms, duration_ms, fix_count FROM public.missions
                    WHERE user_id = \(scope.owner) AND \(unescaped: SyncScope.visibleMissionSQL)
                    ORDER BY start_utc_ms DESC, mission_id
                    """, logger: context.logger).collect()
                let missions = try rows.map { row -> [String: Any] in
                    let (id, start, duration, count) = try row.decode((UUID, Int64, Int64, Int32).self)
                    return ["id": id.uuidString, "startUtcMs": start, "durationMs": duration, "fixCount": count]
                }
                return P4.json(["accountId": scope.owner.uuidString, "missions": missions])
            }
            guard var response else { return P4.unauthorized }
            response.headers[.cacheControl] = "no-store"
            return response
        } catch { return P4.failure }
    }

    router.get("v1/missions") { request, context -> Response in
        guard request.uri.string == "/v1/missions" else { return P4.missing }
        return await read(request, context, id: nil)
    }
    router.get("v1/missions/:id") { request, context -> Response in
        guard let raw = context.parameters.get("id"), let id = UUID(uuidString: raw),
              request.uri.string == "/v1/missions/" + raw else { return P4.missing }
        return await read(request, context, id: id)
    }
}

private struct MissionTrack: Encodable {
    let accountId: UUID
    let id: UUID
    let segments: [[[Double]]]
}

private extension Mission {
    var segments: [[[Double]]] {
        var result: [[[Double]]] = []
        var previous: Int?
        // Decoder order includes tied timestamps. A new block alone is not a pause.
        for fix in fixes {
            if fix.segment != previous {
                result.append([])
                previous = fix.segment
            }
            result[result.count - 1].append([Double(fix.longitudeE7) / 10_000_000,
                                             Double(fix.latitudeE7) / 10_000_000])
        }
        return result
    }
}
