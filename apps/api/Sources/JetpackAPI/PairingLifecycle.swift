import Crypto
import CSodium
import Foundation
import Hummingbird
import PostgresNIO

private struct StorageFailure: Error {}
private struct LostTransition: Error {}

func binary(_ string: String?, _ size: Int) -> Data? {
    guard let string, let data = Data(base64Encoded: string), data.count == size,
          data.base64EncodedString() == string else { return nil }
    return data
}

func randomBytes(_ size: SymmetricKeySize) -> Data {
    SymmetricKey(size: size).withUnsafeBytes { Data($0) }
}

private func validLabel(_ string: String) -> Bool {
    string.utf8.count <= 128 && !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && !string.unicodeScalars.contains { [.control, .format].contains($0.properties.generalCategory) }
}

private struct Invitation {
    let id: Data
    let key: Data
    let fingerprint: Data
    let expiry: Int64
    let state: String
    let account: UUID?
    let digest: Data?
    let approval: Data?
    let nonce: Data?
    let comparison: String?
    let accepted: Data?
    let audience: String

    init(_ row: PostgresRow) throws {
        (id, key, fingerprint, expiry, state, account, digest, approval, nonce, comparison, accepted, audience) =
            try row.decode((Data, Data, Data, Int64, String, UUID?, Data?, Data?, Data?, String?, Data?, String).self)
    }

    func matches(_ header: String) -> Bool {
        guard header.hasPrefix("Pairing "), let secret = binary(String(header.dropFirst(8)), 32),
              let digest, digest.count == 32 else { return false }
        return SHA256.hash(data: secret).withUnsafeBytes { actual in
            digest.withUnsafeBytes { sodium_memcmp(actual.baseAddress, $0.baseAddress, 32) == 0 }
        }
    }

    func verifies(_ signature: Data) -> Bool {
        guard let approval, let nonce, let comparison, key.count == 32, signature.count == 64 else { return false }
        var message = Data("jetpack:p4:physical-accept:v1\0\(audience)\0".utf8)
        for field in [id, approval, fingerprint, nonce, Data(comparison.utf8)] { message.append(field) }
        withUnsafeBytes(of: expiry.bigEndian) { message.append(contentsOf: $0) }
        return crypto_sign_verify_detached(Array(signature), Array(message), UInt64(message.count), Array(key)) == 0
    }
}

