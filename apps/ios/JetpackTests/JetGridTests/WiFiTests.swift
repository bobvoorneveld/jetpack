import Foundation
import Testing
@testable import Jetpack

@Test func discardOnlyConfirmedUnstoredEnrollment() throws {
  let key = try #require(LocalTrustCredential(id: "1234ABCD", secret: String(repeating: "B", count: 64)))
  for result in ["open", "error", "saved"] {
    var trust = LocalTrustFlow()
    _ = trust.begin(key, report: "GPS lt:open")
    trust.acceptReply("QUEUED")
    trust.resume(report: "GPS lt:wait:123456")
    if result != "error" { _ = trust.cancel() }
    #expect(trust.credential == key)
    trust.resume(report: "GPS lt:\(result)")
    #expect(trust.credential == (result == "saved" ? key : nil))
  }
  var existing = LocalTrustFlow(credential: key)
  existing.resume(report: "GPS lt:error")
  #expect(existing.credential == key)
  #expect(WiFiFlow.pairing("GPS setup:1 wc:0 pc:1 ps:idle lt:trusted") == nil)
}

@Test func enrollmentDeadlineChecksOnlyTheQueuedKeyUnlessCancelled() throws {
  let key = try #require(LocalTrustCredential(id: "1234ABCD", secret: String(repeating: "B", count: 64)))
  var trust = LocalTrustFlow()
  _ = trust.begin(key, report: "GPS lt:open")
  #expect(trust.recoveryKey(stage: .timeout, category: .timeout) == nil)
  trust.acceptReply("QUEUED")
  trust.resume(report: "GPS lt:wait:123456")
  #expect(trust.recoveryKey(stage: .timeout, category: .timeout) == key)
  #expect(trust.cancel() == "tstop")
  #expect(trust.recoveryKey(stage: .timeout, category: .timeout) == nil)
}

@Test func statusLinkLossBeforeDisconnectRecoversOnlyOnce() throws {
  let key = try #require(LocalTrustCredential(id: "1234ABCD", secret: String(repeating: "B", count: 64)))
  var trust = LocalTrustFlow()
  _ = trust.begin(key, report: "GPS lt:open")
  trust.acceptReply("QUEUED")
  trust.resume(report: "GPS lt:wait:123456")
  let error = NSError(domain: "CBErrorDomain", code: 7)
  let category = BenchDiagnosticErrorCategory.sdk(.transport, underlying: error)
  #expect(trust.recoveryKey(stage: .firstStatusReply, category: .attributeFailure) == nil)
  #expect(trust.recoveryKey(stage: .sdkConnection, category: category) == nil)
  #expect(trust.recoveryKey(stage: .firstStatusReply, category: category) == key)
  trust.disconnect()
  #expect(trust.recoveryKey(stage: .disconnect, category: .transport) == nil)
}

@Test func discoveryRejectsCachedAliasesAndKeepsDistinctBroadcasts() {
  let first = "PROV_JP0001", second = "PROV_JP0002", trusted = "PROV_JPT1234ABCD"
  let scan: [(String, String?)] = [("PROV_JPFFFF", nil), (first, first), (second, second), (trusted, trusted)]
  #expect(scan.filter { WiFiFlow.acceptsDiscovery($0.0, advertised: $0.1) }.map { $0.0 } == [first, second, trusted])
  #expect(!WiFiFlow.acceptsDiscovery(trusted, advertised: nil))
  #expect(!WiFiFlow.acceptsDiscovery(trusted, advertised: first))
  #expect(!WiFiFlow.acceptsDiscovery("other", advertised: "other"))
}

