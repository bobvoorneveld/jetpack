import Foundation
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
  #expect((1...41).allSatisfy { JetpackDiagnosticEvent(rawValue: UInt8($0))?.labelKey != nil })
  #expect(JetpackDiagnosticEvent(rawValue: 35)?.labelKey == "PSRAM total KiB")
  #expect(JetpackDiagnosticEvent(rawValue: 36)?.labelKey == "PSRAM free KiB")
  #expect(JetpackDiagnosticEvent(rawValue: 37)?.labelKey == "Map buffer external")
}

@Test func diagnosticTransportFailureSpansMixedPages() throws {
  var collector = JetpackDiagnosticCollector()
  _ = collector.begin()
  let first = try JetpackDiagnosticPage(ascii: "D1:1:6:9;1,18,0,9,4;1,19,28674,9,4;1,20,28674,9,4;1,38,111,9,4;1,39,32772,9,4")
  #expect(try collector.accept(first, for: 0) == "log:6")
  let last = try JetpackDiagnosticPage(ascii: "D1:6:9:9;1,40,-9984,9,4;1,41,8,9,4;2,37,1,9,4")
  #expect(try collector.accept(last, for: 6) == nil)
  #expect(collector.records.map(\.eventID) == [18, 19, 20, 38, 39, 40, 41, 37])
  #expect(collector.records.map(\.detail) == [0, 0x7002, 0x7002, 111, 0x8004, -0x2700, 8, 1])
  #expect(collector.records[5].text == "1,40,-9984,9,4")
}

@Test func diagnosticTransportDetailsPreserveSignedValues() throws {
  let page = try JetpackDiagnosticPage(ascii: "D1:1:6:6;1,38,-1,2,1;1,39,-1,2,1;2,38,0,2,1;2,39,259,2,1;2,41,-2147483648,2,1")
  #expect(page.records.map(\.detail) == [-1, -1, 0, 0x103, Int32.min])
}

@Test func diagnosticInvalidRecordsStillRejectTheWholePage() {
  for fields in ["0,1", "42,1", "255,1", "40,-2147483649", "41,2147483648", "38,+1", "39,text"] {
    #expect(throws: JetpackDiagnosticError.malformedResponse) {
      try JetpackDiagnosticPage(ascii: "D1:1:3:3;1,37,1,2,1;2,\(fields),2,1")
    }
  }
}

@Test func diagnosticTransportLabelsInBothLanguages() throws {
  #if SWIFT_PACKAGE && os(macOS)
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Resources/Localization")
  #else
  let root = try #require(Bundle.main.resourceURL)
  #endif
  let labels: [(UInt8, String, String)] = [
    (38, "Transport errno", "Transport-errno"), (39, "ESP-TLS result", "ESP-TLS-resultaat"),
    (40, "mbedTLS error code", "mbedTLS-foutcode"), (41, "mbedTLS verification flags", "mbedTLS-verificatievlaggen")
  ]
  for language in ["en", "nl"] {
    let url = root.appending(path: "\(language).lproj/Localizable.strings")
    let strings = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: url))
    for (id, key, dutch) in labels {
      #expect(JetpackDiagnosticEvent(rawValue: id)?.labelKey == key)
      #expect(strings[key] == (language == "nl" ? dutch : key))
    }
  }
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
