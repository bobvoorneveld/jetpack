import Foundation
import Hummingbird
import PostgresNIO

struct StoredMission: Sendable {
    let device: UUID
    let original: Data
    let mission: Mission
}

extension PostgresClient {
    /// nil: denied, false: not inserted (no read or update of a conflicting row).
    /// A positive result is not an upload acknowledgement protocol.
    func saveMission(_ data: Data, token: String?, device: UUID, logger: Logger) async throws -> Bool? {
        let mission = try Mission(data)
        return try await withSyncAccess(token: token, expectedOwner: nil, operation: .uploadMission(device: device),
                                        logger: logger) { scope, connection in
            try await scope.insertMission(mission, data, on: connection, logger: logger)
        }
    }

    func history(_ id: UUID, token: String?, owner: UUID, logger: Logger) async throws -> StoredMission? {
        let result = try await withSyncAccess(token: token, expectedOwner: owner, operation: .readTracks,
                                              logger: logger) { scope, connection -> StoredMission? in
            let rows = try await connection.query("""
                SELECT device_id, original FROM public.missions
                WHERE user_id = \(scope.owner) AND mission_id = \(id)
                """, logger: logger).collect()
            guard let row = rows.first else { return nil }
            let (device, data) = try row.decode((UUID, Data).self)
            let mission = try Mission(data)
            guard mission.header.id == id else { throw MissionError.invalid }
            return StoredMission(device: device, original: data, mission: mission)
        }
        return result ?? nil
    }
}

extension SyncScope {
    func insertMission(_ mission: Mission, _ data: Data, on connection: PostgresConnection,
                       logger: Logger) async throws -> Bool {
        guard let stop = mission.events.last else { throw MissionError.invalid }
        guard let source = device else { throw MissionError.invalid }
        let rows = try await connection.query("""
            INSERT INTO public.missions(user_id, mission_id, device_id, format_major, format_minor,
                                        start_utc_ms, duration_ms, fix_count, original)
            VALUES (\(owner), \(mission.header.id), \(source), 1, 0,
                    \(mission.header.startUTC), \(Int64(stop.elapsed)), \(Int32(mission.fixes.count)), \(data))
            ON CONFLICT (user_id, mission_id) DO NOTHING
            RETURNING mission_id
            """, logger: logger).collect()
        return rows.count == 1
    }
}