@Test func interruptedEnrollmentOnlyRecoversThePendingKey() throws {
  let key = try #require(LocalTrustCredential(id: "1234ABCD", secret: String(repeating: "A", count: 64)))
  var trust = LocalTrustFlow()
  #expect(trust.interruptedEnrollment == nil)
  _ = trust.begin(key, report: "GPS lt:open")
  #expect(trust.interruptedEnrollment == nil)
  trust.acceptReply("QUEUED")
  #expect(trust.interruptedEnrollment == key)
  trust.resume(report: "GPS lt:wait:123456")
  #expect(trust.interruptedEnrollment == key)
  #expect(!trust.isTrusted)
  var cancelled = trust
  _ = cancelled.cancel()
  cancelled.resume(report: "GPS lt:wait:123456")
  #expect(cancelled.interruptedEnrollment == nil)
  trust.resume(report: "GPS lt:error")
  #expect(trust.interruptedEnrollment == nil)
  var existing = LocalTrustFlow(credential: key)
  existing.resume(report: "GPS lt:wait:123456")
  #expect(existing.interruptedEnrollment == nil)
}

@Test func savedTrustManagementSurvivesDisconnectAndTransportFailure() {
  var flow = WiFiFlow()
  for step in [WiFiFlow.Step.idle, .failed, .devices, .networks, .success] {
    _ = flow.begin(step)
    #expect(flow.canManageSavedTrusts(restarting: false))
    #expect(!flow.canManageSavedTrusts(restarting: true))
  }
  for step in [WiFiFlow.Step.searching, .connecting, .sending] {
    _ = flow.begin(step)
    #expect(!flow.canManageSavedTrusts(restarting: false))
  }
}

@Test func rememberUsesLocalEligibilityWithoutAssociation() throws {
  var flow = WiFiFlow()
  let report = "GPS WiFi:off setup:0 wc:1 pc:1 ps:idle lt:open"
  let credential = try #require(LocalTrustCredential(id: "09AF00C1", secret: String(repeating: "AB", count: 32)))
  #expect(!flow.canRemember(report: report, authenticated: true, busy: false))
  for step in [WiFiFlow.Step.networks, .success] {
    _ = flow.begin(step)
    for wifi in ["off", "on"] {
      let status = report.replacingOccurrences(of: "WiFi:off", with: "WiFi:\(wifi)")
      var trust = LocalTrustFlow()
      var commands: [String] = []
      if flow.canRemember(report: status, authenticated: true, busy: false),
         let command = trust.begin(credential, report: status) { commands.append(command) }
      #expect(commands == [credential.command])
    }
    #expect(!flow.canRemember(report: report, authenticated: false, busy: false))
    #expect(!flow.canRemember(report: report, authenticated: true, busy: true))
    for invalid in ["ps:idle": "ps:compare", "lt:open": "lt:saved", "wc:1": "wc:0"] {
      let status = report.replacingOccurrences(of: invalid.key, with: invalid.value)
      #expect(!flow.canRemember(report: status, authenticated: true, busy: false))
    }
  }
}

@Test func localTrustStatusRequiresOneExactSpaceSeparatedField() {
  #expect(LocalTrustStatus.parse("GPS lt:open setup:0") == .open)
  #expect(LocalTrustStatus.parse("lt:wait:000042 GPS") == .waiting("000042"))
  #expect(LocalTrustStatus.parse("GPS lt:saved") == .saved)
  #expect(LocalTrustStatus.parse("lt:trusted GPS") == .trusted)
  #expect(LocalTrustStatus.parse("GPS lt:error") == .error)
  #expect(LocalTrustStatus.parse("GPS lt:off") == .off)
  for report in ["lt:wait:42", "lt:wait:12345A", "lt:openx", "lt:open lt:saved", "xlt:open"] {
    #expect(LocalTrustStatus.parse(report) == nil)
  }
}

@Test func savedTrustCredentialUsesTheAdvertisedIdentityAndExactCommand() throws {
  let credential = try #require(LocalTrustCredential(
    id: "09AF00C1",
    secret: String(repeating: "A0", count: 32)
  ))
  #expect(credential.deviceName == "PROV_JPT09AF00C1")
  #expect(credential.command == "trust:09AF00C1:\(String(repeating: "A0", count: 32))")
  #expect(WiFiFlow.trustedDevice(credential.deviceName))
  #expect(!WiFiFlow.trustedDevice("PROV_JPT09AF00C1X"))
  #expect(LocalTrustCredential(id: "09af00c1", secret: credential.secret) == nil)
  #expect(LocalTrustCredential(id: credential.id, secret: String(repeating: "A", count: 63)) == nil)
}

