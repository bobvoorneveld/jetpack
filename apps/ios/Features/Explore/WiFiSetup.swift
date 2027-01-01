#if os(iOS) && DEBUG
import SwiftUI
import Combine
import ESPProvision
import CoreBluetooth
import VisionKit
import AVFoundation
import UniformTypeIdentifiers
import os.log
import Security

private struct LocalTrustKeychain {
  private let service = "com.jetpack.debug.local-trust"

  func credentials() -> [LocalTrustCredential] {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrSynchronizable: kCFBooleanFalse as Any,
      kSecReturnAttributes: true,
      kSecReturnData: true,
      kSecMatchLimit: kSecMatchLimitAll
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let items = result as? [[CFString: Any]] else { return [] }
    return items.compactMap { item in
      guard let id = item[kSecAttrAccount] as? String,
            let data = item[kSecValueData] as? Data,
            let secret = String(data: data, encoding: .ascii) else { return nil }
      return LocalTrustCredential(id: id, secret: secret)
    }
  }

  func create() -> LocalTrustCredential? {
    var idBytes = [UInt8](repeating: 0, count: 4)
    var secretBytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, idBytes.count, &idBytes) == errSecSuccess,
          SecRandomCopyBytes(kSecRandomDefault, secretBytes.count, &secretBytes) == errSecSuccess,
          let credential = LocalTrustCredential(id: Self.hex(idBytes), secret: Self.hex(secretBytes)) else {
      return nil
    }
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: credential.id,
      kSecAttrSynchronizable: kCFBooleanFalse as Any,
      kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      kSecValueData: Data(credential.secret.utf8)
    ]
    return SecItemAdd(query as CFDictionary, nil) == errSecSuccess ? credential : nil
  }

  func remove(_ credential: LocalTrustCredential) -> Bool {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: credential.id,
      kSecAttrSynchronizable: kCFBooleanFalse as Any
    ]
    let status = SecItemDelete(query as CFDictionary)
    return status == errSecSuccess || status == errSecItemNotFound
  }

  private static func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined()
  }
}

// Keep one outstanding SDK operation: encrypted requests share session state.
@MainActor private final class BenchLink: ObservableObject {
  @Published var flow = WiFiFlow()
  @Published var devices: [ESPDevice] = []
  @Published var report = ""
  @Published var pairRejected = false
  var pairing: WiFiFlow.PairState? { WiFiFlow.pairing(report) }
  @Published var replayProgress = 0.0
  @Published var replayLoaded = false
  @Published var replayError = ""
  @Published var replaying = false
  @Published private(set) var trust = LocalTrustFlow()
  @Published private(set) var savedTrusts: [LocalTrustCredential] = []
  @Published var trustMessage = ""
  @Published private(set) var restartMessage = ""
  @Published private(set) var statusReady = false
  @Published private(set) var diagnosticRecords: [JetpackDiagnosticRecord] = []
  @Published private(set) var diagnosticsLoaded = false
  @Published private(set) var diagnosticsFetching = false
  @Published private(set) var diagnosticsError = ""
  @Published private var queue = BenchQueue<() -> Void>()
  var busy: Bool { queue.busy }
  private var peer: ESPDevice?
  private var attempt: BenchReconnect?
  private let manager = ESPProvisionManager.shared
  private var replayTransfer: ReplayTransfer?
  private var replayRequestInFlight = false
  private var replayFailureMessage: String?
  private var statusLogged = false
  private var requiresSavedTrust = false
  private var explicitSource: BenchPairingSource?
  private var automaticEnrollment = BenchAutoEnrollment()
  private var qrTarget: WiFiFlow.QRTarget?
  private var rejectedTrustIDs: Set<String> = []
  private var trustTimeout: Task<Void, Never>?
  private var diagnosticsTimeout: Task<Void, Never>?
  private var diagnosticsRequestToken = 0
  private var diagnosticsCollector: JetpackDiagnosticCollector?
  private var restartTask: Task<Void, Never>?
  private var restart = LocalTrustRestartReconnect()
  private var restartToken: Int?
  private let trustStore = LocalTrustKeychain()
  private let diagnosticLogger = Logger(subsystem: "com.jetpack.debug", category: "ble-diagnostic")

  init() {
    manager.enableLogs(false)
    savedTrusts = trustStore.credentials()
  }

  var controlsAuthenticated: Bool { !requiresSavedTrust || trust.isTrusted }
  var diagnosticsAvailable: Bool {
    requiresSavedTrust && trust.isTrusted &&
      LocalTrustStatus.parse(report) == .trusted &&
      peer?.isSessionEstablished() == true
  }
  var trustPending: Bool {
    switch trust.phase {
    case .sending, .polling, .waiting, .saved: return true
    default: return false
    }
  }

  private func log(_ event: BenchDiagnosticLog) {
    diagnosticLogger.debug("\(event.rawValue, privacy: .public)")
  }

  var recoveringRestart: Bool { restartToken != nil }

  private func recoverInterruptedEnrollment() -> Bool {
    guard !requiresSavedTrust, let key = trust.interruptedEnrollment else { return false }
    // A missing acknowledgement is not proof of persistence. Verify on a fresh session.
    flow.cancel()
    trust = LocalTrustFlow()
    scheduleRestart(for: key)
    restartMessage = String(localized: "Checking whether Jetpack saved the pairing…")
    close(preserveRestart: true)
    return true
  }

  private func fail(_ stage: BenchDiagnosticStage, _ category: BenchDiagnosticErrorCategory, underlying: Error? = nil) {
    if let restartToken {
      retryRestart(restartToken)
      return
    }
    if trust.recoveryKey(stage: stage, category: category) != nil,
       recoverInterruptedEnrollment() { return }
    let alreadyFailed = flow.diagnosticFailureStage != nil
    flow.fail(stage, category: category, underlying: underlying)
    tearDownConnection()
    guard !alreadyFailed else { return }
    switch stage {
    case .discovery: log(.discoveryFailed)
    case .sdkConnection: log(.sdkRejected)
    case .secure2Session: log(.secure2SessionFailed)
    case .metadata: log(.metadataFailed)
    case .timeout: log(.timeout)
    case .disconnect: log(.disconnected)
    case .qr, .manual, .firstStatusReply: break
    }
  }

