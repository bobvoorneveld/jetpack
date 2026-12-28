import Foundation
import Crypto
import Hummingbird
import PostgresNIO

struct PairingTransaction {
    let connection: PostgresConnection
    let logger: Logger
    let source: Data

    @discardableResult
    func rows(_ query: PostgresQuery) async throws -> [PostgresRow] {
        var result: [PostgresRow] = []
        for try await row in try await connection.query(query, logger: logger) { result.append(row) }
        return result
    }

    func begin() async throws {
        try await rows("SET LOCAL statement_timeout = '2s'")
        // One lock for the small hosted service, across processes. Acquire before
        // reading a session, invitation or budget; later statements see the winner.
        try await rows("SELECT pg_advisory_xact_lock(49128, 4)")
    }

    func authorized(_ account: UUID, _ tokenDigest: Data) async throws -> Bool {
        try await rows("""
            SELECT user_id FROM public.sessions WHERE token_digest = \(tokenDigest)
              AND user_id = \(account) AND device_id IS NULL AND revoked_at IS NULL
              AND expires_at > clock_timestamp() FOR SHARE
            """).count == 1
    }

    func inventory(_ account: UUID) async throws -> Response {
        let devices = try await rows("""
            SELECT id, fingerprint, name, model FROM public.devices
            WHERE user_id = \(account) AND revoked_at IS NULL AND fingerprint IS NOT NULL ORDER BY id
            """).map { row in
                let (id, fingerprint, name, model) = try row.decode((UUID, Data, String, String).self)
                return ["deviceId": id.uuidString, "fingerprint": fingerprint.base64EncodedString(),
                        "name": name, "model": model]
            }
        return P4.json(["devices": devices])
    }
}
extension PairingTransaction {
    // All checks and debits happen under the transaction lock, including misses.
    func limit(_ rules: [(String, Data, Int)], seconds: Int = 60) async throws -> Response? {
        try await rows("DELETE FROM public.pairing_attempts WHERE attempted_at <= clock_timestamp() - interval '60 seconds'")
        var retry: Int32 = 0
        var buckets: [Data] = []
        for (domain, identity, maximum) in rules {
            let key = Data(SHA256.hash(data: Data(domain.utf8) + identity))
            buckets.append(key)
            if let row = try await rows("""
                SELECT ceil(extract(epoch FROM min(attempted_at) + \(seconds)::int * interval '1 second' - clock_timestamp()))::int
                FROM public.pairing_attempts WHERE bucket = \(key)
                    AND attempted_at > clock_timestamp() - \(seconds)::int * interval '1 second' HAVING count(*) >= \(maximum)
                """).first {
                retry = max(1, retry, try row.decode(Int32.self))
            }
        }
        if retry > 0 { return P4.throttled(Int(retry)) }
        for key in buckets {
            try await rows("INSERT INTO public.pairing_attempts(bucket) VALUES (\(key))")
        }
        return nil
    }

    func invalidDevice() async throws -> Response {
        try await limit([("invalid", source, 5)]) ?? P4.unauthorized
    }
}
extension PairingTransaction {
    func revoke(_ id: UUID, _ account: UUID) async throws -> Response {
        guard let row = try await rows("""
            UPDATE public.devices SET revoked_at=clock_timestamp()
            WHERE id=\(id) AND user_id=\(account) AND revoked_at IS NULL AND fingerprint IS NOT NULL
            RETURNING fingerprint
            """).first else { return P4.missing }
        try await invalidate(row.decode(Data.self))
        try await rows("""
            UPDATE public.sessions SET revoked_at=clock_timestamp()
            WHERE device_id=\(id) AND user_id=\(account) AND revoked_at IS NULL
            """)
        return P4.empty
    }
}
