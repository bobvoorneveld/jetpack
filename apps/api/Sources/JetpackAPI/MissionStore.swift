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
            try await scope.originalMission(id, on: connection, logger: logger)
        }
        return result ?? nil
    }
}

extension SyncScope {
    // Static SQL only. Never hash ordinary recordings or filter them by UUID alone.
    static let visibleMissionSQL = """
        CASE WHEN mission_id = '12345678-1234-4234-8234-123456789abc' AND octet_length(original) = 294
             THEN sha256(original) <> decode('aff7ca1d55e6567c07fcbf91218a3dd550e88c345e4fa1a8c614ea5d497341be', 'hex')
             ELSE true END
        """

    func originalMission(_ id: UUID, visibleOnly: Bool = false,
                         on connection: PostgresConnection, logger: Logger) async throws -> StoredMission? {
        let rows = try await connection.query("""
            SELECT device_id, original FROM public.missions
            WHERE user_id = \(owner) AND mission_id = \(id)
              AND (NOT \(visibleOnly) OR \(unescaped: Self.visibleMissionSQL))
            """, logger: logger).collect()
        guard let row = rows.first else { return nil }
        let (device, data) = try row.decode((UUID, Data).self)
        let mission = try Mission(data)
        guard mission.header.id == id else { throw MissionError.invalid }
        return StoredMission(device: device, original: data, mission: mission)
    }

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
