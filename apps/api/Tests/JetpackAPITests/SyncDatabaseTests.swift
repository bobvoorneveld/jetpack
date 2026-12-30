import Foundation
import Hummingbird
import PostgresNIO
import Testing
@testable import JetpackAPI

// Only infra/smoke.py supplies the two disposable users and local TLS database.
@Test(.enabled(if: ProcessInfo.processInfo.environment["JETPACK_SYNC_ALICE"] != nil))
func syncDatabaseAccess() async throws {
    let env = ProcessInfo.processInfo.environment
    try #require(env["PGHOST"] == "localhost" && env["PGDATABASE"] == "identity")
    let alice = try #require(env["JETPACK_SYNC_ALICE"].flatMap(UUID.init(uuidString:)))
    let bob = try #require(env["JETPACK_SYNC_BOB"].flatMap(UUID.init(uuidString:)))
    let db = try #require(identityDatabase())
    let service = Task { await db.run() }
    defer { service.cancel() }
    let logger = Logger(label: "SyncAccessTests")

    func session(_ owner: UUID, device: UUID? = nil, lifetime: Int = 60) async throws -> String {
        let token = UUID().uuidString
        _ = try await db.query("""
            INSERT INTO public.sessions(token_digest, user_id, device_id, expires_at)
            VALUES (\(digest(token)), \(owner), \(device), clock_timestamp() + \(lifetime)::int * interval '1 second')
            """).collect()
        return token
    }

    func check(_ token: String?, _ owner: UUID, _ operation: SyncOperation, device: UUID? = nil,
               allowed: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let result = try await db.withSyncAccess(token: token, expectedOwner: owner, operation: operation,
                                                 logger: logger) { scope, _ in
            #expect(allowed, "Denied operation reached storage", sourceLocation: sourceLocation)
            #expect(scope.owner == owner, sourceLocation: sourceLocation)
            #expect(scope.device == device, sourceLocation: sourceLocation)
            return true
        }
        #expect(result == (allowed ? true : nil), sourceLocation: sourceLocation)
    }

    let a = try await session(alice), b = try await session(bob)
    for operation in [SyncOperation.readTracks, .deleteMission, .syncDiscoveries, .manageAccount] {
        try await check(a, alice, operation, allowed: true)
        try await check(b, bob, operation, allowed: true)
        try await check(a, bob, operation, allowed: false)
        try await check(b, alice, operation, allowed: false)
    }
    let expired = try await session(alice, lifetime: -1)
    _ = try await db.query("UPDATE public.sessions SET revoked_at=now() WHERE token_digest=\(digest(a))").collect()
    for token in [nil, "", "unknown", expired, a] {
        try await check(token, alice, .readTracks, allowed: false)
    }
    try await check(b, bob, .readTracks, allowed: true)
    func enroll(_ owner: UUID, legacy: Bool = false) async throws -> UUID {
        let key: Data? = legacy ? nil : randomBytes(.bits256)
        let label: String? = legacy ? nil : "synthetic"
        let rows = try await db.query("""
            INSERT INTO public.devices(user_id, public_key, name, model)
            VALUES (\(owner), \(key), \(label), \(label)) RETURNING id
            """).collect()
        return try #require(rows.first).decode(UUID.self)
    }

    let bike = try await enroll(alice), sibling = try await enroll(alice), other = try await enroll(bob)
    try await check(b, bob, .uploadMission(device: other), allowed: false)
    let deviceToken = try await session(alice, device: bike)
    let reader = try await session(alice)
    let saved = try await db.saveMission(missionBytes, token: deviceToken, device: bike, logger: logger)
    try #require(saved == true)
    let fresh = try #require(identityDatabase())
    let service2 = Task { await fresh.run() }
    defer { service2.cancel() }
    let result = try await fresh.history(missionID, token: reader, owner: alice, logger: logger)
    let stored = try #require(result)
    #expect(stored.device == bike)
    #expect(stored.original == missionBytes)
    #expect(stored.mission.events.map(\.kind) == [.start, .pause, .resume, .stop])
    #expect(stored.mission.fixes.map(\.elapsed) == [0, 1000, 59999, 60000, 60000, 90000, 90451])
    #expect(stored.mission.fixes.map(\.segment) == [0, 0, 0, 0, 0, 1, 1])
    let rows = try await fresh.query("""
        SELECT format_major, format_minor, start_utc_ms, duration_ms, fix_count
        FROM public.missions WHERE user_id = \(alice) AND device_id = \(bike) AND mission_id = \(missionID)
        """).collect()
    let metadata = try #require(rows.first).decode((Int16, Int16, Int64, Int64, Int32).self)
    #expect(metadata == (1, 0, 1_700_000_000_123, 91_000, 7))

    for (token, owner) in [(deviceToken, alice), (b, alice), (b, bob), (reader, bob)] {
        let denied = try await db.history(missionID, token: token, owner: owner, logger: logger)
        #expect(denied == nil)
    }
    let stranger = try await session(bob, device: other)
    let siblingToken = try await session(alice, device: sibling)
    for (token, target) in [(deviceToken, sibling), (reader, bike), (stranger, bike)] {
        let denied = try await db.saveMission(missionBytes, token: token, device: target, logger: logger)
        #expect(denied == nil)
    }
    let alternate = changed(3, 10, 111) // different extension, same Mission UUID
    let independent = try await db.saveMission(alternate, token: stranger, device: other, logger: logger)
    #expect(independent == true)
    let theirs = try await db.history(missionID, token: b, owner: bob, logger: logger)
    #expect(theirs?.original == alternate)
    #expect(theirs?.device == other)
    for (token, target) in [(siblingToken, sibling), (deviceToken, bike)] {
        do {
            let conflict = try await db.saveMission(alternate, token: token, device: target, logger: logger)
            #expect(conflict == false)
        } catch { Issue.record("Collision should refuse insertion without a database error") }
    }
    let unchanged = try await db.history(missionID, token: reader, owner: alice, logger: logger)
    #expect(unchanged?.original == missionBytes)
    #expect(unchanged?.device == bike)

    let delayedFile = changed(0, 8, 0x13)
    let delayedID = try MissionHeader(delayedFile).id
    let briefDevice = try await session(alice, device: bike, lifetime: 1)
    let rolledBack = try await db.saveMission(delayedFile, token: briefDevice, device: bike, logger: logger)
    #expect(rolledBack == nil)
    let missing = try await fresh.history(delayedID, token: reader, owner: alice, logger: logger)
    #expect(missing == nil)
    for invalid in [delayedFile.dropLast(), changed(0, 4, 2)] {
        await #expect(throws: MissionError.self) {
            _ = try await db.saveMission(invalid, token: deviceToken, device: bike, logger: logger)
        }
    }

    let upload = SyncOperation.uploadMission(device: bike)
    for operation in [upload, .syncDiscoveries] {
        try await check(deviceToken, alice, operation, device: bike, allowed: true)
        try await check(deviceToken, bob, operation, allowed: false)
    }
    for operation in [SyncOperation.uploadMission(device: sibling), .uploadMission(device: other),
                      .readTracks, .deleteMission, .manageAccount] {
        try await check(deviceToken, alice, operation, allowed: false)
    }
    let derived = try await db.withSyncAccess(token: deviceToken, expectedOwner: nil, operation: upload,
                                              logger: logger) { scope, _ in scope.owner }
    #expect(derived == alice)
    let legacy = try await enroll(alice, legacy: true)
    try await check(session(alice, device: legacy), alice, .syncDiscoveries, allowed: false)
    try await check(session(alice, device: bike, lifetime: -1), alice, upload, allowed: false)
    _ = try await db.query("""
        UPDATE public.sessions SET revoked_at=now() WHERE token_digest=\(digest(deviceToken))
        """).collect()
    try await check(deviceToken, alice, upload, allowed: false)
    let active = try await session(alice, device: bike)
    try await check(active, alice, upload, device: bike, allowed: true)
    _ = try await db.query("UPDATE public.devices SET revoked_at=now() WHERE id=\(bike)").collect()
    try await check(active, alice, upload, allowed: false)
    let newFile = changed(0, 8, 0x14) // unused UUID, not a duplicate refusal
    let newID = try MissionHeader(newFile).id
    let revokedSave = try await db.saveMission(newFile, token: active, device: bike, logger: logger)
    #expect(revokedSave == nil)
    let absent = try await fresh.history(newID, token: reader, owner: alice, logger: logger)
    #expect(absent == nil)
    let retained = try await fresh.history(missionID, token: reader, owner: alice, logger: logger)
    #expect(retained?.device == bike)
    #expect(retained?.original == missionBytes)
    try await check(active, alice, .syncDiscoveries, allowed: false)
    try await check(session(bob, device: other), bob, .syncDiscoveries, device: other, allowed: true)

    // The writer holds one pool connection. Only the gate uses the other. Observe
    // its actual transaction-ID wait, not just a started task or a fixed delay.
    func writerFirst(_ token: String, _ lock: PostgresQuery, waitForExpiry: Bool = false,
                     sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            try await db.withTransaction(logger: logger) { writer in
                _ = try await writer.query("SET LOCAL statement_timeout = '2s'", logger: logger).collect()
                let locked = try await writer.query(lock, logger: logger).collect()
                try #require(locked.count == 1, sourceLocation: sourceLocation)
                group.addTask {
                    let result = try await db.withSyncAccess(token: token, expectedOwner: bob,
                                                             operation: .syncDiscoveries, logger: logger) { _, _ in
                        Issue.record("Blocked request reached storage", sourceLocation: sourceLocation)
                        return true
                    }
                    #expect(result == nil, sourceLocation: sourceLocation)
                }

                let deadline = ContinuousClock.now + .milliseconds(1600)
                var blockedWhileLive = false
                repeat {
                    let rows = try await writer.query("""
                        SELECT EXISTS (
                            SELECT 1 FROM pg_catalog.pg_locks
                            WHERE locktype = 'transactionid' AND NOT granted
                              AND pg_backend_pid() = ANY(pg_blocking_pids(pid))
                        ), expires_at > clock_timestamp()
                        FROM public.sessions WHERE token_digest = \(digest(token))
                        """, logger: logger).collect()
                    let (blocked, live) = try #require(rows.first).decode((Bool, Bool).self)
                    if blocked && live { blockedWhileLive = true }
                    if blocked && blockedWhileLive && (!waitForExpiry || !live) { return }
                    try await Task.sleep(for: .milliseconds(10))
                } while ContinuousClock.now < deadline
                Issue.record("Did not observe required lock wait and session lifetime", sourceLocation: sourceLocation)
            }
            // Commit the writer before awaiting the blocked gate. SQL timeouts must throw.
            try await group.waitForAll()
        }
    }

    let logout = try await session(bob)
    try await writerFirst(logout, """
        UPDATE public.sessions SET revoked_at=clock_timestamp() WHERE token_digest=\(digest(logout)) RETURNING user_id
        """)
    let unlink = try await session(bob, device: other)
    try await writerFirst(unlink, """
        UPDATE public.devices SET revoked_at=clock_timestamp() WHERE id=\(other) RETURNING id
        """)
    let expiring = try await session(bob, lifetime: 1)
    try await writerFirst(expiring, """
        SELECT user_id FROM public.sessions WHERE token_digest=\(digest(expiring)) FOR UPDATE
        """, waitForExpiry: true)

    // Stand in for a delayed write using a disposable sibling session, not a Mission table.
    let brief = try await session(bob, lifetime: 1)
    var wrote = false
    let delayed = try await db.withSyncAccess(token: brief, expectedOwner: bob, operation: .deleteMission,
                                             logger: logger) { _, connection in
        let writes = try await connection.query("""
            UPDATE public.sessions SET revoked_at=now() WHERE token_digest=\(digest(b)) RETURNING user_id
            """, logger: logger).collect()
        wrote = writes.count == 1
        _ = try await connection.query("SELECT pg_sleep(1.1)", logger: logger).collect()
        return true
    }
    #expect(wrote)
    #expect(delayed == nil)
    try await check(b, bob, .readTracks, allowed: true)
    print("Completed scoped sync transaction fixture")
}
