import Testing
@testable import Jetpack

@Test func diagnosticCommandsUseExactAsciiCursorFormat() throws {
  #expect(JetpackDiagnosticProtocol.command(cursor: 0) == "log:0")
  #expect(JetpackDiagnosticProtocol.command(cursor: 42) == "log:42")
  #expect(JetpackDiagnosticProtocol.command(cursor: UInt32.max) == "log:4294967295")
  #expect(try JetpackDiagnosticProtocol.validateCommand("log:0"))
  #expect(try JetpackDiagnosticProtocol.validateCommand("log:4294967295"))
  #expect(throws: JetpackDiagnosticError.self) {
    try JetpackDiagnosticProtocol.validateCommand("log:01")
  }
  #expect(throws: JetpackDiagnosticError.self) {
    try JetpackDiagnosticProtocol.validateCommand("log:4294967296")
  }
}

@Test func diagnosticPageParsesTypedRecordsAndRejectsRawText() throws {
  let page = try JetpackDiagnosticPage(ascii: "D1:7:9:12;12,2,-7,255,0;13,34,418,4,3")
  #expect(page.first == 7)
  #expect(page.next == 9)
  #expect(page.end == 12)
  #expect(page.records == [
    JetpackDiagnosticRecord(seconds: 12, eventID: 2, detail: -7, freeKiB: 255, largestKiB: 0),
    JetpackDiagnosticRecord(seconds: 13, eventID: 34, detail: 418, freeKiB: 4, largestKiB: 3)
  ])
  #expect(throws: JetpackDiagnosticError.self) {
    try JetpackDiagnosticPage(ascii: "D1:7:8:8;12,2,not-safe,1,1")
  }
  #expect(throws: JetpackDiagnosticError.self) {
    try JetpackDiagnosticPage(ascii: "D1:7:8:8;12,2,7,1,1\nsecret")
  }
  let memoryPage = try JetpackDiagnosticPage(ascii: "D1:35:38:38;20,35,8192,255,255;21,36,4096,128,64;22,37,1,4,3")
  #expect(memoryPage.records.map(\.eventID) == [35, 36, 37])
}

@Test func diagnosticEventLabelsCoverEveryWireEvent() {
  #expect((1...37).allSatisfy { JetpackDiagnosticEvent(rawValue: UInt8($0))?.labelKey != nil })
  #expect(JetpackDiagnosticEvent(rawValue: 35)?.labelKey == "PSRAM total KiB")
  #expect(JetpackDiagnosticEvent(rawValue: 36)?.labelKey == "PSRAM free KiB")
  #expect(JetpackDiagnosticEvent(rawValue: 37)?.labelKey == "Map buffer external")
}

@Test func diagnosticPageAcceptsAnEmptySnapshot() throws {
  let page = try JetpackDiagnosticPage(ascii: "D1:1:1:1")
  #expect(page.first == 1)
  #expect(page.next == 1)
  #expect(page.end == 1)
  #expect(page.records.isEmpty)
}

@Test func diagnosticCollectorFreezesInitialEndAndPollsInOrder() throws {
  var collector = JetpackDiagnosticCollector()
  #expect(collector.begin() == "log:0")
  #expect(try collector.accept(JetpackDiagnosticPage(ascii: "D1:1:3:5;1,1,0,2,1;2,2,4,3,2"), for: 0) == "log:3")
  #expect(collector.frozenEnd == 5)
  #expect(try collector.accept(JetpackDiagnosticPage(ascii: "D1:3:5:7;3,3,8,4,3;4,4,9,5,4"), for: 3) == nil)
  #expect(collector.records.count == 4)
  #expect(collector.isComplete)
  #expect(throws: JetpackDiagnosticError.self) {
    try collector.accept(JetpackDiagnosticPage(ascii: "D1:2:3:5;3,3,8,4,3"), for: 3)
  }
}

@Test func diagnosticCollectorCapsAtOneHundredRecordsAndReportsOldFirmware() throws {
  var collector = JetpackDiagnosticCollector()
  _ = collector.begin()
  let records = (0..<5).map { "\($0),1,0,1,1" }.joined(separator: ";")
  for cursor in stride(from: UInt32(1), through: 96, by: 5) {
    let first = cursor
    let next = cursor + 5
    let end = cursor == 1 ? 101 : 101
    _ = try collector.accept(JetpackDiagnosticPage(ascii: "D1:\(first):\(next):\(end);\(records)"), for: cursor - (cursor == 1 ? 1 : 0))
  }
  #expect(collector.records.count == 100)
  #expect(throws: JetpackDiagnosticError.self) {
    try collector.accept(JetpackDiagnosticPage(ascii: "D1:101:102:102;1,1,0,1,1"), for: 101)
  }
  #expect(throws: JetpackDiagnosticError.self) {
    try JetpackDiagnosticPage(ascii: "ERR")
  }
}
