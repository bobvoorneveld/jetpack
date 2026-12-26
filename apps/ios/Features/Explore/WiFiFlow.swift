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

struct WiFiFlow {
  static func scan(_ text: String, _ name: String) -> String? {
    guard text.utf8.count == 20, device(name) else { return nil }
    let proof = String(text.suffix(12))
    return code(proof) && text == "JP:\(name.suffix(4)):\(proof)" ? proof : nil
  }
  enum Step { case idle, searching, devices, connecting, networks, sending, success, failed }
  private(set) var step = Step.idle
  private var generation = 0
  static func device(_ name: String) -> Bool {
    name.hasPrefix("PROV_JP") && name.count == 11 && name.suffix(4).allSatisfy { "0123456789ABCDEF".contains($0) }
  }
  static func code(_ proof: String) -> Bool {
    proof.count == 12 && proof.allSatisfy { "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".contains($0) }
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
    generation += 1
    step = target
    return generation
  }
  mutating func receive(_ token: Int, _ target: Step) -> Bool {
    guard generation == token else { return false }
    _ = begin(target)
    return true
  }
  func permits(_ command: String) -> Bool {
    (step == .networks || step == .success) &&
      ["status", "sim", "ride", "pause", "resume", "stop", "gps"].contains(command)
  }
  mutating func cancel() { _ = begin(.idle) }
}
