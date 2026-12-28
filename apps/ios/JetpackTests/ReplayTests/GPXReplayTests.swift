import Foundation
import Testing

@testable import Jetpack

private let syntheticGPX: String = {
  let points = (0...27).map { index in
    let longitude = 6.56821468 + Double(index) * 0.0058
    let seconds = index * 5
    let timestamp = String(format: "2026-01-01T10:%02d:%02dZ", seconds / 60, seconds % 60)
    return "<trkpt lat=\"53.21938073\" lon=\"\(longitude)\"><time>\(timestamp)</time></trkpt>"
  }.joined()
  return "<gpx version=\"1.1\"><trk><trkseg>\(points)</trkseg></trk></gpx>"
}()

@Test func replayUsesFirstContactTime() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  #expect(payload.sparks.first { $0.q == 1 && $0.r == 0 }?.milliseconds == 1272)
}

@Test func replayRejectsExtremeTimeSpan() {
  let input = syntheticGPX.replacingOccurrences(of: "2026-01-01T10:00:05", with: "2027-01-01T10:00:05")
  #expect(throws: GPXReplayError.trackTooLong) { try GPXReplay.parse(Data(input.utf8)) }
}

@Test func replayMatchesWireShapeAndPreservesBothLayers() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))

  #expect(payload.points.count >= 2)
  #expect(payload.points.last?.millimeters == 10_000_000)
  #expect(!payload.sparks.isEmpty)
  #expect(!payload.sectors.isEmpty)
  #expect(payload.data.count == payload.points.count * 20 + (payload.sparks.count + payload.sectors.count) * 12)
  #expect(payload.crcHex.count == 8)
  #expect(payload.crcHex == payload.crcHex.lowercased())
  #expect(Array(payload.data.prefix(4)) == [0, 0, 0, 0])
  #expect(Array(payload.data[12..<16]) == [0, 0, 0x00, 0x80])
  #expect(payload.requestLines(chunkSize: 64).first == "b:\(payload.points.count):\(payload.sparks.count):\(payload.sectors.count):\(payload.crcHex)")
  let chunks = payload.requestLines(chunkSize: 64).dropFirst().dropLast()
  #expect(chunks.allSatisfy { $0.hasPrefix("d:") && !$0.contains("\n") })
  #expect(chunks.allSatisfy { ($0.split(separator: ":").last?.count ?? 0) <= 128 })
  #expect(payload.requestLines(chunkSize: 64).last == "e")
}

@Test func replayRejectsUnsafeXMLAndInvalidCoordinates() {
  let unsafe = Data("<!DOCTYPE gpx [<!ENTITY xxe SYSTEM \"file:///private/secret\">]><gpx>&xxe;</gpx>".utf8)
  #expect(throws: GPXReplayError.self) { try GPXReplay.parse(unsafe) }

  let invalid = Data("<gpx><trk><trkseg><trkpt lat=\"91\" lon=\"0\"><time>2026-01-01T00:00:00Z</time></trkpt></trkseg></trk></gpx>".utf8)
  #expect(throws: GPXReplayError.self) { try GPXReplay.parse(invalid) }
}

@Test func replayProtocolParsesOnlyExpectedResponses() {
  #expect(BenchReplayResponse("QUEUED") == .queued)
  #expect(BenchReplayResponse("BUSY") == .busy)
  #expect(BenchReplayResponse("OK:123") == .ok(123))
  #expect(BenchReplayResponse("WAIT") == .wait)
  #expect(BenchReplayResponse("ERR") == .error)
  #expect(BenchReplayResponse("OK:-1") == nil)
  #expect(BenchReplayResponse("OK:123x") == nil)
}

@Test func replayProgressOnlyCountsConfirmedBytes() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload, chunkSize: 8)
  _ = transfer.start()
  _ = try transfer.receive(.queued)
  _ = try transfer.receive(.ok(0))
  #expect(transfer.progress == 0)
  _ = try transfer.receive(.queued)
  _ = try transfer.receive(.wait)
  #expect(transfer.progress == 0)
  _ = try transfer.receive(.ok(8))
  #expect(transfer.progress == 8 / Double(payload.data.count))
}

@Test func replayTransferPollsEveryQueuedCommandAndFinishesLoaded() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload, chunkSize: 64)

  let begin = transfer.start()!
  #expect(begin == "b:\(payload.points.count):\(payload.sparks.count):\(payload.sectors.count):\(payload.crcHex)")
  #expect(!begin.contains("\n"))
  var outgoing: String? = begin
  var commandCount = 0
  var usedWait = false
  while let command = outgoing {
    #expect(transfer.progress < 1)
    #expect(!command.contains("\n"))
    commandCount += command == "?" ? 0 : 1
    if command == "?", !usedWait {
      usedWait = true
      outgoing = try transfer.receive(.wait)
    } else {
      outgoing = command == "?"
        ? try transfer.receive(.ok(transfer.expectedReceivedBytes))
        : try transfer.receive(.queued)
    }
  }

  #expect(commandCount > 1)
  #expect(transfer.progress == 1)
  #expect(transfer.isComplete)
  #expect(transfer.expectedReceivedBytes == UInt32(payload.data.count))
}

@Test func replayTransferCancelsWithAbortAndNeverRunsRide() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload)
  _ = transfer.start()!
  _ = try transfer.receive(.queued)
  transfer.cancel()
  #expect(try transfer.receive(.ok(0)) == "x")
  #expect(try transfer.receive(.queued) == "?")
  #expect(try transfer.receive(.ok(0)) == nil)
  #expect(transfer.isCancelled)
  #expect(transfer.isComplete)
}

@Test func replayTransferBoundsSafePollRetries() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload)
  _ = transfer.start()
  _ = try transfer.receive(.queued)

  for _ in 1...ReplayTransfer.maxSafeRetries {
    #expect(try transfer.receive(.wait) == "?")
  }
  #expect(throws: ReplayTransferError.recoveryRequired) {
    try transfer.receive(.wait)
  }
}

@Test func replayTransferBoundsBusyRetriesWithoutRepeatingAfterLimit() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload)
  let first = transfer.start()!

  for _ in 1...ReplayTransfer.maxSafeRetries {
    #expect(try transfer.receive(.busy) == first)
  }
  #expect(throws: ReplayTransferError.recoveryRequired) {
    try transfer.receive(.busy)
  }
}

@Test func replayTransferCanAbortAfterACompletedFailedRequest() throws {
  let payload = try GPXReplay.parse(Data(syntheticGPX.utf8))
  var transfer = ReplayTransfer(payload: payload)
  _ = transfer.start()
  _ = try transfer.receive(.queued)

  #expect(transfer.abortAfterCompletedRequest() == "x")
  #expect(try transfer.receive(.queued) == "?")
  #expect(try transfer.receive(.ok(0)) == nil)
  #expect(transfer.isComplete)
}
