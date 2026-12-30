import Foundation

enum MissionError: Error { case invalid }

struct MissionHeader: Sendable {
    let id: UUID
    let startUTC: Int64
    let interval, target, length: Int

    init(_ data: Data) throws {
        guard data.count >= 48 else { throw MissionError.invalid }
        var reader = Reader(bytes: Array(data.prefix(48))[...])
        try reader.verifyCRC()
        guard try reader.take(6).elementsEqual([74, 80, 77, 70, 1, 0]) else { throw MissionError.invalid }
        length = try reader.number(UInt16.self)
        id = try UUID(uuid: reader.take(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
        startUTC = try reader.take(8).withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(as: Int64.self)) }
        interval = try reader.number(UInt32.self)
        target = try reader.number(UInt32.self)
        guard length == 48, id.uuidString != "00000000-0000-0000-0000-000000000000",
              (0...Int64.max - Int64(UInt32.max)).contains(startUTC), interval > 0, target > 0,
              try reader.take(4).elementsEqual([1, 1, 0, 0]) else { throw MissionError.invalid }
    }
}

private struct Reader {
    var bytes: ArraySlice<UInt8>

    private static let table: [UInt32] = (0..<256).map {
        var value = UInt32($0)
        for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xedb88320) }
        return value
    }

    mutating func verifyCRC() throws {
        guard bytes.count >= 4 else { throw MissionError.invalid }
        var trailer = Reader(bytes: bytes.suffix(4))
        bytes.removeLast(4)
        var crc = UInt32.max
        for byte in bytes {
            crc = (crc >> 8) ^ Self.table[Int((crc ^ UInt32(byte)) & 255)]
        }
        guard try trailer.number(UInt32.self) == Int(~crc) else { throw MissionError.invalid }
    }

    mutating func delta() throws -> Int {
        var value = 0
        for shift in stride(from: 0, through: 28, by: 7) {
            let byte = try number(UInt8.self)
            value |= (byte & 127) << shift
            if byte < 128 {
                guard byte != 0 else { throw MissionError.invalid } // minimal and nonzero
                return (value >> 1) ^ -(value & 1)
            }
        }
        throw MissionError.invalid
    }

    mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count else { throw MissionError.invalid }
        defer { bytes.removeFirst(count) }
        return bytes.prefix(count)
    }

    mutating func number<T: FixedWidthInteger>(_ type: T.Type) throws -> Int {
        try take(MemoryLayout<T>.size).withUnsafeBytes { Int(T(littleEndian: $0.loadUnaligned(as: type))) }
    }
}

struct Mission: Sendable {
    struct Event: Sendable {
        enum Kind: Int, Sendable { case start = 1, pause, resume, stop }
        let kind: Kind
        let sequence, elapsed: Int
    }

    struct Fix: Sendable {
        let segment, sequence, index: Int
        let elapsed, latitudeE7, longitudeE7: Int
        let uncertaintyMM, hdopHundredths, satellites: Int?
        let flags: Int
    }

    let header: MissionHeader
    private(set) var events: [Event] = []
    private(set) var fixes: [Fix] = []

    init(_ data: Data) throws {
        guard data.count <= 8 * 1024 * 1024 else { throw MissionError.invalid }
        header = try MissionHeader(data)
        var next = 0, segment = 0, elapsed = 0
        var active = false
        var stream = Reader(bytes: Array(data.dropFirst(header.length))[...])
        while !stream.bytes.isEmpty {
            var prefix = stream
            let type = try prefix.number(UInt8.self)
            let length = try prefix.number(UInt32.self)
            guard (13...65536).contains(length), next < 100_000 else { throw MissionError.invalid }
            var frame = Reader(bytes: try stream.take(length))
            try frame.verifyCRC()
            _ = try frame.take(5)
            let sequence = try frame.number(UInt32.self)
            guard sequence == next, sequence != 0 || type == Event.Kind.start.rawValue else {
                throw MissionError.invalid
            }
            next += 1
            if let kind = Event.Kind(rawValue: type) {
                let time = try frame.number(UInt32.self)
                guard time >= elapsed else { throw MissionError.invalid }
                switch kind {
                case .start where sequence == 0 && time == 0: active = true
                case .pause where active: active = false
                case .resume where !active:
                    active = true
                    segment += 1
                case .stop where stream.bytes.isEmpty: break
                default: throw MissionError.invalid
                }
                elapsed = time
                events.append(Event(kind: kind, sequence: sequence, elapsed: elapsed))
            } else if type == 5 {
                guard active, try frame.number(UInt32.self) == segment else { throw MissionError.invalid }
                try decodeBlock(&frame, sequence: sequence, segment: segment, elapsed: &elapsed)
            } else if type >= 128 {
                continue // Optional, independently checksummed extension.
            }
            guard frame.bytes.isEmpty, type != 0, type <= 5 else { throw MissionError.invalid }
        }
        guard events.last?.kind == .stop else { throw MissionError.invalid }
    }

    private mutating func decodeBlock(_ frame: inout Reader, sequence: Int, segment: Int,
                                      elapsed: inout Int) throws {
        let count = try frame.number(UInt16.self)
        guard count > 0, fixes.count + count <= 250_000 else { throw MissionError.invalid }
        var fields = try [frame.number(UInt32.self), frame.number(Int32.self), frame.number(Int32.self),
                          frame.number(Int32.self), frame.number(Int16.self), frame.number(Int16.self),
                          frame.number(UInt16.self)]
        for index in 0..<count {
            if index > 0 {
                let mask = try frame.number(UInt8.self)
                guard mask < 128 else { throw MissionError.invalid }
                fields[0] += header.interval
                for bit in fields.indices where mask & (1 << bit) != 0 {
                    fields[bit] += try frame.delta()
                }
            }
            guard (elapsed...Int(UInt32.max)).contains(fields[0]),
                  (-900_000_000...900_000_000).contains(fields[1]),
                  (-1_800_000_000...1_800_000_000).contains(fields[2]),
                  (-1...Int(Int32.max)).contains(fields[3]),
                  (-1...Int(Int16.max)).contains(fields[4]), (-1...255).contains(fields[5]),
                  UInt16(exactly: fields[6]) != nil, fields[6] & 1 == 1 else { throw MissionError.invalid }
            elapsed = fields[0]
            fixes.append(Fix(segment: segment, sequence: sequence, index: index,
                             elapsed: fields[0], latitudeE7: fields[1], longitudeE7: fields[2],
                             uncertaintyMM: fields[3] == -1 ? nil : fields[3],
                             hdopHundredths: fields[4] == -1 ? nil : fields[4],
                             satellites: fields[5] == -1 ? nil : fields[5], flags: fields[6]))
        }
    }
}
