import Foundation
import Testing
@testable import JetpackAPI

// Frozen JPMF 1.0, synthetic. Independently packed little-endian with Python struct and zlib.
let missionFrames = [
    "SlBNRgEAMAASNFZ4EjRCNII0EjRWeJq8e2jlz4sBAADoAwAAYOoAAAEBAABt9GwK",
    "AREAAAAAAAAAAAAAAJQ+X0U=",
    "BTwAAAABAAAAAAAAAAMAAAAAAPb///8UAAAA/////wAACAABAH4EBQIBEQR/nooHJEmgBvgBGgPQPfzP",
    "gBMAAAACAAAAZnV0dXJl/apb/g==",
    "BTEAAAADAAAAAAAAAAIAYOoAAAsAAADr////AAAAAAAAAAABAD/PDwIBAQEBsttFOA==",
    "AhEAAAAEAAAAYOoAANX+jOM=",
    "AxEAAAAFAAAAkF8BANM8WK4=",
    "BTIAAAAGAAAAAQAAAAIAkF8BAJz////IAAAAAQAAAAoABQAFAH/JCBM8AREJBxwDduA=",
    "BBEAAAAHAAAAeGMBANVItK8=",
].map { Data(base64Encoded: $0)! }
let missionBytes = missionFrames.reduce(Data(), +)
let missionID = UUID(uuidString: "12345678-1234-4234-8234-123456789abc")!

@Test func missionHeader() throws {
    let header = try MissionHeader(missionBytes)
    #expect(header.id == missionID)
    #expect(header.startUTC == 1_700_000_000_123)
    #expect(header.interval == 1000)
    #expect(header.target == 60_000)
    #expect(header.length == 48)
}

// Bit-at-a-time reference to exercise semantic checks behind CRCs.
private func sealed(_ data: Data) -> Data {
    var crc = UInt32.max
    for byte in data.dropLast(4) {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
    }
    return data.dropLast(4) + withUnsafeBytes(of: (~crc).littleEndian) { Data($0) }
}

@Test func missionHeaderRejectsInvalid() {
    let good = missionFrames[0]
    for i in [0, 4, 5, 6, 40, 41, 42] {
        var bad = good
        bad[i] ^= 1
        #expect(throws: MissionError.self) { try MissionHeader(sealed(bad)) }
    }
    for range in [8..<24, 32..<36, 36..<40] {
        var bad = good
        bad.replaceSubrange(range, with: Data(count: range.count))
        #expect(throws: MissionError.self) { try MissionHeader(sealed(bad)) }
    }
    var bad = good
    bad[31] = 127
    bad.replaceSubrange(24..<31, with: Data(repeating: 255, count: 7))
    #expect(throws: MissionError.self) { try MissionHeader(sealed(bad)) }
    bad = good
    bad[12] ^= 1
    #expect(throws: MissionError.self) { try MissionHeader(bad) }
}

@Test func missionOrderAndQuality() throws {
    let mission = try Mission(missionBytes)
    #expect(mission.events.map(\.kind) == [.start, .pause, .resume, .stop])
    #expect(mission.events.map(\.sequence) == [0, 4, 5, 7])
    #expect(mission.events.map(\.elapsed) == [0, 60000, 90000, 91000])
    let fixes = mission.fixes
    #expect(fixes.map(\.segment) == [0, 0, 0, 0, 0, 1, 1])
    #expect(fixes.map(\.sequence) == [1, 1, 1, 3, 3, 6, 6])
    #expect(fixes.map(\.index) == [0, 1, 2, 0, 1, 0, 1])
    #expect(fixes.map(\.elapsed) == [0, 1000, 59999, 60000, 60000, 90000, 90451])
    #expect(fixes.map(\.latitudeE7) == [-10, -8, 10, 11, 12, -100, -110])
    #expect(fixes.map(\.longitudeE7) == [20, 17, -20, -21, -22, 200, 230])
    #expect(fixes.map(\.uncertaintyMM) == [nil, 0, 400, 0, nil, 1, 0])
    #expect(fixes.map(\.hdopHundredths) == [0, nil, 123, 0, nil, 10, 1])
    #expect(fixes.map(\.satellites) == [8, nil, 12, 0, nil, 5, 0])
    #expect(fixes.map(\.flags) == [1, 3, 1, 1, 1, 5, 1])
}

func changed(_ frame: Int, _ offset: Int, _ bytes: UInt8...) -> Data {
    var parts = missionFrames
    parts[frame].replaceSubrange(offset..<(offset + bytes.count), with: bytes)
    parts[frame] = sealed(parts[frame])
    return parts.reduce(Data(), +)
}

private func reject(_ bytes: Data, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(throws: MissionError.self, sourceLocation: sourceLocation) { _ = try Mission(bytes) }
}

@Test func missionFraming() {
    for i in missionBytes.indices {
        reject(missionBytes.prefix(i))
        var corrupt = missionBytes
        corrupt[i] ^= 1
        reject(corrupt)
    }
    reject(changed(3, 0, 7)) // unknown required
    reject(changed(3, 1, 255, 255, 255, 255))
    reject(changed(3, 5, 1)) // repeated sequence
    reject(changed(2, 13, 2)) // unconsumed bytes
    reject(changed(2, 13, 0))
    reject(changed(2, 13, 255, 255))
    reject(changed(3, 0, 2)) // trailing event bytes
    reject(missionBytes + Data(count: 8 * 1024 * 1024))
}

