import Foundation
import Synchronization
import Testing
@testable import JetpackAPI

struct PairingStoreTests {
    private let fingerprint = Data(repeating: 1, count: 32)

    @Test func issuesDistinctOpaqueTokens() async throws {
        let store = PairingStore()
        let first = try #require(await store.issue(fingerprint: fingerprint))
        let second = try #require(await store.issue(fingerprint: fingerprint))
        #expect(first != second)
        #expect(Data(base64Encoded: first)?.count == 32)
    }

    @Test func onlyMatchingFingerprintCanRedeemOnce() async throws {
        let store = PairingStore()
        let user = UUID()
        let token = try #require(await store.issue(fingerprint: fingerprint))
        let wrong = Data(repeating: 2, count: 32)
        #expect(await store.redeem("123456", fingerprint: fingerprint, authenticatedUserID: user) == nil)
        #expect(await store.redeem(token, fingerprint: wrong, authenticatedUserID: user) == nil)
        let pairing = await store.redeem(token, fingerprint: fingerprint, authenticatedUserID: user)
        #expect(pairing?.userID == user)
        #expect(pairing?.fingerprint == fingerprint)
        #expect(await store.redeem(token, fingerprint: fingerprint, authenticatedUserID: UUID()) == nil)
    }

    @Test func expiresAtExactlyFiveMinutes() async throws {
        final class Clock: Sendable {
            let instant = Mutex(ContinuousClock.now)
        }
        let clock = Clock()
        let store = PairingStore(now: { clock.instant.withLock { $0 } })
        let early = try #require(await store.issue(fingerprint: fingerprint))
        let boundary = try #require(await store.issue(fingerprint: fingerprint))
        let late = try #require(await store.issue(fingerprint: fingerprint))
        let user = UUID()
        clock.instant.withLock { $0 += .milliseconds(299_999) }
        #expect(await store.redeem(early, fingerprint: fingerprint, authenticatedUserID: user) != nil)
        clock.instant.withLock { $0 += .milliseconds(1) }
        #expect(await store.redeem(boundary, fingerprint: fingerprint, authenticatedUserID: user) == nil)
        clock.instant.withLock { $0 += .seconds(1) }
        #expect(await store.redeem(late, fingerprint: fingerprint, authenticatedUserID: user) == nil)
    }

    @Test func concurrentApprovalsHaveExactlyOneWinner() async throws {
        let store = PairingStore()
        let token = try #require(await store.issue(fingerprint: fingerprint))
        let users = [UUID(), UUID()]
        async let first = store.redeem(token, fingerprint: fingerprint, authenticatedUserID: users[0])
        async let second = store.redeem(token, fingerprint: fingerprint, authenticatedUserID: users[1])
        let results = await [first, second]
        #expect(results.compactMap { $0 }.count == 1)
        for (index, result) in results.enumerated() {
            if let result { #expect(result.userID == users[index]) }
        }
    }

    @Test func requiresSHA256FingerprintLength() async {
        let store = PairingStore()
        for length in [0, 31, 33] {
            let token = await store.issue(fingerprint: Data(repeating: 1, count: length))
            #expect(token == nil)
        }
    }
}