extension PairingTransaction {
    func perform(_ action: PairingAction, _ input: [String: String], account: UUID?, device: String?,
                 origin: String) async throws -> Response {
        guard sodium_init() >= 0 else { throw StorageFailure() }
        if action == .token { return try await exchange(input, origin) }
        if action == .challenge { return try await challenge(input, origin) }
        if action == .inventory, let account { return try await inventory(account) }
        try await rows("""
            UPDATE public.pairing SET state='expired', code=NULL, secret_digest=NULL, approval=NULL,
                nonce=NULL, comparison=NULL, accepted=NULL
            WHERE secret_digest IS NOT NULL AND expires_at <= extract(epoch FROM clock_timestamp())
            """)
        if action == .create { return try await issue(input, origin) }
        if action == .lookup, let account { return try await lookup(input, account, origin) }
        guard let id = binary(input["id"], 16) else { return P4.invalid }
        if action == .approve, let account {
            guard binary(input["fingerprint"], 32) != nil else { return P4.invalid }
            if let denied = try await limit([("approve", Data(account.uuidString.utf8), 5)]) { return denied }
        }
        let record = try await rows("""
            SELECT id, public_key, fingerprint, expires_at, state, account, secret_digest,
                   approval, nonce, comparison, accepted, audience
            FROM public.pairing WHERE id=\(id) AND audience=\(origin) FOR UPDATE
            """).first.map(Invitation.init)
        if let device, record?.matches(device) != true {
            let response = try await invalidDevice()
            if action == .confirm, response.status == .unauthorized, record?.state == "approved" {
                try await failedProof(id)
            }
            return response
        }
        guard let invite = record else { return P4.missing }
        if let account, invite.account != account && !(action == .approve && invite.state == "pending") {
            return P4.missing
        }
        if action == .status {
            let scope = device == nil ? "pollUser" : "pollDevice"
            if let denied = try await limit([(scope, id, 1)], seconds: 5) { return denied }
            // The poll debit can block even after the initial expiry sweep.
            if invite.digest != nil, try await !rows("""
                UPDATE public.pairing SET state='expired', code=NULL, secret_digest=NULL,
                    approval=NULL, nonce=NULL, comparison=NULL, accepted=NULL
                WHERE id=\(id) AND expires_at <= extract(epoch FROM clock_timestamp()) RETURNING id
                """).isEmpty {
                if device != nil { return try await invalidDevice() }
                return P4.json(["state": "expired", "expiresAt": invite.expiry])
            }
            var body: [String: Any] = ["state": invite.state, "expiresAt": invite.expiry]
            if invite.state == "approved", let comparison = invite.comparison {
                body["comparison"] = comparison
                if device != nil {
                    body["approvalId"] = invite.approval?.base64EncodedString()
                    body["nonce"] = invite.nonce?.base64EncodedString()
                    body["audience"] = invite.audience
                }
            }
            return P4.json(body)
        }
        if ["expired", "cancelled"].contains(invite.state) { return P4.closed }
        guard invite.digest != nil else { return P4.conflict }
        // Keep the row lock and prior rate-limit debits if a wait crosses the
        // deadline. Undo ALL transition writes, including a tentative device,
        // before closing the original binding (not the attempted new state).
        try await rows("SAVEPOINT live_transition")
        let response: Response?
        do {
            response = try await transition(action, input, invite, account)
        } catch is LostTransition {
            response = nil
        }
        guard let clock = try await rows("SELECT extract(epoch FROM clock_timestamp()) < \(invite.expiry)").first
        else { throw StorageFailure() }
        if try clock.decode(Bool.self) {
            guard let response else { throw StorageFailure() }
            return response
        }
        try await rows("ROLLBACK TO SAVEPOINT live_transition")
        guard try await rows("""
            UPDATE public.pairing SET state='expired', code=NULL, secret_digest=NULL,
                approval=NULL, nonce=NULL, comparison=NULL, accepted=NULL
            WHERE id=\(id) AND secret_digest IS NOT NULL AND expires_at <= extract(epoch FROM clock_timestamp()) RETURNING id
            """).count == 1 else { throw StorageFailure() }
        if device != nil { return try await invalidDevice() }
        return invite.account == nil ? P4.missing : P4.closed
    }

    private func transition(_ action: PairingAction, _ input: [String: String], _ invite: Invitation,
                            _ account: UUID?) async throws -> Response {
        let id = invite.id
        switch action {
        case .cancel:
            guard try await rows("""
                UPDATE public.pairing SET state='cancelled', code=NULL, secret_digest=NULL,
                    approval=NULL, nonce=NULL, comparison=NULL, accepted=NULL
                WHERE id=\(id) AND secret_digest IS NOT NULL AND expires_at > extract(epoch FROM clock_timestamp()) RETURNING id
                """).count == 1 else { throw LostTransition() }
            return P4.empty
        case .approve:
            guard let account, invite.state == "pending",
                  invite.fingerprint == binary(input["fingerprint"], 32) else { return P4.conflict }
            let digits = String(format: "%06d", Int32.random(in: 0..<1_000_000))
            guard try await rows("""
                UPDATE public.pairing SET state='approved', account=\(account), code=NULL,
                    approval=\(randomBytes(.bits128)), nonce=\(randomBytes(.bits256)), comparison=\(digits)
                WHERE id=\(id) AND state='pending' AND expires_at > extract(epoch FROM clock_timestamp()) RETURNING id
                """).count == 1 else { throw LostTransition() }
            return P4.json(["state": "approved", "comparison": digits, "expiresAt": invite.expiry])
        case .confirm:
            guard invite.state == "approved" else { return P4.conflict }
            if let row = try await rows("""
                SELECT ceil(expires_at - extract(epoch FROM clock_timestamp()))::int
                FROM public.pairing WHERE id=\(id) AND failures=5
                """).first { return P4.throttled(Int(try row.decode(Int32.self))) }
            guard let signature = binary(input["signature"], 64) else {
                try await failedProof(id)
                return P4.invalid
            }
            guard invite.verifies(signature) else {
                try await failedProof(id)
                return P4.conflict
            }
            guard try await rows("""
                UPDATE public.pairing SET state='confirmed', accepted=\(signature)
                WHERE id=\(id) AND state='approved' AND expires_at > extract(epoch FROM clock_timestamp()) RETURNING id
                """).count == 1 else { throw LostTransition() }
            return P4.json(["state": "confirmed"])
        case .pair:
            guard let account, invite.state == "confirmed", let proof = invite.accepted,
                  invite.verifies(proof) else { return P4.conflict }
            return try await enroll(invite, account)
        default: return P4.unauthorized
        }
    }

