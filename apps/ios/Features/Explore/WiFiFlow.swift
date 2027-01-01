import Foundation

import Observation

enum LocalTrustStatus: Equatable {
  case open
  case waiting(String)
  case saved
  case trusted
  case error
  case off

  static func parse(_ report: String) -> Self? {
    let fields = report.prefix { !$0.isNewline }.split(separator: " ")
    let trustFields = fields.filter { $0.hasPrefix("lt:") }
    guard trustFields.count == 1, let field = trustFields.first else { return nil }
    switch field {
    case "lt:open": return .open
    case "lt:saved": return .saved
    case "lt:trusted": return .trusted
    case "lt:error": return .error
    case "lt:off": return .off
    default:
      guard field.hasPrefix("lt:wait:"), field.count == 14 else { return nil }
      let code = field.dropFirst(8)
      return code.utf8.allSatisfy { (48...57).contains($0) } ? .waiting(String(code)) : nil
    }
  }
}

struct LocalTrustCredential: Codable, Equatable, Sendable {
  let id: String
  let secret: String

  init?(id: String, secret: String) {
    let hex = CharacterSet(charactersIn: "0123456789ABCDEF")
    guard id.count == 8, secret.count == 64,
          id.unicodeScalars.allSatisfy(hex.contains),
          secret.unicodeScalars.allSatisfy(hex.contains) else { return nil }
    self.id = id
    self.secret = secret
  }

  var deviceName: String { "PROV_JPT" + id }
  var command: String { "trust:\(id):\(secret)" }
}

struct LocalTrustFlow {
  enum Phase: Equatable {
    case idle, sending, polling, waiting(String), saved, trusted, failed, ambiguous, cancelled
  }

  private(set) var credential: LocalTrustCredential?
  private(set) var phase: Phase = .idle
  var isTrusted: Bool { phase == .trusted }
  private var enrollmentQueued = false
  private var awaitingPhysicalDecision = false
  var interruptedEnrollment: LocalTrustCredential? {
    guard enrollmentQueued else { return nil }
    switch phase {
    case .polling, .waiting: return credential
    default: return nil
    }
  }

  func recoveryKey(stage: BenchDiagnosticStage, category: BenchDiagnosticErrorCategory) -> LocalTrustCredential? {
    if stage == .timeout && category == .timeout { return interruptedEnrollment }
    guard category == .transport || category == .linkFailure,
          stage == .disconnect || stage == .firstStatusReply else { return nil }
    return interruptedEnrollment
  }

  init(credential: LocalTrustCredential? = nil) {
    self.credential = credential
  }

  mutating func begin(_ credential: LocalTrustCredential, report: String) -> String? {
    guard LocalTrustStatus.parse(report) == .open, phase == .idle else { return nil }
    self.credential = credential
    phase = .sending
    return credential.command
  }

  @discardableResult mutating func acceptReply(_ reply: String?) -> LocalTrustCredential? {
    guard phase == .sending else { return nil }
    switch reply {
    case "QUEUED":
      enrollmentQueued = true
      phase = .polling
    case "ERR", "BUSY":
      let rejected = credential
      credential = nil
      phase = .failed
      return rejected
    default: phase = .ambiguous
    }
    return nil
  }

  @discardableResult mutating func resume(report: String) -> LocalTrustStatus? {
    guard let status = LocalTrustStatus.parse(report) else { return nil }
    if [.saved, .trusted, .error, .off].contains(status) { enrollmentQueued = false }
    switch status {
    case .open where awaitingPhysicalDecision:
      credential = nil
      enrollmentQueued = false
      phase = .cancelled
    case .open: if phase == .ambiguous { phase = .sending }
    case .waiting(let code):
      awaitingPhysicalDecision = awaitingPhysicalDecision || enrollmentQueued
      phase = .waiting(code)
      return status
    case .saved: phase = .saved
    case .trusted: phase = credential == nil ? .failed : .trusted
    case .error, .off:
      if status == .error && awaitingPhysicalDecision { credential = nil }
      phase = .failed
    }
    awaitingPhysicalDecision = false
    return status
  }

