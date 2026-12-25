import Foundation
import PostgresNIO

struct PostgresEmailStore: TemporaryPasswordStore, SessionWriter {
    let database: PostgresClient

    // Cancel a stalled pool lease; consume the stream before acknowledging a write.
    func execute(_ query: PostgresQuery) async throws -> [PostgresRow] {
        try await withThrowingTaskGroup(of: [PostgresRow].self) { group in
            group.addTask {
                var result: [PostgresRow] = []
                for try await row in try await database.query(query) { result.append(row) }
                return result
            }
            group.addTask {
                try await Task.sleep(for: .seconds(2))
                throw CancellationError()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    func credential(email: String) async throws -> EmailCredential? {
        let rows = try await execute("""
            SELECT user_id, password_hash, temporary_expires_at FROM public.email_credentials
            WHERE email = \(email) AND (NOT must_change_password OR temporary_expires_at > now())
            """)
        guard let row = rows.first else { return nil }
        let (id, hash, expiry) = try row.decode((UUID, String, Date?).self)
        return EmailCredential(userID: id, hash: hash, temporaryExpiresAt: expiry)
    }

    func replaceTemporary(_ account: EmailCredential, newHash: String) async throws -> Bool {
        // A single statement makes revocation contingent on winning the credential race.
        let rows = try await execute("""
            WITH changed AS (
                UPDATE public.email_credentials
                SET password_hash = \(newHash), must_change_password = false, temporary_expires_at = NULL
                WHERE user_id = \(account.userID) AND password_hash = \(account.hash)
                    AND must_change_password AND temporary_expires_at > clock_timestamp()
                RETURNING user_id
            ), revoked AS (
                UPDATE public.sessions SET revoked_at = now()
                WHERE user_id IN (SELECT user_id FROM changed) AND revoked_at IS NULL
            )
            SELECT user_id FROM changed
            """)
        return rows.count == 1
    }

    func insert(digest: Data, verified: EmailCredential, expiresAt: Date) async throws -> Bool {
        // FOR SHARE waits for credential updates and holds the row through insertion.
        let rows = try await execute("""
            INSERT INTO public.sessions (token_digest, user_id, expires_at)
            SELECT \(digest), user_id, \(expiresAt) FROM public.email_credentials
            WHERE user_id = \(verified.userID) AND password_hash = \(verified.hash)
                AND NOT must_change_password
            FOR SHARE
            RETURNING user_id
            """)
        return rows.count == 1
    }

    func revoke(digest: Data) async throws {
        _ = try await execute("""
            UPDATE public.sessions SET revoked_at = now()
            WHERE token_digest = \(digest) AND device_id IS NULL AND revoked_at IS NULL
            """)
    }
}
