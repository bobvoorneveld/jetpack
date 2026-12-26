import Testing
@testable import Jetpack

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