@Test func localTrustKeepsTheSavedKeyAcrossAmbiguousOutcomesAndCancelsWithTstop() throws {
  let credential = try #require(LocalTrustCredential(
    id: "09AF00C1",
    secret: String(repeating: "BC", count: 32)
  ))
  var trust = LocalTrustFlow()
  #expect(trust.begin(credential, report: "GPS lt:open setup:0") == credential.command)
  #expect(trust.credential == credential)
  #expect(trust.acceptReply(nil) == nil)
  #expect(trust.phase == .ambiguous)
  #expect(trust.credential == credential)
  #expect(trust.resume(report: "GPS lt:wait:000007") == .waiting("000007"))
  #expect(trust.cancel() == "tstop")
  #expect(trust.phase == .cancelled)
  #expect(trust.credential == credential)
}

@Test func definitiveInitialTrustRejectionRemovesOnlyTheNewCredential() throws {
  let existing = try #require(LocalTrustCredential(
    id: "11111111",
    secret: String(repeating: "AB", count: 32)
  ))
  let created = try #require(LocalTrustCredential(
    id: "22222222",
    secret: String(repeating: "CD", count: 32)
  ))

  for reply in ["ERR", "BUSY"] {
    var trust = LocalTrustFlow()
    _ = trust.begin(created, report: "lt:open")
    #expect(trust.acceptReply(reply) == created)
    #expect(trust.phase == .failed)
    #expect(trust.credential == nil)
    #expect(existing != created)
  }
}

@Test func queuedAndAmbiguousInitialTrustOutcomesKeepTheNewCredential() throws {
  let created = try #require(LocalTrustCredential(
    id: "22222222",
    secret: String(repeating: "CD", count: 32)
  ))

  for reply: String? in ["QUEUED", nil, "UNKNOWN"] {
    var trust = LocalTrustFlow()
    _ = trust.begin(created, report: "lt:open")
    #expect(trust.acceptReply(reply) == nil)
    #expect(trust.credential == created)
  }
}

@Test func localTrustRequiresQueuedThenSavedAndNeverEnablesControlsEarly() throws {
  let credential = try #require(LocalTrustCredential(
    id: "09AF00C1",
    secret: String(repeating: "12", count: 32)
  ))
  var trust = LocalTrustFlow()
  _ = trust.begin(credential, report: "lt:open")
  trust.acceptReply("QUEUED")
  #expect(trust.phase == .polling)
  #expect(!trust.isTrusted)
  #expect(trust.resume(report: "lt:wait:012345") == .waiting("012345"))
  #expect(!trust.isTrusted)
  #expect(trust.resume(report: "lt:saved") == .saved)
  #expect(trust.phase == .saved)
  #expect(!trust.isTrusted)

  var reconnect = LocalTrustFlow(credential: credential)
  #expect(reconnect.resume(report: "lt:trusted") == .trusted)
  #expect(reconnect.isTrusted)
  reconnect.disconnect()
  #expect(!reconnect.isTrusted)
  #expect(reconnect.credential == credential)
}

@MainActor @Test func benchReconnectRequiresAuthenticatedStatusAndUniqueMatch() {
  let name = "PROV_JPAB12", other = "PROV_JPAB13"
  let cache = BenchReconnect()
  let now = ContinuousClock.now
  cache.begin(name, "ABCDEFGH", now: now)
  #expect(cache.code(for: name, among: [name], now: now) == nil)
  cache.confirm("setup:0 wc:1")
  #expect(cache.code(for: name, among: [name, other], now: now) == "ABCDEFGH")
  #expect(cache.code(for: other, among: [other], now: now) == nil)
  #expect(cache.code(for: name, among: [name, name], now: now) == nil)
  #expect(cache.code(for: name, among: [name], now: now + .seconds(900)) == nil)
  cache.begin(name, "ABCDEFGH", now: now)
  cache.clear()
  cache.confirm("setup:1")
  #expect(cache.code(for: name, among: [name], now: now) == nil)
  cache.begin(name, "ABCDEFGH", now: now)
  cache.confirm("BAD")
  #expect(cache.code(for: name, among: [name], now: now) == nil)
}

