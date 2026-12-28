import Foundation

enum GPXReplayError: Error, Equatable {
  case invalidXML
  case unsafeXML
  case missingTimestamp
  case invalidCoordinates
  case timestampsNotIncreasing
  case discontinuousTrack
  case tooManyPoints
  case tooManyCells
  case trackTooLong
  case trackTooShort
}

enum ReplayTransferError: Error, Equatable {
  case unexpectedResponse
  case rejected
  case recoveryRequired
}

struct ReplayPoint: Equatable, Sendable {
  let milliseconds: UInt32
  let x, y: Float
  let millimeters: UInt32
  let scale: Float
  let gap: Bool
}

struct ReplayCell: Equatable, Hashable, Sendable {
  let milliseconds: UInt32
  let q, r: Int32
}

struct ReplayPayload: Sendable {
  let points: [ReplayPoint]
  let sparks: [ReplayCell]
  let sectors: [ReplayCell]
  let data: Data
  let crc32: UInt32

  var crcHex: String { String(format: "%08x", crc32) }

  func requestLines(chunkSize: Int = 64) -> [String] {
    precondition((1...64).contains(chunkSize))
    var lines = ["b:\(points.count):\(sparks.count):\(sectors.count):\(crcHex)"]
    var offset = 0
    while offset < data.count {
      let end = min(offset + chunkSize, data.count)
      lines.append("d:\(offset):\(data[offset..<end].map { String(format: "%02x", $0) }.joined())")
      offset = end
    }
    lines.append("e")
    return lines
  }
}

struct ReplayTransfer {
  private var confirmedBytes: UInt32 = 0
  var progress: Double {
    guard totalBytes > 0 else { return 0 }
    // Reserve the final percent for Jetpack's validation reply.
    return min(isComplete ? 1 : 0.99, Double(confirmedBytes) / Double(totalBytes))
  }
  static let maxSafeRetries = 3

  private struct Command {
    let request: String
    let receivedBytes: UInt32
  }

  private enum State: Equatable {
    case idle
    case waitingForQueue
    case waitingForPoll
    case complete
  }

  private var commands: [Command]
  private var index = 0
  private var state: State = .idle
  private var cancelled = false
  private var aborting = false
  private var safeRetryCount = 0
  let totalBytes: Int

  var expectedReceivedBytes: UInt32 {
    commands[safe: index]?.receivedBytes ?? 0
  }

  var isComplete: Bool { if case .complete = state { true } else { false } }
  var isCancelled: Bool { cancelled && isComplete }

  init(payload: ReplayPayload, chunkSize: Int = 64) {
    precondition((1...64).contains(chunkSize))
    totalBytes = payload.data.count
    var commands = [Command(request: "b:\(payload.points.count):\(payload.sparks.count):\(payload.sectors.count):\(payload.crcHex)", receivedBytes: 0)]
    var offset = 0
    while offset < payload.data.count {
      let end = min(offset + chunkSize, payload.data.count)
      let hex = payload.data[offset..<end].map { String(format: "%02x", $0) }.joined()
      commands.append(Command(request: "d:\(offset):\(hex)", receivedBytes: UInt32(end)))
      offset = end
    }
    commands.append(Command(request: "e", receivedBytes: UInt32(payload.data.count)))
    self.commands = commands
  }

  mutating func start() -> String? {
    guard state == .idle else { return nil }
    state = .waitingForQueue
    return commands.first?.request
  }

  mutating func cancel() { cancelled = true }

  mutating func receive(_ response: BenchReplayResponse) throws -> String? {
    guard case .waitingForQueue = state else {
      if case .waitingForPoll = state { return try receivePoll(response) }
      throw ReplayTransferError.unexpectedResponse
    }
    switch response {
    case .queued:
      safeRetryCount = 0
      state = .waitingForPoll
      return "?"
    case .busy:
      try retrySafely()
      return commands[index].request
    default:
      throw response.error
    }
  }

  private mutating func receivePoll(_ response: BenchReplayResponse) throws -> String? {
    switch response {
    case .wait:
      try retrySafely()
      return "?"
    case .busy:
      try retrySafely()
      return "?"
    case let .ok(received):
      guard received == expectedReceivedBytes else { throw ReplayTransferError.rejected }
      confirmedBytes = received
      safeRetryCount = 0
      if cancelled && !aborting {
        return abortAfterCompletedRequest()
      }
      if index == commands.count - 1 {
        state = .complete
        return nil
      }
      index += 1
      state = .waitingForQueue
      return commands[index].request
    default:
      throw response.error
    }
  }

