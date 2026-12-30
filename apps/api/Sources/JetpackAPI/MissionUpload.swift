import Crypto
import Foundation
import Hummingbird
import PostgresNIO

private func reject(_ status: HTTPResponse.Status) -> Response {
    Response(status: status, headers: [.cacheControl: "no-store"])
}

func registerMissionUploads(on router: Router<BasicRequestContext>, database: PostgresClient?) {
    router.post("v1/missions/append") { request, context in
        await UploadAction.append.handle(request, database, context.logger)
    }
    router.post("v1/missions/finalize") { request, context in
        await UploadAction.finalize.handle(request, database, context.logger)
    }
}

private enum UploadAction {
    case append, finalize

    func handle(_ request: Request, _ database: PostgresClient?, _ logger: Logger) async -> Response {
        guard request.headers[.cookie] == nil,
              let token = bearerToken(request.headers[.authorization]) else { return reject(.unauthorized) }
        guard let database else { return reject(.serviceUnavailable) }
        do {
            // Never lease a connection or hold enrollment locks while receiving the body.
            guard let (owner, source) = try await database.withSyncAccess(
                token: token, expectedOwner: nil, operation: .identifyRecorder, logger: logger,
                { scope, _ in (scope.owner, scope.device) }), let device = source else { return reject(.unauthorized) }
            guard request.headers[.contentType]?.lowercased() == "application/octet-stream",
                  request.headers[.contentEncoding] == nil else { return reject(.unsupportedMediaType) }
            guard let raw = request.headers[.init("X-Jetpack-Mission")!], let id = UUID(uuidString: raw),
                  id.uuidString != "00000000-0000-0000-0000-000000000000" else { return reject(.badRequest) }
            let command: UploadCommand
            switch self {
            case .append:
                guard let value = request.headers[.init("X-Jetpack-Offset")!], let offset = Int32(value),
                      offset >= 0, String(offset) == value else { return reject(.badRequest) }
                guard let buffer = try? await request.body.collect(upTo: 65536) else { return reject(.contentTooLarge) }
                guard buffer.readableBytes > 0 else { return reject(.badRequest) }
                guard Int(offset) + buffer.readableBytes <= 8388608 else { return reject(.contentTooLarge) }
                command = .append(offset, Data(buffer.readableBytesView))
            case .finalize:
                guard let value = request.headers[.init("X-Jetpack-Size")!], let size = Int(value),
                      (82...8388608).contains(size), String(size) == value,
                      let hash = request.headers[.init("X-Jetpack-SHA256")!],
                      hash.wholeMatch(of: /[0-9a-f]{64}/) != nil,
                      let buffer = try? await request.body.collect(upTo: 0), buffer.readableBytes == 0
                else { return reject(.badRequest) }
                command = .finalize(size, hash)
            }
            return try await database.withSyncAccess(
                token: token, expectedOwner: owner, operation: .uploadMission(device: device), logger: logger
            ) { scope, connection in
                let upload = MissionUpload(scope: scope, device: device, id: id, db: connection, logger: logger)
                return try await upload.apply(command)
            } ?? reject(.unauthorized)
        } catch {
            return reject(.serviceUnavailable)
        }
    }
}

private enum UploadCommand: Sendable {
    case append(Int32, Data)
    case finalize(Int, String)
}

private struct MissionUpload {
    let scope: SyncScope
    var owner: UUID { scope.owner }
    let device, id: UUID
    let db: PostgresConnection
    let logger: Logger

    func apply(_ command: UploadCommand) async throws -> Response {
        // Serialize even the first chunk, when there is no row to lock yet.
        _ = try await db.query("SELECT pg_advisory_xact_lock(hashtextextended(\(device)::text, 21))",
                               logger: logger).collect()
        switch command {
        case .append(let offset, let data): return try await append(offset, data)
        case .finalize(let size, let hash): return try await finalize(size, hash)
        }
    }

    func append(_ offset: Int32, _ data: Data) async throws -> Response {
        let completed = try await db.query("""
            SELECT 1 FROM public.missions WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
            """, logger: logger).collect()
        guard completed.isEmpty else { return reject(.conflict) }
        let rows = try await db.query("""
            SELECT byte_offset + octet_length(payload), ordinal + 1 FROM public.mission_chunks
            WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
            ORDER BY byte_offset DESC LIMIT 1
            """, logger: logger).collect()
        var end: Int32 = 0, ordinal: Int32 = 0
        if let row = rows.first { (end, ordinal) = try row.decode((Int32, Int32).self) }
        if offset != end {
            let matches = try await db.query("""
                SELECT 1 FROM public.mission_chunks
                WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
                    AND byte_offset=\(offset) AND payload=\(data)
                """, logger: logger).collect()
            return matches.isEmpty ? reject(.conflict) : P4.json(["nextOffset": end])
        }
        guard ordinal < 8192 else { return reject(.contentTooLarge) }
        if offset == 0 {
            let full = try await db.query("""
                SELECT 1 FROM public.mission_chunks
                WHERE user_id=\(owner) AND device_id=\(device) AND byte_offset=0
                OFFSET 15 LIMIT 1
                """, logger: logger).collect()
            guard full.isEmpty else { return reject(.conflict) }
        }
        _ = try await db.query("""
            INSERT INTO public.mission_chunks(user_id, device_id, mission_id, byte_offset, ordinal, payload)
            VALUES (\(owner), \(device), \(id), \(offset), \(ordinal), \(data))
            """, logger: logger).collect()
        return P4.json(["nextOffset": Int(offset) + data.count])
    }

    func finalize(_ size: Int, _ hash: String) async throws -> Response {
        let receipt = P4.json(["mission": id.uuidString.lowercased(), "size": size, "sha256": hash])
        // The immutable original is the receipt record. A sibling cannot probe its digest.
        let completed = try await db.query("""
            SELECT octet_length(original)=\(size) AND encode(sha256(original),'hex')=\(hash)
            FROM public.missions WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
            """, logger: logger).collect()
        if let row = completed.first {
            return try row.decode(Bool.self) ? receipt : reject(.conflict)
        }
        let chunks = try await db.query("""
            SELECT byte_offset, payload FROM public.mission_chunks
            WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
            ORDER BY byte_offset
            """, logger: logger)
        var original = Data()
        for try await (offset, payload) in chunks.decode((Int32, Data).self) {
            guard offset == original.count, original.count + payload.count <= size else { return reject(.conflict) }
            original.append(payload)
        }
        guard original.count == size,
              SHA256.hash(data: original).map({ String(format: "%02x", $0) }).joined() == hash
        else { return reject(.conflict) }
        guard let mission = try? Mission(original), mission.header.id == id else { return reject(.unprocessableContent) }
        guard try await scope.insertMission(mission, original, on: db, logger: logger) else { return reject(.conflict) }
        _ = try await db.query("""
            DELETE FROM public.mission_chunks WHERE user_id=\(owner) AND device_id=\(device) AND mission_id=\(id)
            """, logger: logger).collect()
        return receipt
    }
}