@MainActor @Test func benchBackgroundKeepsOnlyVerifiedProofUntilOriginalDeadline() {
  let name = "PROV_JPAB12", now = ContinuousClock.now
  let cache = BenchReconnect()
  cache.begin(name, "ABCDEFGH", now: now)
  cache.enterBackground()
  cache.confirm("setup:0")
  #expect(cache.deadline == nil)
  cache.begin(name, "ABCDEFGH", now: now)
  cache.confirm("setup:0")
  cache.enterBackground()
  cache.endAttempt()
  #expect(cache.code(for: name, among: [name], now: now + .seconds(899)) == "ABCDEFGH")
  #expect(cache.code(for: name, among: [name], now: now + .seconds(900)) == nil)
}

@MainActor @Test func benchReconnectConsumesProofUntilFreshReply() {
  let name = "PROV_JPAB12"
  let cache = BenchReconnect()
  cache.begin(name, "ABCDEFGH")
  cache.confirm("setup:1")
  let deadline = cache.deadline
  cache.retry()
  #expect(cache.code(for: name, among: [name]) == nil)
  cache.confirm("setup:0")
  #expect(cache.deadline == deadline)
  #expect(cache.code(for: name, among: [name]) != nil)
  cache.retry()
  cache.endAttempt()
  cache.confirm("setup:0")
  #expect(cache.deadline == nil)
}

@Test func interruptedReplayDoesNotLeaveScreenSending() {
  var flow = WiFiFlow()
  _ = flow.begin(.sending)
  let allowed = flow.canSendReplay(sessionActive: false, command: "?")
  #expect(!allowed)
  #expect(flow.step == .failed)
  #expect(flow.diagnosticFailureStage == .disconnect)
}

@Test func replayScreenKeepsCancelWithoutAllowingPolling() {
  var flow = WiFiFlow()
  _ = flow.begin(.sending)
  #expect(flow.screen(replaying: true) == .networks)
  #expect(flow.screen(replaying: false) == .sending)
  #expect(!flow.permits("status"))
}

@Test func benchPairingIsLocalAndCannotConfirmRemotely() {
  var flow = WiFiFlow()
  #expect(!flow.permits("pair:1800000000"))
  _ = flow.begin(.networks)
  #expect(!flow.permits("pair:1800000000"))
  #expect(!flow.permits("pstop"))
  #expect(flow.permits("pair:1800000000", report: "GPS | WiFi:off setup:0 wc:1 pc:1 ps:idle\nGPS"))
  #expect(!flow.permits("pair:1800000000", report: "setup:0 wc:1 pc:1 ps:compare"))
  #expect(flow.permits("pstop", report: "setup:0 wc:1 pc:1 ps:compare"))
  #expect(!flow.permits("pstop", report: "setup:0 wc:1 pc:1 ps:proof"))
  #expect(!flow.permits("pair:1800000000", report: "setup:0 wc:1 pc:1 ps:idle ps:compare"))
  for bad in ["pair", "pair:180000000x", "pair:18000000000", "confirm", "accept"] {
    #expect(!flow.permits(bad))
    #expect(!flow.permits(bad, report: "setup:0 wc:1 pc:1 ps:idle"))
  }
}

@Test func savedNetworkControlsRequireAnActiveSession() {
  var flow = WiFiFlow()
  #expect(!flow.permits("woff"))
  _ = flow.begin(.networks)
  #expect(flow.permits("woff"))
  #expect(flow.permits("won"))
  #expect(!flow.permits("wipe"))
}

@Test func silentStatus() {
  var queue = BenchQueue<String>()
  let first = queue.start(nil)
  #expect(first && !queue.busy)
  let tick = queue.start(nil)
  let tap = queue.start("sim")
  let duplicate = queue.start("ride")
  #expect(!tick && !tap && !duplicate && queue.busy)
  let next = queue.finish()
  #expect(next == "sim")
  let started = queue.start(next)
  #expect(started && queue.busy)
  let last = queue.finish()
  #expect(last == nil && !queue.busy)
}