  mutating func abortAfterCompletedRequest() -> String? {
    guard !isComplete, !aborting else { return nil }
    cancelled = true
    aborting = true
    safeRetryCount = 0
    commands = [Command(request: "x", receivedBytes: 0)]
    index = 0
    state = .waitingForQueue
    return "x"
  }

  private mutating func retrySafely() throws {
    safeRetryCount += 1
    guard safeRetryCount <= Self.maxSafeRetries else {
      throw ReplayTransferError.recoveryRequired
    }
  }
}

private extension BenchReplayResponse {
  var error: ReplayTransferError {
    switch self {
    case .busy, .error: return .rejected
    default: return .unexpectedResponse
    }
  }
}

private extension Array {
  subscript(safe index: Index) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}

enum BenchReplayResponse: Equatable {
  case queued
  case busy
  case ok(UInt32)
  case wait
  case error

  init?(_ text: String) {
    switch text {
    case "QUEUED": self = .queued
    case "BUSY": self = .busy
    case "WAIT": self = .wait
    case "ERR": self = .error
    default:
      guard text.hasPrefix("OK:"),
        let value = UInt32(text.dropFirst(3)), String(value) == String(text.dropFirst(3))
      else { return nil }
      self = .ok(value)
    }
  }
}

enum GPXReplay {
  private static let earthRadius = 6_371_008.8
  private static let cellsPerDegree = 121_976.0
  private static let hexHeight = sqrt(0.75)
  private static let originLatitude = 53.21938073
  private static let originLongitude = 6.56821468
  private static let normals = (0..<6).map { i in
    (cos(Double(i) * .pi / 3), sin(Double(i) * .pi / 3))
  }

  static func parse(_ data: Data) throws -> ReplayPayload {
    guard data.count <= 10 * 1024 * 1024 else { throw GPXReplayError.invalidXML }
    let text = String(decoding: data, as: UTF8.self).uppercased()
    guard !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"),
      !text.contains("SYSTEM"), !text.contains("PUBLIC") else { throw GPXReplayError.unsafeXML }
    let parser = XMLParser(data: data)
    let delegate = GPXParserDelegate()
    parser.delegate = delegate
    parser.shouldResolveExternalEntities = false
    guard parser.parse(), !delegate.failed else { throw GPXReplayError.invalidXML }
    return try encode(delegate.segments)
  }