    private func failedProof(_ id: Data) async throws {
        try await rows("""
            UPDATE public.pairing SET failures=least(failures+1, 5)
            WHERE id=\(id) AND state='approved' AND expires_at > extract(epoch FROM clock_timestamp())
            """)
    }

    private func issue(_ fields: [String: String], _ origin: String) async throws -> Response {
        guard let key = binary(fields["publicKey"], 32), crypto_core_ed25519_is_valid_point(Array(key)) == 1,
              let name = fields["name"], validLabel(name), let model = fields["model"], validLabel(model)
        else { return P4.invalid }
        let fingerprint = Data(SHA256.hash(data: key))
        if let denied = try await limit([("createIP", source, 5), ("createKey", fingerprint, 5)]) { return denied }
        guard try await rows("SELECT id FROM public.devices WHERE fingerprint=\(fingerprint) AND revoked_at IS NULL").isEmpty
        else { return P4.conflict }
        for _ in 0..<8 {
            let id = randomBytes(.bits128), secret = randomBytes(.bits256)
            let code = String(format: "%08d", Int32.random(in: 0..<100_000_000))
            if let row = try await rows("""
                INSERT INTO public.pairing(id, public_key, name, model, audience, code, secret_digest, expires_at)
                VALUES (\(id), \(key), \(name), \(model), \(origin), \(code), \(Data(SHA256.hash(data: secret))),
                        floor(extract(epoch FROM clock_timestamp()))::bigint + 300)
                ON CONFLICT DO NOTHING RETURNING expires_at
                """).first {
                return P4.json(["id": id.base64EncodedString(), "deviceSecret": secret.base64EncodedString(),
                                "code": code, "fingerprint": fingerprint.base64EncodedString(),
                                "expiresAt": try row.decode(Int64.self)], .created)
            }
        }
        throw StorageFailure()
    }

    private func lookup(_ input: [String: String], _ account: UUID, _ origin: String) async throws -> Response {
        guard let code = input["code"], code.wholeMatch(of: /[0-9]{8}/) != nil else { return P4.invalid }
        if let denied = try await limit([("lookup", Data(account.uuidString.utf8), 5), ("lookupIP", source, 20)]) {
            return denied
        }
        guard let row = try await rows("""
            SELECT id, fingerprint, name, model, expires_at FROM public.pairing
            WHERE code=\(code) AND audience=\(origin) AND state='pending' AND expires_at > extract(epoch FROM clock_timestamp())
            """).first else { return P4.missing }
        let (id, fp, name, model, expiry) = try row.decode((Data, Data, String, String, Int64).self)
        return P4.json(["id": id.base64EncodedString(), "fingerprint": fp.base64EncodedString(),
                        "name": name, "model": model, "expiresAt": expiry])
    }

    private func enroll(_ invite: Invitation, _ account: UUID) async throws -> Response {
        let result = try await rows("""
            INSERT INTO public.devices(user_id, public_key, name, model)
            SELECT account, public_key, name, model FROM public.pairing
            WHERE id=\(invite.id) AND account=\(account) AND state='confirmed'
            ON CONFLICT (fingerprint) WHERE revoked_at IS NULL DO NOTHING RETURNING id
            """)
        let state = result.isEmpty ? "conflict" : "enrolled"
        guard try await rows("""
            UPDATE public.pairing SET state=\(state), secret_digest=NULL, accepted=NULL,
                approval=NULL, nonce=NULL, comparison=NULL
            WHERE id=\(invite.id) AND account=\(account) AND state='confirmed'
                AND expires_at > extract(epoch FROM clock_timestamp()) RETURNING id
            """).count == 1 else { throw LostTransition() }
        try await invalidate(invite.fingerprint)
        guard let row = result.first else { return P4.conflict }
        return P4.json(["deviceId": try row.decode(UUID.self).uuidString,
                        "fingerprint": invite.fingerprint.base64EncodedString()], .created)
    }

    func invalidate(_ fingerprint: Data) async throws {
        try await rows("""
            UPDATE public.pairing SET state='conflict', code=NULL, secret_digest=NULL,
                accepted=NULL, approval=NULL, nonce=NULL, comparison=NULL
            WHERE fingerprint=\(fingerprint) AND secret_digest IS NOT NULL
            """)
    }
}
