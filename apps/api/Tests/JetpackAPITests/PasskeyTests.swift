import Foundation
import Testing
@testable import JetpackAPI

@Test func publicCeremoniesCannotExhaustEnrollmentCapacity() async throws {
    let pending = Pending()
    let login = Ceremony(binding: Data([1]), owner: nil)
    var ids: [String] = []
    for _ in 0..<448 { ids.append(try #require(await pending.save(login))) }
    #expect(await pending.save(login) == nil)
    let enrollment = Ceremony(binding: Data([2]), owner: UUID())
    for _ in 0..<64 { _ = try #require(await pending.save(enrollment)) }
    #expect(await pending.save(enrollment) == nil)
    _ = await pending.take(ids[0], binding: login.binding, registering: false)
    #expect(await pending.save(login) != nil)
}

@Test func passkeyDeadlineIsExclusive() async throws {
    let pending = Pending()
    let browser = Data([1])
    let value = Ceremony(binding: browser, owner: nil)
    let id = try #require(await pending.save(value))
    #expect(await pending.take(id, binding: browser, registering: false, now: value.expires) == nil)
}

@Test func enrollmentRequiresSameSessionAndOperation() async throws {
    let pending = Pending()
    let browser = Data([1])
    let value = Ceremony(binding: browser, owner: UUID())
    let id = try #require(await pending.save(value))
    #expect(await pending.take(id, binding: browser, registering: false) == nil)
    #expect(await pending.take(id, binding: Data([2]), registering: true) == nil)
    #expect(await pending.take(id, binding: browser, registering: true)?.challenge == value.challenge)
    #expect(await pending.take(id, binding: browser, registering: true) == nil)
}