  private static func encode(_ segments: [[RawPoint]]) throws -> ReplayPayload {
    var points = [ReplayPoint]()
    var sparkTimes = [CellKey: (time: UInt32, order: Int)]()
    var sectorTimes = [CellKey: (time: UInt32, order: Int)]()
    var distance = 0.0
    var start: Date?
    var offsetX = 0.0
    var offsetY = 0.0
    var previousRaw: RawPoint?

    for segment in segments {
      for (index, raw) in segment.enumerated() {
        guard (-85...85).contains(raw.latitude), (-180...180).contains(raw.longitude) else {
          throw GPXReplayError.invalidCoordinates
        }
        guard let stamp = raw.time else { throw GPXReplayError.missingTimestamp }
        if start == nil {
          start = stamp
          let initial = project(raw.latitude, raw.longitude)
          let latticeY = (initial.y / (8 * hexHeight)).rounded(.toNearestOrEven) * 8
          offsetY = latticeY
          offsetX = ((initial.x - latticeY / 2) / 8).rounded(.toNearestOrEven) * 8 + latticeY / 2
        }
        guard let start else { throw GPXReplayError.missingTimestamp }
        let elapsed = (stamp.timeIntervalSince(start) * 1000).rounded(.toNearestOrEven)
        guard elapsed >= 0 else { throw GPXReplayError.timestampsNotIncreasing }
        guard elapsed <= 86_400_000 else { throw GPXReplayError.trackTooLong }
        var milliseconds = UInt32(elapsed)
        guard points.count < 2200 else { throw GPXReplayError.tooManyPoints }
        if let prior = points.last, milliseconds <= prior.milliseconds {
          throw GPXReplayError.timestampsNotIncreasing
        }

        let projected = project(raw.latitude, raw.longitude)
        var x = projected.x - offsetX
        var y = projected.y - offsetY * hexHeight
        guard max(abs(x), abs(y)) <= 500 else { throw GPXReplayError.trackTooLong }
        let gap = index == 0 || (points.last.map { milliseconds - $0.milliseconds > 5_000 } ?? false)
        var segmentStartTime = milliseconds
        var segmentStartX = x
        var segmentStartY = y

        if !gap, let priorRaw = previousRaw, let prior = points.last {
          let step = haversine(priorRaw, raw)
          let previous = project(priorRaw.latitude, priorRaw.longitude)
          segmentStartX = previous.x - offsetX
          segmentStartY = previous.y - offsetY * hexHeight
          guard abs(x - segmentStartX) <= 2, abs(y - segmentStartY) <= 2 else {
            throw GPXReplayError.discontinuousTrack
          }
          if distance + step >= 10_000 {
            guard step > 0 else { throw GPXReplayError.trackTooShort }
            let fraction = (10_000 - distance) / step
            milliseconds = prior.milliseconds + UInt32(max(1, (fraction * Double(milliseconds - prior.milliseconds)).rounded(.toNearestOrEven)))
            x = segmentStartX + fraction * (x - segmentStartX)
            y = segmentStartY + fraction * (y - segmentStartY)
            distance = 10_000
          } else {
            distance += step
          }
          segmentStartTime = prior.milliseconds
        }

        let point = ReplayPoint(
          milliseconds: milliseconds, x: Float(x), y: Float(y),
          millimeters: UInt32((distance * 1000).rounded(.toNearestOrEven)) | (gap ? 0x80000000 : 0),
          scale: Float(2 * .pi * earthRadius * cos(raw.latitude * .pi / 180) / cellsPerDegree), gap: gap)
        points.append(point)
        let t = segmentStartTime
        for (cell, entry) in touched((segmentStartX, segmentStartY), (x, y), scale: 1) where sparkTimes[cell] == nil {
          sparkTimes[cell] = (t + UInt32((Double(milliseconds - t) * entry).rounded(.toNearestOrEven)), sparkTimes.count)
        }
        for (cell, entry) in touched((segmentStartX, segmentStartY), (x, y), scale: 8) where sectorTimes[cell] == nil {
          sectorTimes[cell] = (t + UInt32((Double(milliseconds - t) * entry).rounded(.toNearestOrEven)), sectorTimes.count)
        }
        previousRaw = raw
        if distance == 10_000 {
          guard sparkTimes.count + sectorTimes.count <= 512 else { throw GPXReplayError.tooManyCells }
          return makePayload(points: points, sparkTimes: sparkTimes, sectorTimes: sectorTimes)
        }
      }
    }
    throw GPXReplayError.trackTooShort
  }

  // Keep row order for simultaneous contacts, matching the USB encoder.
  private static func touched(_ a: (Double, Double), _ b: (Double, Double), scale: Double) -> [(CellKey, Double)] {
    let x0 = a.0 / scale, y0 = a.1 / scale, x1 = b.0 / scale, y1 = b.1 / scale
    let r0 = Int(floor(min(y0, y1) / hexHeight)) - 1
    let r1 = Int(ceil(max(y0, y1) / hexHeight)) + 1
    var result: [(CellKey, Double)] = []
    for r in r0...r1 {
      let q0 = Int(floor(min(x0, x1) - Double(r) / 2)) - 1
      let q1 = Int(ceil(max(x0, x1) - Double(r) / 2)) + 1
      for q in q0...q1 {
        let center = (Double(q) + Double(r) / 2, Double(r) * hexHeight)
        var low = 0.0, high = 1.0
        for (nx, ny) in normals {
          let gap = 0.5 + 1e-10 - (x0 - center.0) * nx - (y0 - center.1) * ny
          let slope = (x1 - x0) * nx + (y1 - y0) * ny
          if abs(slope) < 1e-12 {
            if gap < 0 { high = -1; break }
          } else if slope > 0 { high = min(high, gap / slope) } else { low = max(low, gap / slope) }
          if low > high { break }
        }
        if low <= high { result.append((CellKey(q: q, r: r), low)) }
      }
    }
    return result
  }

