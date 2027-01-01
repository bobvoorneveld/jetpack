import CSodium
import Foundation
import Hummingbird
import PostgresNIO

extension PairingTransaction {
    func exchange(_ input: [String: String], _ origin: String) async throws -> Response {
        guard let nonce = binary(input["nonce"], 32), let signature = binary(input["signature"], 64)
        else { return P4.invalid }
        if let denied = try await limit([("p3TokenIP", source, 10)]) { return denied }
        // A well-formed submission spends the nonce even if verification fails.
        guard let row = try await rows("""
            DELETE FROM public.device_challenges WHERE nonce=\(nonce) AND audience=\(origin)
            RETURNING user_id, device_id, fingerprint, expires_at
            """).first else { return P4.unauthorized }
        let (owner, device, fingerprint, expiry) = try row.decode((UUID, UUID, Data, Int64).self)
        guard let binding = try await rows("""
            SELECT id, public_key FROM public.devices WHERE id=\(device) AND user_id=\(owner)
                AND fingerprint=\(fingerprint) AND revoked_at IS NULL FOR SHARE
            """).first else { return P4.unauthorized }
        let (enrollment, key) = try binding.decode((UUID, Data).self)
        var message = Data("jetpack:p3:device-access:v1\0\(origin)\0".utf8) + fingerprint + nonce
        withUnsafeBytes(of: expiry.bigEndian) { message.append(contentsOf: $0) }
        guard key.count == 32,
              crypto_sign_verify_detached(Array(signature), Array(message), UInt64(message.count), Array(key)) == 0
        else { return P4.unauthorized }
        let token = String(randomBytes(.bits256).base64EncodedString().dropLast())
        try await rows("SAVEPOINT issue_device_session")
        guard let session = try await rows("""
            INSERT INTO public.sessions(token_digest, user_id, device_id, expires_at)
            SELECT \(digest(token)), \(owner), \(device), date_trunc('second', clock_timestamp()) + interval '15 minutes'
            WHERE extract(epoch FROM clock_timestamp()) < \(expiry)
            RETURNING extract(epoch FROM expires_at)::bigint
            """).first else { return P4.unauthorized }
        // A session write can wait past the deadline. Keep the nonce spent
        // and the binding locked but undo the tentative grant in that case.
        guard try await rows("SELECT 1 WHERE extract(epoch FROM clock_timestamp()) < \(expiry)").count == 1 else {
            try await rows("ROLLBACK TO SAVEPOINT issue_device_session")
            return P4.unauthorized
        }
        return P4.json(["token": token, "expiresAt": try session.decode(Int64.self),
                        "deviceId": enrollment.uuidString])
    }

    func challenge(_ input: [String: String], _ origin: String) async throws -> Response {
        guard let fingerprint = binary(input["fingerprint"], 32) else { return P4.invalid }
        if let denied = try await limit([("p3ChallengeIP", source, 10), ("p3ChallengeKey", fingerprint, 10)]) {
            return denied
        }
        try await rows("""
            DELETE FROM public.device_challenges WHERE expires_at <= extract(epoch FROM clock_timestamp())
            """)
        let nonce = randomBytes(.bits256)
        guard let row = try await rows("""
            INSERT INTO public.device_challenges(nonce, user_id, device_id, fingerprint, audience, expires_at)
            SELECT \(nonce), user_id, id, fingerprint, \(origin), floor(extract(epoch FROM clock_timestamp()))::bigint + 60
            FROM public.devices WHERE fingerprint=\(fingerprint) AND revoked_at IS NULL FOR SHARE
            RETURNING expires_at
            """).first else { return P4.unauthorized }
        return P4.json(["nonce": nonce.base64EncodedString(), "audience": origin,
                        "expiresAt": try row.decode(Int64.self)])
    }
}
