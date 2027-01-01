import Foundation

enum JetpackDiagnosticError: Error, Equatable {
  case invalidCommand
  case malformedResponse
  case unsupportedFirmware
  case staleResponse
  case tooManyRecords
}

enum JetpackDiagnosticEvent: UInt8, CaseIterable, Sendable {
  case boot = 1
  case bleUp = 2
  case bleDown = 3
  case trusted = 4
  case wifiUp = 5
  case wifiDown = 6
  case gpsFix = 7
  case gpsLost = 8
  case gpxStart = 9
  case gpxStop = 10
  case pairReceived = 11
  case accepted = 12
  case rejected = 13
  case taskStart = 14
  case taskFailed = 15
  case workerEntered = 16
  case prepareFailed = 17
  case httpsOpen = 18
  case openError = 19
  case tlsError = 20
  case httpWrite = 21
  case writeError = 22
  case httpStatus = 23
  case readError = 24
  case responseAccepted = 25
  case responseRejected = 26
  case pairingFailed = 27
  case pairingExpired = 28
  case proofSent = 29
  case cancelled = 30
  case wifiConnectRequest = 31
  case wifiError = 32
  case httpsConnected = 33
  case tlsVerifyFlags = 34
  case psramTotalKiB = 35
  case psramFreeKiB = 36
  case mapBufferExternal = 37
  case transportErrno = 38
  case espTLSResult = 39
  case mbedTLSErrorCode = 40
  case mbedTLSVerifyFlags = 41

  var labelKey: String {
    switch self {
    case .boot: "Boot"
    case .bleUp: "BLE connected"
    case .bleDown: "BLE disconnected"
    case .trusted: "Local trust verified"
    case .wifiUp: "Wi-Fi connected"
    case .wifiDown: "Wi-Fi disconnected"
    case .gpsFix: "GPS fix"
    case .gpsLost: "GPS lost"
    case .gpxStart: "GPX replay started"
    case .gpxStop: "GPX replay stopped"
    case .pairReceived: "Pairing received"
    case .accepted: "Pairing accepted"
    case .rejected: "Pairing rejected"
    case .taskStart: "Task started"
    case .taskFailed: "Task failed"
    case .workerEntered: "Worker entered"
    case .prepareFailed: "Preparation failed"
    case .httpsOpen: "HTTPS opened"
    case .openError: "Open error"
    case .tlsError: "TLS error"
    case .httpWrite: "HTTP write"
    case .writeError: "Write error"
    case .httpStatus: "HTTP status"
    case .readError: "Read error"
    case .responseAccepted: "Response accepted"
    case .responseRejected: "Response rejected"
    case .pairingFailed: "Pairing failed"
    case .pairingExpired: "Pairing expired"
    case .proofSent: "Proof sent"
    case .cancelled: "Cancelled"
    case .wifiConnectRequest: "Wi-Fi connect request"
    case .wifiError: "Wi-Fi error"
    case .httpsConnected: "HTTPS connected"
    case .tlsVerifyFlags: "TLS verification flags"
    case .psramTotalKiB: "PSRAM total KiB"
    case .psramFreeKiB: "PSRAM free KiB"
    case .mapBufferExternal: "Map buffer external"
    case .transportErrno: "Transport errno"
    case .espTLSResult: "ESP-TLS result"
    case .mbedTLSErrorCode: "mbedTLS error code"
    case .mbedTLSVerifyFlags: "mbedTLS verification flags"
    }
  }
}

struct JetpackDiagnosticRecord: Equatable, Sendable {
  let sequence: UInt32
  let seconds: UInt16
  let eventID: UInt8
  let detail: Int32
  let freeKiB: UInt8
  let largestKiB: UInt8

  init(sequence: UInt32 = 0, seconds: UInt16, eventID: UInt8, detail: Int32, freeKiB: UInt8, largestKiB: UInt8) {
    self.sequence = sequence
    self.seconds = seconds
    self.eventID = eventID
    self.detail = detail
    self.freeKiB = freeKiB
    self.largestKiB = largestKiB
  }

  var text: String {
    "\(seconds),\(eventID),\(detail),\(freeKiB),\(largestKiB)"
  }

  var eventLabel: String {
    guard let event = JetpackDiagnosticEvent(rawValue: eventID) else { return "Event \(eventID)" }
    return NSLocalizedString(event.labelKey, comment: "Diagnostic event label")
  }

  func withSequence(_ sequence: UInt32) -> Self {
    Self(sequence: sequence, seconds: seconds, eventID: eventID, detail: detail,
         freeKiB: freeKiB, largestKiB: largestKiB)
  }
}

struct JetpackDiagnosticPage: Equatable, Sendable {
  let first: UInt32
  let next: UInt32
  let end: UInt32
  let records: [JetpackDiagnosticRecord]