  private static func project(_ latitude: Double, _ longitude: Double) -> (x: Double, y: Double) {
    let phi = latitude * .pi / 180
    return ((longitude - originLongitude) * cellsPerDegree / 360,
      (asinh(tan(originLatitude * .pi / 180)) - asinh(tan(phi))) * cellsPerDegree / (2 * .pi))
  }

  private static func haversine(_ a: RawPoint, _ b: RawPoint) -> Double {
    let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
    let dp = (b.latitude - a.latitude) * .pi / 180
    let dl = (b.longitude - a.longitude) * .pi / 180
    let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
    return 2 * earthRadius * asin(sqrt(min(1, h)))
  }

  private static func makePayload(points: [ReplayPoint], sparkTimes: [CellKey: (time: UInt32, order: Int)], sectorTimes: [CellKey: (time: UInt32, order: Int)]) -> ReplayPayload {
    let sparks = sparkTimes.sorted { $0.value.time == $1.value.time ? $0.value.order < $1.value.order : $0.value.time < $1.value.time }.map { ReplayCell(milliseconds: $0.value.time, q: Int32($0.key.q), r: Int32($0.key.r)) }
    let sectors = sectorTimes.sorted { $0.value.time == $1.value.time ? $0.value.order < $1.value.order : $0.value.time < $1.value.time }.map { ReplayCell(milliseconds: $0.value.time, q: Int32($0.key.q), r: Int32($0.key.r)) }
    var data = Data(capacity: points.count * 20 + (sparks.count + sectors.count) * 12)
    for point in points {
      append(&data, point.milliseconds); append(&data, point.x); append(&data, point.y); append(&data, point.millimeters); append(&data, point.scale)
    }
    for cell in sparks + sectors { append(&data, cell.milliseconds); append(&data, cell.q); append(&data, cell.r) }
    let checksum = crc32(data)
    return ReplayPayload(points: points, sparks: sparks, sectors: sectors, data: data, crc32: checksum)
  }

  private static func append(_ data: inout Data, _ value: UInt32) {
    var value = value.littleEndian
    withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
  }

  private static func append(_ data: inout Data, _ value: Int32) {
    var value = value.littleEndian
    withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
  }

  private static func append(_ data: inout Data, _ value: Float) {
    append(&data, value.bitPattern)
  }

  private static func crc32(_ data: Data) -> UInt32 {
    var sum: UInt32 = ~0
    for byte in data { sum ^= UInt32(byte); for _ in 0..<8 { sum = (sum >> 1) ^ ((sum & 1) == 1 ? 0xedb88320 : 0) } }
    return ~sum
  }

  private struct CellKey: Hashable { let q, r: Int }
  private struct RawPoint { let latitude, longitude: Double; let time: Date? }

  private final class GPXParserDelegate: NSObject, XMLParserDelegate {
    var segments: [[RawPoint]] = []
    private var current = [RawPoint]()
    private var point: (lat: Double, lon: Double)?
    private var text = ""
    private var inTime = false
    fileprivate var failed = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
      let name = name.split(separator: ":").last.map(String.init) ?? name
      if name == "trkseg" { current = [] }
      if name == "trkpt" {
        guard let lat = Double(attributeDict["lat"] ?? ""), let lon = Double(attributeDict["lon"] ?? "") else { failed = true; return }
        point = (lat, lon)
        text = ""
      }
      if name == "time" { inTime = true; text = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if inTime { text += string } }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
      let name = name.split(separator: ":").last.map(String.init) ?? name
      if name == "time" { inTime = false }
      if name == "trkpt" {
        let timestamp = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = ISO8601DateFormatter.jetpack.date(from: timestamp)
          ?? ISO8601DateFormatter.plain.date(from: timestamp)
        current.append(RawPoint(latitude: point?.lat ?? .nan, longitude: point?.lon ?? .nan, time: date))
        point = nil
      }
      if name == "trkseg" { segments.append(current); current = [] }
    }

    func parser(_ parser: XMLParser, foundSkippedEntity name: String) { failed = true }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
      failed = true
      return nil
    }
  }
}

private extension ISO8601DateFormatter {
  static let jetpack: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()
  static let plain: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()
}
