import Foundation
import Hummingbird
import PostgresNIO

enum SyncOperation: Sendable {
    case identifyRecorder
    case uploadMission(device: UUID)
    case syncDiscoveries
    case readTracks, deleteMission, manageAccount

    func allows(sessionDevice: UUID?) -> Bool {
        switch self {
        case .identifyRecorder: sessionDevice != nil
        case .uploadMission(let device): sessionDevice == device
        case .syncDiscoveries: true
        case .readTracks, .deleteMission, .manageAccount: sessionDevice == nil
        }
    }
}

private struct SyncAccessLost: Error {}

struct SyncScope: Sendable, Equatable {
    let owner: UUID
    let device: UUID?

    private init(owner: UUID, device: UUID?) {
        self.owner = owner
        self.device = device
    }

    // Materialize the row locks before checking the clock: a writer may have
    // held the session or enrollment until after the session deadline.
    fileprivate static func locked(_ hash: Data, on connection: PostgresConnection,
                                   logger: Logger) async throws -> SyncScope? {
        let rows = try await connection.query("""
            WITH locked AS MATERIALIZED (
                SELECT s.user_id, s.device_id, s.expires_at FROM public.sessions s
                WHERE s.token_digest = \(hash) AND s.revoked_at IS NULL
                  AND (s.device_id IS NULL OR EXISTS (
                      SELECT 1 FROM public.devices d
                      WHERE d.id = s.device_id AND d.user_id = s.user_id
                        AND d.revoked_at IS NULL AND d.fingerprint IS NOT NULL
                      FOR SHARE OF d
                  ))
                FOR SHARE OF s
            )
            SELECT user_id, device_id FROM locked WHERE expires_at > clock_timestamp()
            """, logger: logger).collect()
        guard let row = rows.first else { return nil }
        let (owner, device) = try row.decode((UUID, UUID?).self)
        return SyncScope(owner: owner, device: device)
    }
}

extension PostgresClient {
    /// A target owner can only narrow access. Use the supplied scope and connection
    /// for all storage inside body; never treat the result as a reusable grant.
    func withSyncAccess<Result: Sendable>(
        token: String?, expectedOwner: UUID?, operation: SyncOperation, logger: Logger,
        _ body: (SyncScope, PostgresConnection) async throws -> Result
    ) async throws -> Result? {
        guard let token, !token.isEmpty else { return nil }
        let hash = digest(token)
        do {
            return try await withTransaction(logger: logger) { connection -> Result? in
                _ = try await connection.query("SET LOCAL statement_timeout = '2s'", logger: logger).collect()
                guard let scope = try await SyncScope.locked(hash, on: connection, logger: logger),
                      expectedOwner == nil || expectedOwner == scope.owner,
                      operation.allows(sessionDevice: scope.device) else { return nil }
                let result = try await body(scope, connection)
                // Returning nil here would commit a write made after expiry.
                guard try await SyncScope.locked(hash, on: connection, logger: logger) == scope else {
                    throw SyncAccessLost()
                }
                return result
            }
        } catch let error as PostgresTransactionError where error.closureError is SyncAccessLost && error.rollbackError == nil {
            return nil
        }
    }
}
