import Foundation
import HummingbirdTesting
import Testing
@testable import JetpackAPI

@Test func unconfiguredAccessDeniesRequests() async throws {
    try await makeApplication().test(.router) { client in
        try await client.execute(uri: "/v1/me", method: .get) { response in
            #expect(response.status == .unauthorized)
        }
        try await client.execute(uri: "/v1/me", method: .get, headers: [.authorization: "Bearer unknown"]) { response in
            #expect(response.status == .unauthorized)
        }
    }
}

@Test func identityComesOnlyFromBearer() async throws {
    let alice = UUID(), bob = UUID()
    let accounts = ["opaque-A": alice, "opaque-B": bob]
    let app = makeApplication { token in
        accounts[token].map { UserAccess(id: $0, expiresAt: .distantFuture, revoked: false, kind: .user) }
    }
    try await app.test(.router) { client in
        for (token, expected, other) in [("opaque-A", alice, bob), ("opaque-B", bob, alice)] {
            try await client.execute(
                uri: "/v1/me?ownerId=\(other)&id=\(other)", method: .get,
                headers: [.authorization: "Bearer \(token)", .init("X-Owner-ID")!: other.uuidString]
            ) { response in
                try #require(response.status == .ok)
                #expect(response.headers[.contentType]?.split(separator: ";").first == "application/json")
                let body = try JSONDecoder().decode([String: UUID].self, from: Data(response.body.readableBytesView))
                #expect(body == ["id": expected])
            }
        }
    }
}

@Test func rejectsDeviceAccess() async throws {
    let app = makeApplication { _ in
        UserAccess(id: UUID(), expiresAt: .distantFuture, revoked: false, kind: .device)
    }
    try await app.test(.router) { client in
        try await client.execute(uri: "/v1/me", method: .get, headers: [.authorization: "Bearer opaque"]) { response in
            #expect(response.status == .unauthorized)
        }
    }
}

@Test func rejectsRevokedAccess() async throws {
    let app = makeApplication { _ in
        UserAccess(id: UUID(), expiresAt: .distantFuture, revoked: true, kind: .user)
    }
    try await app.test(.router) { client in
        try await client.execute(uri: "/v1/me", method: .get, headers: [.authorization: "Bearer opaque"]) { response in
            #expect(response.status == .unauthorized)
        }
    }
}

@Test func rejectsExpiredAccess() async throws {
    let app = makeApplication { _ in
        UserAccess(id: UUID(), expiresAt: .distantPast, revoked: false, kind: .user)
    }
    try await app.test(.router) { client in
        try await client.execute(uri: "/v1/me", method: .get, headers: [.authorization: "Bearer opaque"]) { response in
            #expect(response.status == .unauthorized)
        }
    }
}

@Test func identityResponsesCannotBeStored() async throws {
    let app = makeApplication { _ in
        UserAccess(id: UUID(), expiresAt: .distantFuture, revoked: false, kind: .user)
    }
    try await app.test(.router) { client in
        try await client.execute(uri: "/v1/me", method: .get, headers: [.authorization: "Bearer opaque"]) { response in
            try #require(response.status == .ok)
            #expect(response.headers[.cacheControl] == "no-store")
        }
        try await client.execute(uri: "/v1/me", method: .get) { response in
            try #require(response.status == .unauthorized)
            #expect(response.headers[.cacheControl] == "no-store")
        }
    }
}