  private func tearDownConnection(cancelRestart: Bool = true) {
    if cancelRestart {
      restartTask?.cancel()
      restartTask = nil
      restart.cancel()
      restartToken = nil
    }
    trustTimeout?.cancel()
    trustTimeout = nil
    purgeDiagnostics()
    trust.disconnect()
    attempt?.endAttempt()
    attempt = nil
    let old = peer
    peer = nil
    manager.stopESPDevicesSearch()
    old?.proofOfPossession = nil
    old?.disconnect()
    devices = []
    statusReady = false
    statusLogged = false
    queue = .init()
    report = ""
    pairRejected = false
    replayProgress = 0; replayError = ""; replaying = false; replayTransfer = nil
    replayLoaded = false
    replayRequestInFlight = false; replayFailureMessage = nil
    requiresSavedTrust = false
    explicitSource = nil
    qrTarget = nil
    automaticEnrollment = BenchAutoEnrollment()
  }

  private func purgeDiagnostics() {
    diagnosticsTimeout?.cancel()
    diagnosticsTimeout = nil
    diagnosticsRequestToken += 1
    diagnosticsCollector = nil
    diagnosticRecords = []
    diagnosticsLoaded = false
    diagnosticsFetching = false
    diagnosticsError = ""
  }

  func close(failed: Bool = false, preserveRestart: Bool = false) {
    if failed {
      if flow.diagnosticFailureStage == nil {
        fail(flow.diagnosticStage ?? .disconnect, .unknown)
        return
      }
    } else if flow.step != .failed {
      flow.mark(.disconnect)
      log(.disconnected)
      flow.cancel()
    }
    tearDownConnection(cancelRestart: !preserveRestart)
  }

