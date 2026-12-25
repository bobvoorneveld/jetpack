import Foundation

func bearerToken(_ header: String?) -> String? {
    guard let header else { return nil }
    let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].lowercased() == "bearer",
          parts[1].wholeMatch(of: /[a-zA-Z0-9._~+\/-]+=*/) != nil else { return nil }
    return String(parts[1])
}

typealias UserBearerLookup = @Sendable (String) async -> UserAccess?

struct UserAccess: Sendable {
    let id: UUID
    let expiresAt: Date
    let revoked: Bool
    let kind: Kind

    enum Kind: Sendable {
        case user, device
    }
}