@Test func missionTransitions() {
    reject(changed(1, 0, 3))
    reject(changed(1, 9, 1))
    reject(changed(5, 0, 1))
    reject(changed(5, 0, 3))
    reject(changed(5, 0, 4))
    reject(changed(6, 0, 2))
    reject(changed(6, 0, 128)) // next block while paused
    reject(changed(7, 9, 0)) // reused previous segment
    reject(changed(5, 9, 95)) // earlier than last fix
    reject(changed(7, 15, 143)) // earlier than resume
    reject(changed(8, 0, 2)) // no stop
}

@Test func missionFixValidation() {
    reject(changed(2, 22, 127)) // latitude
    reject(changed(2, 26, 127)) // longitude
    reject(changed(2, 27, 254)) // uncertainty below unknown
    reject(changed(2, 31, 254, 255))
    reject(changed(2, 33, 0, 1)) // satellites > 255
    reject(changed(2, 35, 0)) // no valid-fix flag
    reject(changed(2, 43, 2)) // delta clears valid flag
    reject(changed(2, 40, 1)) // delta below unknown
    reject(changed(2, 37, 254)) // unknown mask bit
    reject(changed(2, 38, 0)) // redundant delta
    reject(changed(2, 38, 128, 128, 128, 128, 128))
    reject(changed(4, 37, 61, 207, 15, 129, 0)) // nonminimal varint
    reject(changed(4, 38, 209, 15)) // delta moves backwards
}

@Test func missionWideDeltasAndPausedStop() throws {
    let frames = [
        "BUEAAAABAAAAAAAAAAIAAAAAAAAXW8oA0klr////f/9//wD//36AyM60Df+Pneka/////w///wP/A/v/B1dTNj8=",
        "AhEAAAACAAAA6AMAAKmCPas=",
        "BBEAAAADAAAA6AMAAOpdcsc=",
    ].map { Data(base64Encoded: $0)! }
    let mission = try Mission((missionFrames.prefix(2) + frames).reduce(Data(), +))
    #expect(mission.fixes.map(\.longitudeE7) == [1_800_000_000, -1_800_000_000])
    #expect(mission.fixes.map(\.uncertaintyMM) == [2_147_483_647, nil])
    #expect(mission.events.map(\.kind) == [.start, .pause, .stop])
}

private func little<T: FixedWidthInteger>(_ n: T) -> Data {
    withUnsafeBytes(of: n.littleEndian) { Data($0) }
}

// Optional extensions vary the framing limits independently of the fix count.
private func extensionFrame(_ sequence: Int, length: Int = 13) -> Data {
    var frame = Data([128]) + little(UInt32(length)) + little(UInt32(sequence))
    frame += Data(count: length - frame.count) // includes CRC space
    return sealed(frame)
}

private func stopFrame(_ sequence: Int) -> Data {
    var stop = missionFrames.last!
    stop.replaceSubrange(5..<9, with: little(UInt32(sequence)))
    return sealed(stop)
}

@Test func missionFrameCountLimit() throws {
    var prefix = missionFrames[0] + missionFrames[1]
    prefix.reserveCapacity(100_000 * 13 + 64)
    for sequence in 1..<99_999 { prefix += extensionFrame(sequence) }
    let maximum = try Mission(prefix + stopFrame(99_999))
    #expect(maximum.events.last?.sequence == 99_999)
    prefix += extensionFrame(99_999)
    reject(prefix + stopFrame(100_000))
}

@Test func missionFileSizeLimit() throws {
    let limit = 8 * 1024 * 1024
    var prefix = missionFrames[0] + missionFrames[1]
    prefix.reserveCapacity(limit + 1)
    for sequence in 1..<128 { prefix += extensionFrame(sequence, length: 65_536) }
    let stop = stopFrame(129)
    let remaining = limit - prefix.count - stop.count
    let exact = prefix + extensionFrame(128, length: remaining) + stop
    #expect(exact.count == limit)
    let maximum = try Mission(exact)
    #expect(maximum.events.last?.sequence == 129)
    let oversized = prefix + extensionFrame(128, length: remaining + 1) + stop
    #expect(oversized.count == limit + 1)
    reject(oversized)
}

@Test func missionExpansionLimit() throws {
    func stream(extra: Int) -> Data {
        var data = missionFrames[0] + missionFrames[1]
        for seq in 1...4 {
            let count = 62_500 + (seq == 4 ? extra : 0)
            var frame = Data([5]) + little(UInt32(40 + count)) + little(UInt32(seq))
            frame += Data(count: 4) + little(UInt16(count)) + little(UInt32((seq - 1) * 62_500_000))
            frame += Data(count: 16) + little(UInt16(1)) + Data(count: count - 1 + 4)
            data += sealed(frame)
        }
        var stop = missionFrames.last!
        stop[5] = 5
        stop.replaceSubrange(9..<13, with: little(UInt32(250_000_000)))
        return data + sealed(stop)
    }
    let maximum = try Mission(stream(extra: 0))
    #expect(maximum.fixes.count == 250_000)
    reject(stream(extra: 1))
}