@Test func scanBench() {
  let name = "PROV_JP09AF", qr = "JP:09AF:ABCDEFGH2345"
  #expect(WiFiFlow.scan(qr, name) == "ABCDEFGH2345")
  #expect(WiFiFlow.scan(qr, "PROV_JP09AE") == nil)
  for bad in [qr + "X", "JP:09AF:ABCDEFGH2340", "JP:09AF:", "https://example.org"] {
    #expect(WiFiFlow.scan(bad, name) == nil)
  }
}

@Test func qrTargetUsesTheExactFreshlyAdvertisedIdentity() {
  let target = WiFiFlow.qrTarget("JP:09AF:QWERTYUI")
  #expect(target?.name == "PROV_JP09AF")
  #expect(target?.proof == "QWERTYUI")
  #expect(WiFiFlow.qrMatch(target, advertised: "PROV_JP09AF") == "QWERTYUI")
  #expect(WiFiFlow.qrMatch(target, advertised: "PROV_JP09AE") == nil)
  #expect(WiFiFlow.qrMatch(target, advertised: nil) == nil)
}

@Test func automaticLocalEnrollmentIsOnlyForAnExplicitNewAdd() {
  for report in [
    "GPS setup:0 wc:1 lt:open",
    "GPS setup:1 wc:0 lt:open"
  ] {
    #expect(WiFiFlow.canAutomaticallyEnroll(report: report, source: .qr, authenticated: true, attempted: false))
    #expect(WiFiFlow.canAutomaticallyEnroll(report: report, source: .manual, authenticated: true, attempted: false))
  }
  #expect(!WiFiFlow.canAutomaticallyEnroll(report: "setup:0 wc:1 lt:open", source: .reconnect, authenticated: true, attempted: false))
  #expect(!WiFiFlow.canAutomaticallyEnroll(report: "setup:0 wc:1 lt:open", source: .qr, authenticated: false, attempted: false))
  #expect(!WiFiFlow.canAutomaticallyEnroll(report: "setup:0 wc:1 lt:saved", source: .qr, authenticated: true, attempted: false))
  #expect(!WiFiFlow.canAutomaticallyEnroll(report: "setup:0 wc:1 lt:open", source: .qr, authenticated: true, attempted: true))
  #expect(!WiFiFlow.canAutomaticallyEnroll(report: "setup:1 wc:1 lt:open", source: .qr, authenticated: true, attempted: false))
}

@Test func automaticLocalEnrollmentIsConsumedOnceAfterTheStatusQueueReleases() {
  var enrollment = BenchAutoEnrollment()
  var queue = BenchQueue<() -> Void>()
  _ = queue.start({})
  #expect(queue.busy)
  #expect(enrollment.eligible(report: "setup:1 wc:0 lt:open", source: .qr, authenticated: true))
  _ = queue.finish()
  let first = enrollment.consume()
  let second = enrollment.consume()
  #expect(first)
  #expect(second == false)
}

@Test func verifiedReconnectMarksLocalTrustTrustedBeforeProvisioning() throws {
  let credential = try #require(LocalTrustCredential(id: "1234ABCD", secret: String(repeating: "C", count: 64)))
  var trust = LocalTrustFlow(credential: credential)
  #expect(!trust.isTrusted)
  #expect(trust.resume(report: "GPS setup:1 wc:0 lt:trusted") == .trusted)
  #expect(trust.isTrusted)
}

@Test func newQrAndManualBenchContractNormalizeBeforeSdk() {
  let name = "PROV_JP09AF"
  #expect(WiFiFlow.scan("JP:09AF:QWERTYUI", name) == "QWERTYUI")
  #expect(WiFiFlow.scan("JP:09AF:qwertyui", name) == nil)
  #expect(WiFiFlow.manual("QWER TYUI", name) == "QWERTYUI")
  #expect(WiFiFlow.manual("qwertyui", name) == "QWERTYUI")
  #expect(WiFiFlow.manual("09af qwertyui", name) == nil)
  #expect(WiFiFlow.manual("QWER  TYUI", name) == nil)
  #expect(WiFiFlow.manual("QWE RTYUI", name) == nil)
  #expect(WiFiFlow.manual("QWER TYU1", name) == nil)
  #expect(WiFiFlow.manual("ſbcdefgh", name) == nil)
  #expect(WiFiFlow.manual("ABCDABCDEFGH", "PROV_JPABCD") == "ABCDABCDEFGH")
  #expect(WiFiFlow.manual("09AF  QWERTYUI", name) == nil)
  #expect(WiFiFlow.manual("09AGQWERTYUI", name) == nil)
  let nonASCII = "09af ſſſſſſſſ"
  #expect(nonASCII.uppercased().count == 13)
  #expect(WiFiFlow.manual(nonASCII, name) == nil)
}