  mutating func cancel() -> String? {
    guard [.sending, .polling, .ambiguous].contains(phase) || {
      if case .waiting = phase { return true }
      return false
    }() else { return nil }
    enrollmentQueued = false
    phase = .cancelled
    return "tstop"
  }

  mutating func disconnect() {
    awaitingPhysicalDecision = false
    enrollmentQueued = false
    if phase == .trusted { phase = .idle }
  }
}

struct LocalTrustRestartReconnect {
  enum Phase: Equatable { case idle, waiting, discovering, connecting, trusted, failed }

  let grace: Duration = .seconds(5)
  let discoveryTimeoutSeconds: Double = 15
  let retryDelay: Duration = .seconds(2)
  private let maxAttempts: Int
  private(set) var phase: Phase = .idle
  private(set) var credential: LocalTrustCredential?
  private var generation = 0
  private var attempts = 0

  init(maxAttempts: Int = 3) {
    self.maxAttempts = max(1, maxAttempts)
  }

  mutating func schedule(_ credential: LocalTrustCredential) -> Int {
    generation += 1
    attempts = 0
    self.credential = credential
    phase = .waiting
    return generation
  }

  mutating func beginDiscovery(_ token: Int) -> Bool {
    guard token == generation, credential != nil, attempts < maxAttempts,
          phase == .waiting else { return false }
    attempts += 1
    phase = .discovering
    return true
  }

  mutating func select(from names: [String], token: Int) -> LocalTrustCredential? {
    guard token == generation, phase == .discovering, let credential,
          names.filter({ $0 == credential.deviceName }).count == 1 else { return nil }
    phase = .connecting
    return credential
  }

  mutating func authenticate(security: Int, session: Bool, report: String, token: Int) -> Bool {
    guard token == generation, phase == .connecting, security == 2, session,
          LocalTrustStatus.parse(report) == .trusted else { return false }
    phase = .trusted
    return true
  }

  mutating func retry(_ token: Int) -> Duration? {
    guard token == generation, credential != nil, attempts < maxAttempts else {
      if token == generation { phase = .failed }
      return nil
    }
    phase = .waiting
    return retryDelay
  }

  mutating func cancel() {
    generation += 1
    attempts = 0
    credential = nil
    phase = .idle
  }
}

// Scene-local only. A matching advertisement selects a candidate, never authorizes it.
@MainActor @Observable final class BenchReconnect {
  private var entry: (name: String, proof: String, deadline: ContinuousClock.Instant)?
  private var verified = false
  var deadline: ContinuousClock.Instant? { entry?.deadline }

  func begin(_ name: String, _ proof: String, now: ContinuousClock.Instant = .now) {
    clear()
    guard WiFiFlow.device(name), WiFiFlow.newCode(proof) else { return }
    entry = (name, proof, now + .seconds(900))
  }
  func confirm(_ status: String) {
    let fields = status.prefix { !$0.isNewline }.split(separator: " ")
    guard fields.contains("setup:0") || fields.contains("setup:1") else { clear(); return }
    verified = entry != nil
  }
  func retry() { verified = false }
  func endAttempt() { if !verified { clear() } }
  func enterBackground() { endAttempt() }
  func clear() { entry = nil; verified = false }
  func code(for name: String, among names: [String], now: ContinuousClock.Instant = .now) -> String? {
    guard verified, let entry, now < entry.deadline, name == entry.name,
          names.filter({ $0 == name }).count == 1 else { return nil }
    return entry.proof
  }
}

struct BenchQueue<Action> {
  private var running = false
  private var pending: Action?
  private(set) var busy = false
  mutating func start(_ action: Action?) -> Bool {
    guard !busy else { return false }
    busy = action != nil
    if running { pending = action; return false }
    running = true
    return true
  }
  mutating func finish() -> Action? {
    defer { self = Self() }
    return pending
  }
}

struct BenchAutoEnrollment {
  private(set) var attempted = false

  func eligible(report: String, source: BenchPairingSource?, authenticated: Bool) -> Bool {
    !attempted && WiFiFlow.canAutomaticallyEnroll(
      report: report, source: source, authenticated: authenticated, attempted: false)
  }

