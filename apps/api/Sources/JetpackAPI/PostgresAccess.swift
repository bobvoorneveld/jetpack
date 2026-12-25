import Crypto
import Foundation
import NIOSSL
import PostgresNIO

func identityDatabase() -> PostgresClient? {
    let env = ProcessInfo.processInfo.environment
    guard let host = env["PGHOST"], !host.isEmpty,
          let port = UInt16(env["PGPORT"] ?? ""), port > 0,
          let user = env["PGUSER"], !user.isEmpty,
          let password = env["PGPASSWORD"], !password.isEmpty,
          let name = env["PGDATABASE"], !name.isEmpty,
          let path = env["PGSSLROOTCERT"],
          let roots = try? NIOSSLCertificate.fromPEMFile(path), !roots.isEmpty else { return nil }

    var tls = TLSConfiguration.makeClientConfiguration()
    tls.certificateVerification = .fullVerification
    tls.trustRoots = .certificates(roots)
    var config = PostgresClient.Configuration(
        host: host, port: Int(port), username: user, password: password,
        database: name, tls: .require(tls)
    )
    config.options.maximumConnections = 2
    return PostgresClient(configuration: config)
}

extension PostgresClient {
    // A pool lease can keep retrying even after a failed authentication.
    func access(for token: String) async -> UserAccess? {
        await withTaskGroup(of: UserAccess?.self) { group in
            group.addTask { try? await self.lookup(token) }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private func lookup(_ token: String) async throws -> UserAccess? {
        let digest = Data(SHA256.hash(data: Data(token.utf8)))
        let rows = try await query("""
            SELECT user_id, expires_at, revoked_at IS NOT NULL, device_id IS NOT NULL
            FROM public.sessions WHERE token_digest = \(digest)
            """)
        for try await (id, expiry, revoked, device) in rows.decode((UUID, Date, Bool, Bool).self) {
            return UserAccess(id: id, expiresAt: expiry, revoked: revoked, kind: device ? .device : .user)
        }
        return nil
    }
}