  init(ascii response: String) throws {
    guard response.utf8.allSatisfy({ $0 < 128 && $0 != 10 && $0 != 13 }) else {
      throw JetpackDiagnosticError.malformedResponse
    }
    guard response != "ERR" else { throw JetpackDiagnosticError.unsupportedFirmware }
    let fields = response.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
    let endField = fields.count == 4
      ? fields[3].split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
      : Substring()
    guard fields.count == 4, fields[0] == "D1",
          let first = Self.decimal(fields[1], as: UInt32.self),
          let next = Self.decimal(fields[2], as: UInt32.self),
          let end = Self.decimal(endField, as: UInt32.self),
          first >= 1, next >= first, end >= next else {
      throw JetpackDiagnosticError.malformedResponse
    }

    let recordParts = fields[3].split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
    let recordText = recordParts.count == 2 ? recordParts[1] : Substring()
    let parts = recordText.isEmpty ? [] : recordText.split(separator: ";", omittingEmptySubsequences: false)
    guard parts.count <= 5, UInt64(next - first) == UInt64(parts.count) else {
      throw JetpackDiagnosticError.malformedResponse
    }
    self.first = first
    self.next = next
    self.end = end
    self.records = try parts.map(Self.parseRecord)
  }

  private static func parseRecord(_ value: Substring) throws -> JetpackDiagnosticRecord {
    let fields = value.split(separator: ",", omittingEmptySubsequences: false)
    guard fields.count == 5,
          let seconds = decimal(fields[0], as: UInt16.self),
          let eventID = decimal(fields[1], as: UInt8.self), JetpackDiagnosticEvent(rawValue: eventID) != nil,
          let detail = decimal(fields[2], as: Int32.self),
          let freeKiB = decimal(fields[3], as: UInt8.self),
          let largestKiB = decimal(fields[4], as: UInt8.self) else {
      throw JetpackDiagnosticError.malformedResponse
    }
    return JetpackDiagnosticRecord(seconds: seconds, eventID: eventID, detail: detail,
                                  freeKiB: freeKiB, largestKiB: largestKiB)
  }

  private static func decimal<T: FixedWidthInteger>(_ value: Substring, as: T.Type) -> T? {
    guard !value.isEmpty, value.first != "+" else { return nil }
    if T.isSigned, value.first == "-" {
      guard value.dropFirst().allSatisfy({ $0.isNumber }) else { return nil }
    } else if !value.allSatisfy({ $0.isNumber }) {
      return nil
    }
    return T(String(value))
  }
}

enum JetpackDiagnosticProtocol {
  static func command(cursor: UInt32) -> String { "log:\(cursor)" }

  static func validateCommand(_ command: String) throws -> Bool {
    guard command.utf8.allSatisfy({ $0 < 128 && $0 != 10 && $0 != 13 }) else {
      throw JetpackDiagnosticError.invalidCommand
    }
    let fields = command.split(separator: ":", omittingEmptySubsequences: false)
    guard fields.count == 2, fields[0] == "log",
          let cursor = UInt64(fields[1]), cursor <= UInt64(UInt32.max),
          fields[1] == "0" || !fields[1].hasPrefix("0") else {
      throw JetpackDiagnosticError.invalidCommand
    }
    _ = cursor
    return true
  }
}

struct JetpackDiagnosticCollector: Sendable {
  private(set) var records: [JetpackDiagnosticRecord] = []
  private(set) var frozenEnd: UInt32?
  private(set) var cursor: UInt32 = 0
  private(set) var isComplete = false

  mutating func begin() -> String {
    self = Self()
    return JetpackDiagnosticProtocol.command(cursor: 0)
  }

  mutating func accept(_ page: JetpackDiagnosticPage, for requestedCursor: UInt32) throws -> String? {
    guard !isComplete else { throw JetpackDiagnosticError.staleResponse }
    if frozenEnd == nil {
      guard requestedCursor == 0, page.first >= 1 else { throw JetpackDiagnosticError.staleResponse }
      frozenEnd = page.end
      cursor = page.first
    }
    guard let frozenEnd, page.end >= frozenEnd, page.first == cursor else {
      throw JetpackDiagnosticError.staleResponse
    }
    guard page.next >= page.first else { throw JetpackDiagnosticError.malformedResponse }
    let remaining = frozenEnd >= page.first ? frozenEnd - page.first : 0
    let count = min(UInt32(page.records.count), remaining)
    guard records.count + Int(count) <= 100 else { throw JetpackDiagnosticError.tooManyRecords }
    records.append(contentsOf: page.records.prefix(Int(count)).enumerated().map { index, record in
      record.withSequence(page.first + UInt32(index))
    })
    cursor = page.first + count
    if cursor >= frozenEnd {
      isComplete = true
      return nil
    }
    guard page.next > page.first, page.next <= page.end else {
      throw JetpackDiagnosticError.staleResponse
    }
    cursor = page.next
    return JetpackDiagnosticProtocol.command(cursor: cursor)
  }
}