  mutating func consume() -> Bool {
    guard !attempted else { return false }
    attempted = true
    return true
  }
}

enum BenchDiagnosticStage: String, CaseIterable, Hashable {
  case discovery
  case qr
  case manual
  case sdkConnection
  case secure2Session
  case metadata
  case firstStatusReply
  case timeout
  case disconnect
}

enum BenchDiagnosticErrorCategory: String, CaseIterable, Hashable {
  case unavailable
  case permission
  case timeout
  case transport
  case missingEndpoint
  case attributeFailure
  case linkFailure
  case rejected
  case invalidResponse
  case unknown
}

enum BenchPairingSource: String, Hashable {
  case qr
  case manual
  case reconnect
}

extension BenchPairingSource {
  var localizedLabel: String {
    switch self {
    case .qr: return String(localized: "QR input")
    case .manual: return String(localized: "Manual input")
    case .reconnect: return String(localized: "Reconnect")
    }
  }
}

enum BenchSDKFailure {
  case versionInfo
  case bleConnection
  case session
  case rejected
  case transport
  case invalidResponse
}

extension BenchSDKFailure {
  var diagnosticStage: BenchDiagnosticStage {
    switch self {
    case .versionInfo: return .metadata
    case .session: return .secure2Session
    case .bleConnection, .rejected, .transport, .invalidResponse: return .sdkConnection
    }
  }
}

extension BenchDiagnosticErrorCategory {
  static func sdk(_ failure: BenchSDKFailure, underlying: Error? = nil) -> Self {
    switch failure {
    case .versionInfo, .invalidResponse: return .invalidResponse
    case .bleConnection, .session: return .transport
    case .transport:
      guard let error = underlying as NSError? else { return .transport }
      switch error.domain {
      case "com.espressif.ble" where error.code == 1: return .missingEndpoint
      case "CBATTErrorDomain": return .attributeFailure
      case "CBErrorDomain": return .linkFailure
      default: return .transport
      }
    case .rejected: return .rejected
    }
  }
}

extension BenchDiagnosticStage {
  var localizedLabel: String {
    switch self {
    case .discovery: return String(localized: "Discovery")
    case .qr: return String(localized: "QR input")
    case .manual: return String(localized: "Manual input")
    case .sdkConnection: return String(localized: "SDK connection")
    case .secure2Session: return String(localized: "secure2 session")
    case .metadata: return String(localized: "Security metadata")
    case .firstStatusReply: return String(localized: "First status reply")
    case .timeout: return String(localized: "Timeout")
    case .disconnect: return String(localized: "Disconnected")
    }
  }
}

extension BenchDiagnosticErrorCategory {
  var localizedLabel: String {
    switch self {
    case .unavailable: return String(localized: "Unavailable")
    case .permission: return String(localized: "Permission denied")
    case .timeout: return String(localized: "Timeout")
    case .transport: return String(localized: "Transport failure")
    case .missingEndpoint: return String(localized: "Bluetooth channel not found")
    case .attributeFailure: return String(localized: "Bluetooth attribute error")
    case .linkFailure: return String(localized: "Core Bluetooth error")
    case .rejected: return String(localized: "Rejected")
    case .invalidResponse: return String(localized: "Invalid response")
    case .unknown: return String(localized: "Unknown")
    }
  }
}

enum BenchDiagnosticLog: String, CaseIterable {
  case discoveryStarted = "discovery started"
  case discoveryFailed = "discovery failed"
  case qrRead = "qr input received"
  case manualEntered = "manual input received"
  case sdkConnecting = "sdk connecting"
  case sdkConnected = "sdk connected"
  case sdkRejected = "sdk connection rejected"
  case secure2SessionFailed = "secure2 session rejected"
  case metadataFailed = "metadata rejected"
  case firstStatusReply = "first status reply received"
  case timeout = "pairing timeout"
  case disconnected = "peer disconnected"

  static var allowedMessages: Set<String> { Set(allCases.map(\.rawValue)) }
}

struct WiFiFlow {
  struct QRTarget: Equatable {
    let name: String
    let proof: String
  }