@Test func manualRetainsLegacyPairingCompatibility() {
  let name = "PROV_JP09AF"
  #expect(WiFiFlow.manual("ABCDEFGH2345", name) == "ABCDEFGH2345")
  #expect(WiFiFlow.manual("abcdefgh2345", name) == "ABCDEFGH2345")
}

@Test func diagnosticFailureStageIsRetainedAndSafe() {
  var flow = WiFiFlow()
  _ = flow.begin(.searching)
  flow.mark(.qr)
  flow.markSource(.qr)
  flow.fail(.secure2Session, category: .rejected)
  #expect(flow.step == .failed)
  #expect(flow.diagnosticFailureStage == .secure2Session)
  #expect(flow.diagnosticErrorCategory == .rejected)
  #expect(flow.diagnosticSource == .qr)
  flow.cancel()
  #expect(flow.diagnosticFailureStage == .secure2Session)
  #expect(flow.diagnosticErrorCategory == .rejected)
}

@Test func timeoutNeverRetainsRawCommands() {
  var flow = WiFiFlow()
  _ = flow.begin(.sending)
  flow.fail(.timeout, category: .timeout, operation: "replay d:0:abcd")
  #expect(flow.diagnosticTimeoutOperation == nil)
}

@Test func timeoutRetainsTheOperationAndFirstFailureWins() {
  var flow = WiFiFlow()
  _ = flow.begin(.sending)
  flow.fail(.timeout, category: .timeout, operation: "status")
  flow.fail(.disconnect, category: .transport, operation: "disconnect")
  #expect(flow.diagnosticFailureStage == .timeout)
  #expect(flow.diagnosticErrorCategory == .timeout)
  #expect(flow.diagnosticTimeoutOperation == "status")
}

@Test func firstStatusShowsOnlyTheATTByteUntilRetry() {
  for (domain, code, suffix) in [("CBATTErrorDomain", 4, " (ATT 0x04)"), ("CBATTErrorDomain", 17, " (ATT 0x11)"), ("CBATTErrorDomain", 256, ""), ("other", 4, "")] {
    var flow = WiFiFlow()
    let cause = NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: "synthetic private detail"])
    let category = BenchDiagnosticErrorCategory.sdk(.transport, underlying: cause)
    flow.fail(.firstStatusReply, category: category, underlying: cause)
    flow.fail(.disconnect, category: .transport)
    #expect(flow.diagnosticLabel == category.localizedLabel + suffix)
    _ = flow.begin(.searching)
    #expect(flow.diagnosticLabel == nil)
    flow.fail(.firstStatusReply, category: .attributeFailure)
    #expect(flow.diagnosticLabel == BenchDiagnosticErrorCategory.attributeFailure.localizedLabel)
  }
}

@Test func statusTransportDistinguishesTheMissingEndpoint() {
  let error = NSError(domain: "com.espressif.ble", code: 1, userInfo: [NSLocalizedDescriptionKey: "synthetic private detail"])
  #expect(BenchDiagnosticErrorCategory.sdk(.transport, underlying: error).rawValue == "missingEndpoint")
  #expect(BenchDiagnosticErrorCategory.sdk(.transport, underlying: NSError(domain: "CBATTErrorDomain", code: 3)).rawValue == "attributeFailure")
  #expect(BenchDiagnosticErrorCategory.sdk(.transport, underlying: NSError(domain: "CBErrorDomain", code: 7)).rawValue == "linkFailure")
  #expect(BenchDiagnosticErrorCategory.sdk(.transport, underlying: NSError(domain: "other", code: 1)) == .transport)
  #expect(BenchDiagnosticErrorCategory.sdk(.transport, underlying: NSError(domain: "com.espressif.ble", code: 2)) == .transport)
  #expect(BenchDiagnosticErrorCategory.sdk(.session, underlying: error) == .transport)
}