  private func begin(_ step: WiFiFlow.Step, seconds: Double = 15, operation: String) -> Int {
    let token = flow.begin(step)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self, self.flow.receive(token, .failed) else { return }
      if let restartToken = self.restartToken {
        self.retryRestart(restartToken)
        return
      }
      if operation == "status", self.recoverInterruptedEnrollment() { return }
      self.flow.fail(.timeout, category: .timeout, operation: operation)
      self.tearDownConnection()
      self.log(.timeout)
    }
    return token
  }

  private func advertisedDevices(_ list: [ESPDevice]?) -> [ESPDevice] {
    // The SDK may also return a cached peripheral name as a separate entry.
    (list ?? []).filter {
      WiFiFlow.acceptsDiscovery($0.name, advertised: $0.advertisementData?[CBAdvertisementDataLocalNameKey] as? String)
    }
  }

  func search(qrTarget: WiFiFlow.QRTarget? = nil, cache: BenchReconnect? = nil) {
    cancelRestart()
    self.qrTarget = qrTarget
    explicitSource = nil
    if trust.phase == .saved { trust = LocalTrustFlow() }
    manager.enableLogs(false)
    flow.mark(.discovery)
    log(.discoveryStarted)
    let token = begin(.searching, operation: "discovery")
    manager.searchESPDevices(devicePrefix: "PROV_JP", transport: .ble, security: .secure2) { [weak self] list, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, .devices) else { return }
        let advertised = self.advertisedDevices(list)
        self.devices = advertised.filter { device in
          guard let target = self.qrTarget else { return true }
          return WiFiFlow.qrMatch(target, advertised: device.name) != nil
        }
        if error != nil || self.devices.isEmpty {
          self.fail(.discovery, error == nil ? .unavailable : .transport)
          return
        }
        if let target = self.qrTarget, self.devices.count == 1, let device = self.devices.first,
           let proof = WiFiFlow.qrMatch(target, advertised: device.name) {
          self.qrTarget = nil
          self.connect(device, proof: proof, source: .qr, cache: cache ?? self.attempt ?? BenchReconnect())
          return
        }
        let matches = self.devices.compactMap { device in
          self.savedTrusts.first(where: {
            $0.deviceName == device.name && !self.rejectedTrustIDs.contains($0.id)
          }).map { (device, $0) }
        }
        if matches.count == 1, let match = matches.first {
          self.connectTrusted(match.0, credential: match.1)
        }
      }
    }
  }

  func connect(_ device: ESPDevice, proof: String, source: BenchPairingSource, cache: BenchReconnect) {
    guard flow.step == .devices, WiFiFlow.code(proof) || WiFiFlow.newCode(proof) else { return }
    if source == .reconnect {
      guard cache.code(for: device.name, among: devices.map(\.name)) == proof else { return }
      cache.retry()
    } else {
      cache.begin(device.name, proof)
    }
    attempt = cache
    explicitSource = source == .reconnect ? nil : source
    automaticEnrollment = BenchAutoEnrollment()
    flow.markSource(source)
    flow.mark(.sdkConnection)
    if source != .reconnect { log(source == .qr ? .qrRead : .manualEntered) }
    manager.stopESPDevicesSearch()
    peer = device
    let token = begin(.connecting, seconds: 30, operation: "SDK connection")
    device.username = "wifiprov"
    device.proofOfPossession = proof
    log(.sdkConnecting)
    device.connect { [weak self, weak device] state in
      DispatchQueue.main.async {
        guard let self, let device, self.peer === device else { return }
        guard case .connected = state else {
          switch state {
          case .failedToConnect(let error):
            let failure = Self.sdkFailure(error)
            self.fail(failure.diagnosticStage, BenchDiagnosticErrorCategory.sdk(failure))
          case .disconnected:
            self.fail(.disconnect, .transport)
          case .connected:
            break
          }
          return
        }
        self.log(.sdkConnected)
        guard self.flow.receive(token, .networks) else { return }
        device.proofOfPossession = nil
        let prov = device.versionInfo?["prov"] as? [String: Any]
        guard device.security == .secure2, device.isSessionEstablished() else {
          self.fail(.secure2Session, .rejected)
          return
        }
        guard WiFiFlow.secure(prov?["sec_ver"] as? Int, device.capabilities) else {
          self.fail(.metadata, .invalidResponse)
          return
        }
        self.send("status")
      }
    }
  }

  private func connectTrusted(_ device: ESPDevice, credential: LocalTrustCredential) {
    guard flow.step == .devices, device.name == credential.deviceName else { return }
    manager.stopESPDevicesSearch()
    requiresSavedTrust = true
    trust = LocalTrustFlow(credential: credential)
    peer = device
    flow.mark(.sdkConnection)
    let token = begin(.connecting, seconds: 30, operation: "SDK connection")
    device.username = "wifiprov"
    device.proofOfPossession = credential.secret
    device.connect { [weak self, weak device] state in
      DispatchQueue.main.async {
        guard let self, let device, self.peer === device else { return }
        guard case .connected = state else {
          self.fail(.sdkConnection, .transport)
          return
        }
        guard self.flow.receive(token, .networks) else { return }
        device.proofOfPossession = nil
        let prov = device.versionInfo?["prov"] as? [String: Any]
        guard device.security == .secure2, device.isSessionEstablished(),
              WiFiFlow.secure(prov?["sec_ver"] as? Int, device.capabilities) else {
          self.fail(.secure2Session, .rejected)
          return
        }
        self.send("status")
      }
    }
  }

  func send(_ verb: String) {
    guard let peer, !busy, !diagnosticsFetching, flow.permits(verb, report: report), peer.isSessionEstablished() else { return }
    let action: (() -> Void)? = verb == "status" ? nil : { [weak self] in self?.send(verb) }
    guard queue.start(action) else { return }
    let step = flow.step
    let token = begin(step, operation: verb == "status" ? "status" : "control")
    peer.sendData(path: "jp-debug", data: Data(verb.utf8)) { [weak self] data, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, step) else { return }
        guard error == nil, let data, data.count <= 320, let text = String(data: data, encoding: .utf8) else {
          let stage: BenchDiagnosticStage = verb == "status" ? .firstStatusReply : .sdkConnection
          if case .sendDataError(let cause)? = error {
            self.fail(stage, .sdk(.transport, underlying: cause), underlying: cause)
          } else {
            self.fail(stage, error.map { .sdk(Self.sdkFailure($0)) } ?? .invalidResponse)
          }
          return
        }
        let pairAction = verb.hasPrefix("pair:") || verb == "pstop"
        if pairAction { self.pairRejected = text != "QUEUED" }
        var shouldAutomaticallyEnroll = false
        if verb == "status" {
          self.statusReady = text.contains("setup:1")
          self.report = text
          let previous = self.trust.credential
          let trustStatus = self.trust.resume(report: text)
          if self.requiresSavedTrust && trustStatus != .trusted {
            self.purgeDiagnostics()
          }
          if !self.requiresSavedTrust, let previous, self.trust.credential == nil {
            self.trustTimeout?.cancel()
            if self.trustStore.remove(previous) {
              self.savedTrusts.removeAll { $0 == previous }
            } else {
              self.rejectedTrustIDs.insert(previous.id)
              self.trustMessage = String(localized: "Jetpack rejected local trust. The new key could not be removed from this iPhone.")
            }
          }
          let authenticatedBootstrap = !self.requiresSavedTrust &&
            self.peer?.security == .secure2 && self.peer?.isSessionEstablished() == true
          shouldAutomaticallyEnroll = !self.statusLogged && trustStatus == .open && self.automaticEnrollment.eligible(
            report: text, source: self.explicitSource, authenticated: authenticatedBootstrap)
          let savedCredential = trustStatus == .saved && !self.requiresSavedTrust ? self.trust.credential : nil
          if let savedCredential {
            self.scheduleRestart(for: savedCredential)
            // End bootstrap before firmware's expected automatic restart.
            self.close(preserveRestart: true)
            return
          }
          if let restartToken = self.restartToken {
            let authenticated = self.restart.authenticate(
              security: self.peer?.security == .secure2 ? 2 : 0,
              session: self.peer?.isSessionEstablished() == true,
              report: text,
              token: restartToken)
            if authenticated {
              self.restartTask?.cancel()
              self.restartTask = nil
              self.restartToken = nil
              self.restartMessage = String(localized: "Jetpack restarted and reconnected securely.")
            } else {
              self.retryRestart(restartToken)
              return
            }
          }
          if trustStatus == .trusted || trustStatus == .error || trustStatus == .off {
            self.trustTimeout?.cancel()
            self.trustTimeout = nil
          }
          if self.requiresSavedTrust, !self.trust.isTrusted,
             LocalTrustStatus.parse(text) != .trusted {
            self.trustMessage = String(localized: "Saved trust could not be verified.")
          }
          self.flow.mark(.firstStatusReply)
          if !self.statusLogged {
            self.attempt?.confirm(text)
            self.attempt = nil
            self.statusLogged = true
            self.log(.firstStatusReply)
          }
        }
        let next = self.queue.finish()
        let startAutomaticEnrollment = shouldAutomaticallyEnroll && self.automaticEnrollment.consume()
        next?()
        if startAutomaticEnrollment, next == nil {
          self.remember()
        }
        if pairAction && next == nil { self.send("status") }
      }
    }
  }

  var canRemember: Bool {
    let bootstrap = !requiresSavedTrust && peer?.security == .secure2 && peer?.isSessionEstablished() == true
    return trust.phase == .idle && flow.canRemember(report: report, authenticated: bootstrap, busy: busy)
  }

  func remember() {
    guard canRemember,
          let credential = trustStore.create(),
          let command = trust.begin(credential, report: report) else { return }
    savedTrusts.append(credential)
    trustMessage = ""
    sendTrust(command)
    trustTimeout?.cancel()
    trustTimeout = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(45)) } catch { return }
      guard let self, !Task.isCancelled, self.trust.credential == credential else { return }
      if self.trust.recoveryKey(stage: .timeout, category: .timeout) != nil,
         self.recoverInterruptedEnrollment() { return }
      guard self.trust.cancel() != nil else { return }
      self.sendTrust("tstop")
      self.trustMessage = String(localized: "Remembering Jetpack timed out.")
    }
  }

  private func scheduleRestart(for credential: LocalTrustCredential) {
    restartTask?.cancel()
    let token = restart.schedule(credential)
    restartToken = token
    restartMessage = String(localized: "Jetpack is restarting. Reconnecting automatically…")
    restartTask = Task { [weak self] in
      do { try await Task.sleep(for: self?.restart.grace ?? .seconds(5)) } catch { return }
      guard let self else { return }
      self.discoverRestart(token)
    }
  }

  private func discoverRestart(_ token: Int) {
    guard restart.beginDiscovery(token) else { return }
    manager.enableLogs(false)
    flow.mark(.discovery)
    let scan = begin(.searching, seconds: restart.discoveryTimeoutSeconds, operation: "discovery")
    manager.searchESPDevices(
      devicePrefix: restart.credential?.deviceName ?? "PROV_JPT",
      transport: .ble,
      security: .secure2
    ) { [weak self] list, error in
      DispatchQueue.main.async {
        guard let self, self.restartToken == token, self.flow.receive(scan, .devices) else { return }
        let found = self.advertisedDevices(list).filter { $0.name == self.restart.credential?.deviceName }
        guard error == nil,
              let credential = self.restart.select(from: found.map(\.name), token: token),
              let device = found.first else {
          self.retryRestart(token)
          return
        }
        self.connectRestart(device, credential: credential, token: token)
      }
    }
  }

  private func connectRestart(_ device: ESPDevice, credential: LocalTrustCredential, token: Int) {
    guard restartToken == token, device.name == credential.deviceName else { return }
    manager.stopESPDevicesSearch()
    requiresSavedTrust = true
    trust = LocalTrustFlow(credential: credential)
    peer = device
    let flowToken = begin(.connecting, seconds: 30, operation: "SDK connection")
    device.username = "wifiprov"
    device.proofOfPossession = credential.secret
    device.connect { [weak self, weak device] state in
      DispatchQueue.main.async {
        guard let self, let device, self.peer === device, self.restartToken == token else { return }
        guard case .connected = state, self.flow.receive(flowToken, .networks) else {
          self.retryRestart(token)
          return
        }
        device.proofOfPossession = nil
        let prov = device.versionInfo?["prov"] as? [String: Any]
        guard device.security == .secure2, device.isSessionEstablished(),
              WiFiFlow.secure(prov?["sec_ver"] as? Int, device.capabilities) else {
          self.retryRestart(token)
          return
        }
        self.send("status")
      }
    }
  }

  private func retryRestart(_ token: Int) {
    guard restartToken == token else { return }
    manager.stopESPDevicesSearch()
    let old = peer
    peer = nil
    old?.proofOfPossession = nil
    old?.disconnect()
    queue = .init()
    report = ""
    statusReady = false
    flow.cancel()
    guard let delay = restart.retry(token) else {
      restartTask = nil
      restartToken = nil
      restartMessage = String(localized: "Automatic reconnection stopped. Find Jetpack to try again.")
      return
    }
    restartTask?.cancel()
    restartTask = Task { [weak self] in
      do { try await Task.sleep(for: delay) } catch { return }
      self?.discoverRestart(token)
    }
  }

  private func cancelRestart() {
    restartTask?.cancel()
    restartTask = nil
    restart.cancel()
    restartToken = nil
    restartMessage = ""
  }

  func cancelTrust() {
    guard let command = trust.cancel() else { return }
    trustTimeout?.cancel()
    trustTimeout = nil
    sendTrust(command)
  }

  var canManageSavedTrusts: Bool {
    guard flow.canManageSavedTrusts(restarting: restartToken != nil) else { return false }
    switch trust.phase {
    case .sending, .polling, .waiting: return flow.step == .idle || flow.step == .failed || flow.step == .devices
    default: return true
    }
  }

  func forget(_ credential: LocalTrustCredential) {
    guard canManageSavedTrusts, savedTrusts.contains(credential), trustStore.remove(credential) else { return }
    savedTrusts.removeAll { $0 == credential }
    rejectedTrustIDs.remove(credential.id)
    if trust.credential == credential {
      trust = LocalTrustFlow()
      trustMessage = ""
    }
  }

  private func sendTrust(_ command: String) {
    guard let peer, !busy, peer.isSessionEstablished(),
          (flow.step == .networks || flow.step == .success) else { return }
    guard queue.start({ [weak self] in self?.sendTrust(command) }) else { return }
    let step = flow.step
    let token = begin(step, seconds: 45, operation: "control")
    peer.sendData(path: "jp-debug", data: Data(command.utf8)) { [weak self] data, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, step) else { return }
        let reply = error == nil ? data.flatMap { String(data: $0, encoding: .utf8) } : nil
        if command.hasPrefix("trust:"), let rejected = self.trust.acceptReply(reply) {
          self.rejectedTrustIDs.insert(rejected.id)
          if self.trustStore.remove(rejected) {
            self.savedTrusts.removeAll { $0 == rejected }
            self.rejectedTrustIDs.remove(rejected.id)
            self.trustMessage = String(localized: "Jetpack rejected local trust.")
          } else {
            self.trustMessage = String(localized: "Jetpack rejected local trust. The new key could not be removed from this iPhone.")
          }
        }
        if command == "tstop", reply != "QUEUED" { self.trustMessage = String(localized: "Cancellation was not acknowledged.") }
        let next = self.queue.finish()
        next?()
        if next == nil { self.send("status") }
      }
    }
  }

  var diagnosticsText: String {
    (["seconds,eventID,detail,freeKiB,largestKiB"] + diagnosticRecords.map(\.text)).joined(separator: "\n")
  }

  func fetchDiagnostics() {
    guard diagnosticsAvailable, !busy, !diagnosticsFetching else { return }
    var collector = JetpackDiagnosticCollector()
    let command = collector.begin()
    guard queue.start({}) else { return }
    diagnosticsCollector = collector
    diagnosticRecords = []
    diagnosticsLoaded = false
    diagnosticsError = ""
    diagnosticsFetching = true
    sendDiagnosticRequest(command)
  }

  func clearDiagnostics() {
    guard diagnosticsAvailable, !busy, !diagnosticsFetching,
          let peer else { return }
    guard queue.start({}) else { return }
    diagnosticsError = ""
    diagnosticsFetching = true
    diagnosticsRequestToken += 1
    let token = diagnosticsRequestToken
    diagnosticsTimeout?.cancel()
    diagnosticsTimeout = Task { [weak self, weak peer] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard let self, !Task.isCancelled, self.diagnosticsRequestToken == token else { return }
      self.finishDiagnostics(error: String(localized: "Diagnostics timed out."))
    }
    peer.sendData(path: "jp-debug", data: Data("logclear".utf8)) { [weak self, weak peer] data, error in
      DispatchQueue.main.async {
        guard let self, let peer, self.peer === peer, self.diagnosticsRequestToken == token,
              self.diagnosticsFetching else { return }
        guard self.diagnosticsAvailable else {
          self.finishDiagnostics(error: String(localized: "Diagnostics session ended."))
          return
        }
        self.diagnosticsTimeout?.cancel()
        self.diagnosticsTimeout = nil
        guard error == nil, let data, data.count == 7,
              let reply = String(data: data, encoding: .ascii), reply == "CLEARED" else {
          self.finishDiagnostics(error: String(localized: "Diagnostics are unavailable on this Jetpack firmware."))
          return
        }
        self.diagnosticRecords = []
        self.diagnosticsLoaded = false
        self.diagnosticsError = ""
        self.diagnosticsCollector = nil
        self.diagnosticsRequestToken += 1
        self.diagnosticsFetching = false
        _ = self.queue.finish()
      }
    }
  }

  private func sendDiagnosticRequest(_ command: String) {
    guard diagnosticsFetching, diagnosticsAvailable, let peer, let collector = diagnosticsCollector else {
      finishDiagnostics(error: String(localized: "Diagnostics are unavailable on this Jetpack firmware."))
      return
    }
    let requestedCursor = collector.cursor
    diagnosticsRequestToken += 1
    let token = diagnosticsRequestToken
    diagnosticsTimeout?.cancel()
    diagnosticsTimeout = Task { [weak self, weak peer] in
      do { try await Task.sleep(for: .seconds(15)) } catch { return }
      guard let self, !Task.isCancelled, self.diagnosticsRequestToken == token else { return }
      self.finishDiagnostics(error: String(localized: "Diagnostics timed out."))
    }
    peer.sendData(path: "jp-debug", data: Data(command.utf8)) { [weak self, weak peer] data, error in
      DispatchQueue.main.async {
        guard let self, let peer, self.peer === peer, self.diagnosticsRequestToken == token,
              self.diagnosticsFetching else { return }
        guard self.diagnosticsAvailable else {
          self.finishDiagnostics(error: String(localized: "Diagnostics session ended."))
          return
        }
        self.diagnosticsTimeout?.cancel()
        self.diagnosticsTimeout = nil
        guard error == nil, let data, data.count <= 320,
              let text = String(data: data, encoding: .ascii) else {
          self.finishDiagnostics(error: String(localized: "Diagnostics could not be read."))
          return
        }
        do {
          let page = try JetpackDiagnosticPage(ascii: text)
          guard var collector = self.diagnosticsCollector else { throw JetpackDiagnosticError.staleResponse }
          let next = try collector.accept(page, for: requestedCursor)
          self.diagnosticsCollector = collector
          self.diagnosticRecords = collector.records
          if let next { self.sendDiagnosticRequest(next) }
          else {
            self.diagnosticsLoaded = true
            self.diagnosticsFetching = false
            _ = self.queue.finish()
          }
        } catch JetpackDiagnosticError.unsupportedFirmware {
          self.finishDiagnostics(error: String(localized: "Diagnostics are unavailable on this Jetpack firmware."))
        } catch {
          self.finishDiagnostics(error: String(localized: "Jetpack returned an invalid diagnostics log."))
        }
      }
    }
  }

  private func finishDiagnostics(error: String) {
    diagnosticsTimeout?.cancel()
    diagnosticsTimeout = nil
    diagnosticsRequestToken += 1
    diagnosticsFetching = false
    diagnosticsCollector = nil
    diagnosticsError = error
    _ = queue.finish()
  }

  func sendReplay(_ payload: ReplayPayload) {
    guard let peer, !busy, pairing?.active != true,
          (flow.step == .networks || flow.step == .success),
          peer.isSessionEstablished() else { return }
    guard queue.start({ [weak self] in self?.sendReplay(payload) }) else { return }
    replayTransfer = ReplayTransfer(payload: payload)
    replayProgress = 0
    replayError = ""
    replaying = true
    replayFailureMessage = nil
    sendReplayCommand(replayTransfer?.start())
  }

  func cancelReplay() {
    guard replaying else { return }
    replayTransfer?.cancel()
  }

  private func sendReplayCommand(_ command: String?) {
    guard replaying else { return }
    guard flow.canSendReplay(sessionActive: peer?.isSessionEstablished() == true, command: command),
          let peer, let command else {
      tearDownConnection()
      return
    }
    let token = begin(.sending, seconds: 15, operation: "GPX replay")
    replayRequestInFlight = true
    peer.sendData(path: "jp-debug", data: Data(command.utf8)) { [weak self] data, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, .sending) else { return }
        self.replayRequestInFlight = false
        guard error == nil, let data, data.count <= 64,
              let text = String(data: data, encoding: .utf8),
              let response = BenchReplayResponse(text) else {
          self.failReplay(String(localized: "Replay failed. Jetpack rejected the transfer."))
          return
        }
        do {
          guard var transfer = self.replayTransfer else { return }
          let next = try transfer.receive(response)
          self.replayTransfer = transfer
          self.replayProgress = transfer.progress
          if transfer.isComplete {
            let wasCancelled = transfer.isCancelled
            let failure = self.replayFailureMessage
            self.replayTransfer = nil
            self.replaying = false
            self.replayFailureMessage = nil
            _ = self.queue.finish()
            if let failure {
              self.replayError = failure
              _ = self.flow.begin(.networks)
            } else if wasCancelled {
              self.replayError = String(localized: "Replay cancelled.")
              _ = self.flow.begin(.networks)
            } else {
              self.replayLoaded = true
              _ = self.flow.begin(.networks)
            }
            return
          }
          self.sendReplayCommand(next)
        } catch {
          self.failReplay(String(localized: "Replay failed. Jetpack rejected the transfer."))
        }
      }
    }
  }

  private func failReplay(_ message: String) {
    replayFailureMessage = message
    replayError = message
    guard !replayRequestInFlight,
          var transfer = replayTransfer,
          let abort = transfer.abortAfterCompletedRequest() else {
      invalidateReplaySession()
      return
    }
    replayTransfer = transfer
    replaying = true
    sendReplayCommand(abort)
  }

  private func invalidateReplaySession() {
    tearDownConnection()
    _ = flow.begin(.failed)
  }

  func provision(_ ssid: String, _ password: String) {
    guard let peer, !busy, flow.step == .networks, peer.isSessionEstablished(),
          requiresSavedTrust, trust.isTrusted, statusReady, WiFiFlow.valid(ssid, password) else { return }
    guard queue.start({ [weak self] in self?.provision(ssid, password) }) else { return }
    let token = begin(.sending, seconds: 60, operation: "provision")
    peer.provision(ssid: ssid, passPhrase: password) { [weak self] state in
      DispatchQueue.main.async {
        guard let self else { return }
        if case .configApplied = state { return }
        guard self.flow.receive(token, .success) else { return }
        _ = self.queue.finish()
        if case .success = state { self.send("status") } else { self.close(failed: true) }
      }
    }
  }

  private static func sdkFailure(_ error: ESPSessionError) -> BenchSDKFailure {
    switch error {
    case .versionInfoError: return .versionInfo
    case .bleFailedToConnect: return .bleConnection
    case .sessionInitError, .sessionNotEstablished: return .session
    case .securityMismatch, .noPOP, .noUsername: return .rejected
    case .sendDataError: return .transport
    case .softAPConnectionFailure, .encryptionError: return .invalidResponse
    }
  }
}