  static func scan(_ text: String, _ name: String) -> String? {
    guard device(name) else { return nil }
    let fields = text.split(separator: ":", omittingEmptySubsequences: false)
    guard fields.count == 3, fields[0] == "JP", fields[1] == name.suffix(4) else { return nil }
    let proof = String(fields[2])
    return newCode(proof) || code(proof) ? proof : nil
  }

  static func qrTarget(_ text: String) -> QRTarget? {
    let fields = text.split(separator: ":", omittingEmptySubsequences: false)
    guard fields.count == 3, fields[0] == "JP", fields[1].count == 4,
          fields[1].allSatisfy({ "0123456789ABCDEF".contains($0) }) else { return nil }
    let name = "PROV_JP" + fields[1]
    guard device(name), let proof = scan(text, name) else { return nil }
    return QRTarget(name: name, proof: proof)
  }

  static func qrMatch(_ target: QRTarget?, advertised: String?) -> String? {
    guard let target, advertised == target.name else { return nil }
    return target.proof
  }

  static func manual(_ text: String, _ name: String) -> String? {
    guard device(name) else { return nil }
    guard text.utf8.allSatisfy({ $0 < 128 }) else { return nil }
    let upper = text.uppercased()
    if code(upper) || newCode(upper) { return upper }
    guard upper.utf8.count == 9, upper.utf8.dropFirst(4).first == 32 else { return nil }
    let compact = upper.replacingOccurrences(of: " ", with: "")
    return newCode(compact) ? compact : nil
  }
  enum Step { case idle, searching, devices, connecting, networks, sending, success, failed }
  private(set) var step = Step.idle
  func screen(replaying: Bool) -> Step { step == .sending && replaying ? .networks : step }

  func canManageSavedTrusts(restarting: Bool) -> Bool {
    guard !restarting else { return false }
    switch step {
    case .idle, .failed, .devices, .networks, .success: return true
    case .searching, .connecting, .sending: return false
    }
  }

  func canRemember(report: String, authenticated: Bool, busy: Bool) -> Bool {
    guard (step == .networks || step == .success) && !busy && authenticated else { return false }
    let fields = report.prefix { !$0.isNewline }.split(separator: " ")
    let legacyConfigured = fields.contains("setup:0") && fields.contains("wc:1")
    return (legacyConfigured && Self.pairing(report)?.active != true && LocalTrustStatus.parse(report) == .open) ||
      Self.canAutomaticallyEnroll(report: report, source: diagnosticSource,
                                  authenticated: authenticated, attempted: false)
  }