@Test func sdkFailureCategoriesAvoidRawErrorDetails() {
  #expect(BenchDiagnosticErrorCategory.sdk(.versionInfo) == .invalidResponse)
  #expect(BenchDiagnosticErrorCategory.sdk(.bleConnection) == .transport)
  #expect(BenchDiagnosticErrorCategory.sdk(.session) == .transport)
  #expect(BenchDiagnosticErrorCategory.sdk(.rejected) == .rejected)
  #expect(BenchDiagnosticErrorCategory.sdk(.transport) == .transport)
  #expect(BenchSDKFailure.versionInfo.diagnosticStage == .metadata)
  #expect(BenchSDKFailure.session.diagnosticStage == .secure2Session)
  #expect(BenchSDKFailure.bleConnection.diagnosticStage == .sdkConnection)
}

@Test func diagnosticLogMessagesAreFixedAllowlist() {
  #expect(BenchDiagnosticLog.allowedMessages == Set(BenchDiagnosticLog.allCases.map(\.rawValue)))
  #expect(BenchDiagnosticLog.allCases.allSatisfy { !$0.rawValue.contains("%") })
}

@Test func onlyBenchDevicesWithProof() {
  #expect(WiFiFlow.device("PROV_JP09AF"))
  #expect(!WiFiFlow.device("PROV_JP09AFx"))
  #expect(!WiFiFlow.device("PROV_JPGHIJ"))
  #expect(WiFiFlow.code("ABCDEFGH2345"))
  #expect(!WiFiFlow.code("ABCDEFGH1234"))
  #expect(!WiFiFlow.code("ABC"))
  #expect(WiFiFlow.secure(2, []))
  #expect(!WiFiFlow.secure(1, []))
  #expect(!WiFiFlow.secure(2, ["no_pop"]))
  #expect(!WiFiFlow.secure(2, ["no_sec"]))
  #expect(!WiFiFlow.secure(nil, []))
  #expect(!WiFiFlow.secure(0, []))
  #expect(!WiFiFlow.secure(1, ["no_pop"]))
  #expect(!WiFiFlow.secure(1, ["no_sec"]))
}

@Test func savedBootstrapStopsPollingUntilRestart() {
  var flow = WiFiFlow()
  let token = flow.begin(.networks)
  let saved = "GPS | WiFi:on setup:0 wc:1 pc:1 ps:idle lt:saved"
  #expect(flow.permits("status", report: "GPS lt:wait:000012"))
  #expect(!flow.permits("status", report: saved))
  #expect(!flow.permits("sim", report: saved))
  #expect(!flow.permits("pair:1800000000", report: saved))
  flow.cancel()
  let staleTimeout = flow.receive(token, .failed)
  #expect(!staleTimeout)
  _ = flow.begin(.networks)
  #expect(flow.permits("status", report: "GPS lt:trusted"))
}

@Test func silentRestartScanExpiresAndLateResultsCannotWin() throws {
  let credential = try #require(LocalTrustCredential(id: "09AF00C1", secret: String(repeating: "12", count: 32)))
  var reconnect = LocalTrustRestartReconnect(maxAttempts: 2)
  var flow = WiFiFlow()
  let token = reconnect.schedule(credential)
  let first = reconnect.beginDiscovery(token)
  #expect(first)
  #expect(reconnect.discoveryTimeoutSeconds == 15)
  let scan = flow.begin(.searching)
  let timedOut = flow.receive(scan, .failed)
  #expect(timedOut)
  let delay = reconnect.retry(token)
  #expect(delay != nil)
  let second = reconnect.beginDiscovery(token)
  #expect(second)
  let next = flow.begin(.searching)
  let stale = flow.receive(scan, .devices)
  #expect(!stale)
  let expired = flow.receive(next, .failed)
  #expect(expired)
  let exhausted = reconnect.retry(token)
  #expect(exhausted == nil)
  #expect(reconnect.phase == .failed)
}

