import Foundation

actor PairingStore {
    private struct Invitation {
        let fingerprint: Data
        let expiresAt: ContinuousClock.Instant
    }

    private let now: @Sendable () -> ContinuousClock.Instant
    private var nextCleanup: ContinuousClock.Instant?
    private var pending: [String: Invitation] = [:]

    init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

    /// Use the raw SHA-256 digest of the device public key.
    func issue(fingerprint: Data) -> String? {
        guard fingerprint.count == 32 else { return nil }
        let issuedAt = now()
        let expiresAt = issuedAt + .seconds(300)
        if issuedAt >= (nextCleanup ?? issuedAt) {
            pending = pending.filter { issuedAt < $0.value.expiresAt }
            nextCleanup = expiresAt
        }

        var random = SystemRandomNumberGenerator()
        var token: String
        repeat {
            let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &random) }
            token = Data(bytes).base64EncodedString()
        } while pending[token] != nil
        pending[token] = Invitation(fingerprint: fingerprint, expiresAt: expiresAt)
        return token
    }

    struct Pairing: Sendable {
        let userID: UUID
        let fingerprint: Data
    }

    /// Supply the user ID from the authenticated session, never the request body.
    /// Keep validation and consumption synchronous within the actor.
    func redeem(_ token: String, fingerprint: Data, authenticatedUserID: UUID) -> Pairing? {
        guard let bound = pending[token], now() < bound.expiresAt,
              bound.fingerprint == fingerprint else { return nil }
        pending.removeValue(forKey: token)
        return Pairing(userID: authenticatedUserID, fingerprint: bound.fingerprint)
    }
}