  static func canAutomaticallyEnroll(
    report: String,
    source: BenchPairingSource?,
    authenticated: Bool,
    attempted: Bool
  ) -> Bool {
    guard !attempted, authenticated, source == .qr || source == .manual else { return false }
    let fields = report.prefix { !$0.isNewline }.split(separator: " ")
    let configured = fields.contains("setup:0") && fields.contains("wc:1")
    let newFirmware = fields.contains("setup:1") && fields.contains("wc:0")
    return (configured || newFirmware) && Self.pairing(report)?.active != true &&
      LocalTrustStatus.parse(report) == .open
  }
  mutating func canSendReplay(sessionActive: Bool, command: String?) -> Bool {
    guard sessionActive, command != nil else {
      fail(.disconnect, category: .transport)
      return false
    }
    return true
  }
  private(set) var diagnosticStage: BenchDiagnosticStage?
  private(set) var diagnosticSource: BenchPairingSource?
  private(set) var diagnosticFailureStage: BenchDiagnosticStage?
  private(set) var diagnosticErrorCategory: BenchDiagnosticErrorCategory?
  private var attributeCode: UInt8?
  var diagnosticLabel: String? {
    guard let label = diagnosticErrorCategory?.localizedLabel else { return nil }
    guard let attributeCode else { return label }
    return label + String(format: " (ATT 0x%02X)", Int(attributeCode))
  }
  private(set) var diagnosticTimeoutOperation: String?
  private var generation = 0
  static func acceptsDiscovery(_ name: String, advertised: String?) -> Bool {
    advertised == name && (device(name) || trustedDevice(name))
  }
  static func device(_ name: String) -> Bool {
    name.hasPrefix("PROV_JP") && name.count == 11 && name.suffix(4).allSatisfy { "0123456789ABCDEF".contains($0) }
  }
  static func trustedDevice(_ name: String) -> Bool {
    name.hasPrefix("PROV_JPT") && name.count == 16
      && name.suffix(8).allSatisfy { "0123456789ABCDEF".contains($0) }
  }
  static func code(_ proof: String) -> Bool {
    proof.count == 12 && proof.allSatisfy { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }
  }
  static func newCode(_ proof: String) -> Bool {
    proof.count == 8 && proof.allSatisfy { $0.isASCII && $0.isUppercase && $0.isLetter }
  }
  static func secure(_ version: Int?, _ capabilities: [String]?) -> Bool {
    guard let capabilities else { return false }
    return version == 2 && !capabilities.contains("no_pop") && !capabilities.contains("no_sec")
  }
  static func valid(_ name: String, _ password: String) -> Bool {
    (1...32).contains(name.utf8.count) && (8...63).contains(password.utf8.count)
      && !name.utf8.contains(0) && !password.utf8.contains(0)
  }
  mutating func begin(_ target: Step) -> Int {
    if target == .searching {
      diagnosticFailureStage = nil
      diagnosticErrorCategory = nil
      attributeCode = nil
      diagnosticSource = nil
      diagnosticTimeoutOperation = nil
    }
    generation += 1
    step = target
    return generation
  }
  mutating func receive(_ token: Int, _ target: Step) -> Bool {
    guard generation == token else { return false }
    _ = begin(target)
    return true
  }
  enum PairState: String {
    case idle, connecting, lookup, compare, signing, cancelling, cancelled, failed, expired, proof
    var canStart: Bool { [.idle, .cancelled, .failed, .expired].contains(self) }
    var canStop: Bool { [.connecting, .lookup, .compare].contains(self) }
    var active: Bool { !canStart && self != .proof }
  }
  static func pairing(_ report: String) -> PairState? {
    let fields = report.prefix { !$0.isNewline }.split(separator: " ")
    guard fields.contains("setup:0"), fields.contains("wc:1"), fields.contains("pc:1") else { return nil }
    let states = fields.filter { $0.hasPrefix("ps:") }
    guard states.count == 1 else { return nil }
    return PairState(rawValue: String(states[0].dropFirst(3)))
  }
  func permits(_ command: String, report: String = "") -> Bool {
    guard step == .networks || step == .success else { return false }
    guard LocalTrustStatus.parse(report) != .saved else { return false }
    let pairing = Self.pairing(report)
    if command == "pstop" { return pairing?.canStop == true }
    if pairing?.active == true { return command == "status" }
    if command.hasPrefix("pair:") {
      return pairing?.canStart == true && command.utf8.count == 15 && command.utf8.dropFirst(5).allSatisfy { (48...57).contains($0) }
    }
    return ["status", "sim", "ride", "pause", "resume", "stop", "gps", "won", "woff"].contains(command)
  }
  mutating func cancel() { _ = begin(.idle) }

  mutating func mark(_ stage: BenchDiagnosticStage) {
    diagnosticStage = stage
  }

  mutating func markSource(_ source: BenchPairingSource) {
    diagnosticSource = source
  }

  mutating func fail(_ stage: BenchDiagnosticStage, category: BenchDiagnosticErrorCategory,
                     operation: String? = nil, underlying: Error? = nil) {
    guard diagnosticFailureStage == nil else { return }
    mark(stage)
    diagnosticFailureStage = stage
    diagnosticErrorCategory = category
    if category == .attributeFailure, let error = underlying as NSError?, error.domain == "CBATTErrorDomain" {
      attributeCode = UInt8(exactly: error.code)
    }
    switch operation {
    case "status", "discovery", "SDK connection", "provision", "GPX replay", "control":
      diagnosticTimeoutOperation = operation
    default: diagnosticTimeoutOperation = nil
    }
    _ = begin(.failed)
  }
}