@Test func savedTrustRestartReconnectIsExactBoundedAndCancellable() throws {
  let credential = try #require(LocalTrustCredential(
    id: "09AF00C1",
    secret: String(repeating: "12", count: 32)
  ))
  var reconnect = LocalTrustRestartReconnect(maxAttempts: 3)

  let first = reconnect.schedule(credential)
  #expect(reconnect.phase == .waiting)
  #expect(reconnect.grace == .seconds(5))
  let beganFirst = reconnect.beginDiscovery(first)
  #expect(beganFirst)
  #expect(reconnect.phase == .discovering)
  let duplicate = reconnect.select(from: [credential.deviceName, credential.deviceName], token: first)
  #expect(duplicate == nil)
  let firstDelay = reconnect.retry(first)
  #expect(firstDelay == .seconds(2))
  let beganSecond = reconnect.beginDiscovery(first)
  #expect(beganSecond)
  let selected = reconnect.select(from: ["PROV_JPT11111111", credential.deviceName], token: first)
  #expect(selected == credential)
  #expect(reconnect.phase == .connecting)
  let insecure = reconnect.authenticate(security: 1, session: true, report: "lt:trusted", token: first)
  #expect(!insecure)
  let secondDelay = reconnect.retry(first)
  #expect(secondDelay == .seconds(2))
  let beganThird = reconnect.beginDiscovery(first)
  #expect(beganThird)
  let exact = reconnect.select(from: [credential.deviceName], token: first)
  #expect(exact == credential)
  let stillSaved = reconnect.authenticate(security: 2, session: true, report: "lt:saved", token: first)
  #expect(!stillSaved)
  let authenticated = reconnect.authenticate(security: 2, session: true, report: "lt:trusted", token: first)
  #expect(authenticated)
  #expect(reconnect.phase == .trusted)

  let stale = reconnect.schedule(credential)
  reconnect.cancel()
  let cancelled = reconnect.beginDiscovery(stale)
  #expect(!cancelled)
  let fresh = reconnect.schedule(credential)
  #expect(fresh != stale)
  let old = reconnect.beginDiscovery(stale)
  #expect(!old)
  let one = reconnect.beginDiscovery(fresh)
  #expect(one)
  let delayOne = reconnect.retry(fresh)
  #expect(delayOne == .seconds(2))
  let two = reconnect.beginDiscovery(fresh)
  #expect(two)
  let delayTwo = reconnect.retry(fresh)
  #expect(delayTwo == .seconds(2))
  let three = reconnect.beginDiscovery(fresh)
  #expect(three)
  let exhausted = reconnect.retry(fresh)
  #expect(exhausted == nil)
  #expect(reconnect.phase == .failed)
}

@Test func benchControlOnlyWhenConnectedAndIdle() {
  var flow = WiFiFlow()
  #expect(!flow.permits("sim"))
  _ = flow.begin(.networks)
  for verb in ["sim", "ride", "pause", "resume", "stop", "gps", "status"] { #expect(flow.permits(verb)) }
  #expect(!flow.permits("reset"))
  _ = flow.begin(.sending)
  #expect(!flow.permits("status"))
  _ = flow.begin(.success)
  #expect(flow.permits("status"))
}

@Test func networkLimitsAndSessionIsolation() {
  #expect(WiFiFlow.valid("Lab", "testonly"))
  #expect(!WiFiFlow.valid("Lab", ""))
  #expect(!WiFiFlow.valid(String(repeating: "é", count: 17), "testonly"))
  #expect(!WiFiFlow.valid("Lab\u{0}", "testonly"))
  var flow = WiFiFlow()
  let first = flow.begin(.searching)
  let found = flow.receive(first, .devices)
  let late = flow.receive(first, .failed)
  #expect(found && !late)
  let second = flow.begin(.sending)
  flow.cancel()
  let stale = flow.receive(second, .success)
  #expect(!stale)
  #expect(flow.step == .idle)
  let third = flow.begin(.sending)
  let timeout = flow.receive(third, .failed)
  let duplicate = flow.receive(third, .success)
  #expect(timeout && !duplicate)
}
