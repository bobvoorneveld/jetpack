import Foundation
import HummingbirdTesting
import Testing
@testable import JetpackAPI

@Test func healthReturnsOK() async throws {
    try await makeApplication().test(.router) { client in
        try await client.execute(uri: "/health", method: .get) { response in
            try #require(response.status == .ok)
            let mediaType = response.headers[.contentType]?.split(separator: ";").first
            #expect(mediaType == "application/json")
            let body = try JSONDecoder().decode([String: String].self, from: Data(response.body.readableBytesView))
            #expect(body == ["status": "ok"])
        }
    }
}