struct WiFiSetup: View {
  let reconnect: BenchReconnect
  @State private var scanning = false
  @State private var manual = false
  @StateObject private var link = BenchLink()
  @State private var proof = ""
  @State private var ssid = ""
  @State private var password = ""
  @State private var showGPXPicker = false
  @State private var parseTask: Task<Void, Never>?
  @State private var forgetCredential: LocalTrustCredential?
  @State private var scannerToken = 0
  @State private var wifiDeferred = false
  @State private var confirmClearDiagnostics = false
  @State private var diagnosticsShareURL: URL?
  @Environment(\.dismiss) private var dismiss
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    NavigationStack {
      Form {
        if !link.restartMessage.isEmpty {
          Text(link.restartMessage)
        }
        switch link.flow.screen(replaying: link.replaying) {
        case .idle, .failed:
          if link.flow.step == .failed {
            Text("Connection failed. Check Bluetooth and the display code.")
            if let stage = link.flow.diagnosticFailureStage {
              if stage == .timeout, let operation = link.flow.diagnosticTimeoutOperation {
                Text(String(format: String(localized: "Pairing timed out during %@."), NSLocalizedString(operation, comment: "BLE operation"))).font(.footnote)
              } else {
                Text(String(format: String(localized: "Pairing failed at %@."), stage.localizedLabel)).font(.footnote)
              }
            }
            if let source = link.flow.diagnosticSource {
              Text(String(format: String(localized: "Input method: %@."), source.localizedLabel))
                .font(.footnote)
            }
            if let label = link.flow.diagnosticLabel {
              Text(String(format: String(localized: "Diagnostic category: %@."), label))
                .font(.footnote).foregroundStyle(.secondary)
            }
          }
          if link.recoveringRestart || (link.trust.phase == .saved && link.flow.step == .idle) {
            EmptyView()
          } else {
            Text("Scan the QR code or enter the full display code to connect.")
          }
          Button("Add Jetpack") { openScanner() }
          Button("Find Jetpack") { link.search(cache: reconnect) }
          Button("Enter display code manually") { manual = true; link.search(cache: reconnect) }
        case .devices:
          Button("Add Jetpack") { openScanner() }
          if !manual { Button("Enter display code manually") { manual = true } }
          if manual {
          Text("Enter the display code manually.")
          SecureField("Display code", text: $proof).textInputAutocapitalization(.characters)
          ForEach(link.devices.indices, id: \.self) { i in
            let device = link.devices[i]
            if WiFiFlow.trustedDevice(device.name) {
              VStack(alignment: .leading) {
                Text(device.name)
                Text("This saved Jetpack requires its key from this iPhone.").font(.footnote)
              }
            } else if proof.isEmpty, reconnect.code(for: device.name, among: link.devices.map(\.name)) != nil {
              Button {
                guard let code = reconnect.code(for: device.name, among: link.devices.map(\.name)) else { return }
                link.connect(device, proof: code, source: .reconnect, cache: reconnect)
              } label: {
                HStack { Text(device.name); Spacer(); Text("Reconnect") }
              }
            } else if WiFiFlow.manual(proof, device.name) != nil {
              Button(device.name) {
                guard let code = WiFiFlow.manual(proof, device.name) else { return }
                link.connect(device, proof: code, source: .manual, cache: reconnect)
                proof = ""
              }
            } else {
              VStack(alignment: .leading) {
                Text(device.name)
                Text("Scan the QR code or enter the full display code to connect.").font(.footnote)
              }
            }
          }
          }
        case .networks, .success:
          if link.flow.step == .success && link.statusReady {
            Text("Wi-Fi saved. Restart Jetpack before linking a web account.")
          }
          Text(verbatim: link.report).font(.system(.footnote, design: .monospaced))
          if let status = LocalTrustStatus.parse(link.report) {
            Section("Local trust") {
              switch status {
              case .open:
                if link.trust.phase == .cancelled || link.trust.phase == .failed {
                  Button("Disconnect") { dismiss() }
                } else {
                  Text("Preparing local trust on this iPhone…")
                }
              case .waiting(let code):
                Text("Compare this code with Jetpack: \(code)")
                  .font(.title2.monospacedDigit())
                Text("Press BOOT on Jetpack only if both six-digit codes match.")
                Button("Cancel remembering", role: .cancel) { link.cancelTrust() }
              case .saved:
                Text("Jetpack is restarting. Reconnecting automatically…")
              case .trusted:
                Text("Local trust verified.")
              case .error:
                Text("Jetpack rejected local trust.").foregroundStyle(.red)
              case .off:
                Text("Local trust is unavailable in this mode.")
              }
              if !link.trustMessage.isEmpty { Text(link.trustMessage).foregroundStyle(.red) }
              if wifiDeferred, link.report.contains("setup:1"), link.trust.isTrusted {
                Button("Set up Wi-Fi") { wifiDeferred = false }
              }
            }
          }
          if !link.trustPending {
          diagnosticsSection
          Section("GPX replay") {
            Button("Choose GPX file") { showGPXPicker = true }
              .disabled(link.busy || link.report.isEmpty || parseTask != nil || link.pairing?.active == true)
            Text("The first 10 km loads over Bluetooth. Wi-Fi is not used.")
              .font(.footnote).foregroundStyle(.secondary)
            if parseTask != nil { ProgressView("Preparing GPX…") }
            if link.replaying {
              Text("Sending to Jetpack")
              ProgressView(value: link.replayProgress)
              Text(link.replayProgress.formatted(.percent)).monospacedDigit()
              Button("Cancel replay", role: .cancel) { link.cancelReplay() }
            }
            if link.replayLoaded { Text("Replay loaded over Bluetooth.") }
            if !link.replayError.isEmpty {
              Text(link.replayError).foregroundStyle(.red)
            }
          }.disabled(!link.controlsAuthenticated)
          Section {
            Button("Start simulation") { link.send("sim") }
            Button("Play loaded route") { link.send("ride") }
            Button("Pause") { link.send("pause") }
            Button("Resume") { link.send("resume") }
            Button("Stop") { link.send("stop") }
            Button("GPS screen") { link.send("gps") }
          }.disabled(link.busy || link.report.isEmpty || parseTask != nil || link.pairing?.active == true || !link.controlsAuthenticated)
          if let state = link.pairing {
            Section("Jetpack · Web") {
              Text("Bench only. Restarting Jetpack loses the key.").font(.footnote)
              switch state {
              case .idle: EmptyView()
              case .connecting: ProgressView("Connecting to the server…")
              case .lookup: Text("Enter the eight digits shown on Jetpack on the website.")
              case .compare: Text("Only press BOOT if all six digits match the website.")
              case .signing: ProgressView("Sending proof…")
              case .proof: Text("Proof sent. Finish and verify on the website.")
              case .cancelling: ProgressView("Cancelling…")
              case .cancelled: Text("Link request cancelled.")
              case .expired: Text("Link request expired.")
              case .failed: Text("Link request failed. Check the website.")
              }
              if link.pairRejected { Text("Command not accepted.").foregroundStyle(.red) }
              if state.canStart {
                Button("Link Jetpack") { link.send("pair:\(Int(Date().timeIntervalSince1970))") }
              } else if state.canStop {
                Button("Cancel linking", role: .cancel) { link.send("pstop") }
              }
            }.disabled(link.busy || parseTask != nil || link.replaying || !link.controlsAuthenticated)
          }
          if link.report.contains("WiFi:on") { Text("Wi-Fi connected") }
          if link.report.contains("setup:0 wc:1") {
            Section("Wi-Fi · 2.4 GHz") {
              if link.report.contains("WiFi:on") {
                Button("Disconnect Wi-Fi") { link.send("woff") }
              } else if link.report.contains("WiFi:off") {
                Button("Reconnect Wi-Fi") { link.send("won") }
              }
            }.disabled(link.busy || parseTask != nil || link.pairing?.active == true || !link.controlsAuthenticated)
          } else if link.flow.step == .networks && link.report.contains("setup:1") && !wifiDeferred {
            Section("Wi-Fi · 2.4 GHz") {
              if link.trust.isTrusted {
                TextField("Network name", text: $ssid).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Wi-Fi password", text: $password)
                Button("Set up Wi-Fi") { link.provision(ssid, password); password = "" }
                  .disabled(link.busy || parseTask != nil || !WiFiFlow.valid(ssid, password))
                Button("Maybe later") { wifiDeferred = true }
              } else {
                Text("Wi-Fi setup is optional. You can set it up later after local trust is verified.")
                  .font(.footnote).foregroundStyle(.secondary)
              }
            }
          }
          }
        default: ProgressView()
        }
        if link.canManageSavedTrusts && !link.savedTrusts.isEmpty {
          Section("Saved Jetpacks") {
            ForEach(link.savedTrusts, id: \.id) { credential in
              Button("Forget \(credential.id)", role: .destructive) { forgetCredential = credential }
            }
            Text("Forgetting here removes only this iPhone's key. To revoke the key on Jetpack, hold BOOT for 5 seconds in the live idle screen until prompted. Release it, then press BOOT again to confirm. Wi-Fi, tracks, and server pairing stay unchanged.")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
      .navigationTitle("Jetpack debug")
      .fileImporter(isPresented: $showGPXPicker, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml]) {
        importGPX($0)
      }
      .sheet(isPresented: $scanning) {
        let token = scannerToken
        PairScanner { text in
          guard scanning, token == scannerToken else { return }
          guard let target = WiFiFlow.qrTarget(text) else {
            link.flow.mark(.qr)
            link.flow.markSource(.qr)
            scanning = false
            manual = true
            link.search(cache: reconnect)
            return
          }
          scanning = false
          proof = ""
          link.search(qrTarget: target, cache: reconnect)
        }.presentationDetents([.medium]).presentationDragIndicator(.visible)
      }
      .toolbar { Button("Disconnect") { dismiss() } }
      .task {
        guard link.flow.step == .idle, !link.savedTrusts.isEmpty else { return }
        link.search(cache: reconnect)
      }
      .alert("Forget this Jetpack on iPhone?", isPresented: Binding(
        get: { forgetCredential != nil },
        set: { if !$0 { forgetCredential = nil } }
      )) {
        Button("Cancel", role: .cancel) { forgetCredential = nil }
        Button("Forget on iPhone", role: .destructive) {
          if let credential = forgetCredential {
            link.forget(credential)
            reconnect.clear()
          }
          forgetCredential = nil
        }
      } message: {
        Text("This removes the key from this iPhone. To revoke Jetpack's local key, hold BOOT for 5 seconds in the live idle screen until prompted. Release it, then press BOOT again to confirm.")
      }
      .alert("Clear diagnostics?", isPresented: $confirmClearDiagnostics) {
        Button("Cancel", role: .cancel) {}
        Button("Clear log", role: .destructive) { link.clearDiagnostics() }
      } message: {
        Text("This permanently removes the saved debug log from Jetpack.")
      }
      .onReceive(timer) { _ in link.send("status") }
      .onChange(of: link.diagnosticsLoaded) { _, loaded in
        if loaded {
          prepareDiagnosticsShare(link.diagnosticsText)
        } else {
          removeDiagnosticsShare()
        }
      }
      .onChange(of: link.flow.step) { _, step in
        if step == .idle && (link.recoveringRestart || link.trust.phase == .saved) { reconnect.clear() }
        if step == .failed {
          parseTask?.cancel(); parseTask = nil
          proof = ""
          scannerToken += 1
          scanning = false
        }
      }
      .onDisappear {
        removeDiagnosticsShare()
        scannerToken += 1
        scanning = false
        parseTask?.cancel(); parseTask = nil; link.close(); proof = ""; password = ""
      }
    }
  }

  @ViewBuilder
  private var diagnosticsSection: some View {
    if link.diagnosticsAvailable {
      Section("Diagnostics") {
        Text("Reads the ordered, sanitized debug log over trusted Bluetooth. Wi-Fi is not used.")
          .font(.footnote).foregroundStyle(.secondary)
        if link.diagnosticsFetching {
          ProgressView("Fetching diagnostics…")
        } else {
          Button("Fetch log") { link.fetchDiagnostics() }
            .disabled(link.busy)
        }
        if link.diagnosticsLoaded {
          Text(String.localizedStringWithFormat(
            NSLocalizedString("%lld records", comment: "Diagnostic record count"),
            Int64(link.diagnosticRecords.count)
          ))
            .font(.footnote).foregroundStyle(.secondary)
          ForEach(link.diagnosticRecords, id: \.sequence) { record in
            VStack(alignment: .leading, spacing: 2) {
              Text(record.eventLabel)
              Text(String.localizedStringWithFormat(
                NSLocalizedString("%1$lds, detail %2$ld, free %3$ld KiB, largest %4$ld KiB", comment: "Diagnostic record values"),
                Int64(record.seconds), Int64(record.detail), Int64(record.freeKiB), Int64(record.largestKiB)
              ))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
          Button("Copy log") {
            UIPasteboard.general.string = link.diagnosticsText
          }
          if let diagnosticsShareURL {
            ShareLink(item: diagnosticsShareURL) {
              Label("Share text file", systemImage: "square.and.arrow.up")
            }
          }
        }
        Button("Clear log", role: .destructive) { confirmClearDiagnostics = true }
          .disabled(link.busy || link.diagnosticsFetching)
        if !link.diagnosticsError.isEmpty {
          Text(link.diagnosticsError).foregroundStyle(.red)
        }
      }
    }
  }

  private func importGPX(_ result: Result<URL, Error>) {
    guard case let .success(url) = result else { return }
    link.replayLoaded = false
    link.replayError = ""
    guard url.startAccessingSecurityScopedResource() else {
      link.replayError = String(localized: "Could not open that GPX file.")
      return
    }
    parseTask?.cancel()
    parseTask = Task.detached { [url] in
      defer { url.stopAccessingSecurityScopedResource() }
      do {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size <= 10 * 1024 * 1024 else { throw GPXReplayError.invalidXML }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let payload = try GPXReplay.parse(data)
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard !Task.isCancelled else { return }
          parseTask = nil
          link.sendReplay(payload)
        }
      } catch is CancellationError {
        return
      } catch {
        guard !Task.isCancelled else { return }
        await MainActor.run {
          guard !Task.isCancelled else { return }
          parseTask = nil
          link.replayError = String(localized: "Could not load that GPX file.")
        }
      }
    }
  }

  private func openScanner() {
    scannerToken += 1
    let token = scannerToken
    Task {
      let allowed = await AVCaptureDevice.requestAccess(for: .video)
      guard token == scannerToken,
            [.idle, .failed, .devices].contains(link.flow.step) else { return }
      scanning = allowed && DataScannerViewController.isSupported && DataScannerViewController.isAvailable
      manual = !scanning
      if !scanning { link.search(cache: reconnect) }
    }
  }

  private func prepareDiagnosticsShare(_ text: String) {
    removeDiagnosticsShare()
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("jetpack-diagnostics-\(UUID().uuidString).txt")
    do {
      try Data(text.utf8).write(to: url, options: .atomic)
      diagnosticsShareURL = url
    } catch {
      diagnosticsShareURL = nil
    }
  }

  private func removeDiagnosticsShare() {
    guard let url = diagnosticsShareURL else { return }
    try? FileManager.default.removeItem(at: url)
    diagnosticsShareURL = nil
  }
}

private struct PairScanner: UIViewControllerRepresentable {
  let result: (String) -> Void
  @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    var result: ((String) -> Void)?
    func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
      guard case .barcode(let barcode) = items.first, let text = barcode.payloadStringValue else { return }
      scanner.stopScanning()
      result?(text)
      result = nil
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: false)
    context.coordinator.result = result
    scanner.delegate = context.coordinator
    do { try scanner.startScanning() }
    catch {
      DispatchQueue.main.async { [weak coordinator = context.coordinator] in
        guard let coordinator, let result = coordinator.result else { return }
        result("")
        coordinator.result = nil
      }
    }
    return scanner
  }
  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
    coordinator.result = nil
    scanner.stopScanning()
  }
}
#endif
