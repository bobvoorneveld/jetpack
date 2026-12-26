#if os(iOS) && DEBUG
import SwiftUI
import Combine
import ESPProvision
import VisionKit
import AVFoundation

// Keep one outstanding SDK operation: encrypted requests share session state.
@MainActor private final class BenchLink: ObservableObject {
  @Published var flow = WiFiFlow()
  @Published var devices: [ESPDevice] = []
  @Published var report = ""
  @Published private var queue = BenchQueue<() -> Void>()
  var busy: Bool { queue.busy }
  private var peer: ESPDevice?
  private let manager = ESPProvisionManager.shared

  func close(failed: Bool = false) {
    flow.cancel()
    let old = peer
    peer = nil
    manager.stopESPDevicesSearch()
    old?.proofOfPossession = nil
    old?.disconnect()
    devices = []; report = ""; queue = .init()
    if failed { _ = flow.begin(.failed) }
  }

  private func begin(_ step: WiFiFlow.Step, seconds: Double = 15) -> Int {
    let token = flow.begin(step)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self, self.flow.receive(token, .failed) else { return }
      self.close(failed: true)
    }
    return token
  }

  func search() {
    manager.enableLogs(false)
    let token = begin(.searching)
    manager.searchESPDevices(devicePrefix: "PROV_JP", transport: .ble, security: .secure2) { [weak self] list, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, .devices) else { return }
        self.devices = (list ?? []).filter { WiFiFlow.device($0.name) }
        if error != nil || self.devices.isEmpty { self.close(failed: true) }
      }
    }
  }

  func connect(_ device: ESPDevice, proof: String) {
    guard flow.step == .devices, WiFiFlow.code(proof) else { return }
    manager.stopESPDevicesSearch()
    peer = device
    let token = begin(.connecting, seconds: 30)
    device.username = "wifiprov"
    device.proofOfPossession = proof
    device.connect { [weak self, weak device] state in
      DispatchQueue.main.async {
        guard let self, let device, self.peer === device else { return }
        guard case .connected = state else { self.close(failed: true); return }
        guard self.flow.receive(token, .networks) else { return }
        device.proofOfPossession = nil
        let prov = device.versionInfo?["prov"] as? [String: Any]
        guard device.security == .secure2, device.isSessionEstablished(),
              WiFiFlow.secure(prov?["sec_ver"] as? Int, device.capabilities) else {
          self.close(failed: true); return
        }
        self.send("status")
      }
    }
  }

  func send(_ verb: String) {
    guard let peer, !busy, flow.permits(verb), peer.isSessionEstablished() else { return }
    let action: (() -> Void)? = verb == "status" ? nil : { [weak self] in self?.send(verb) }
    guard queue.start(action) else { return }
    let step = flow.step
    let token = begin(step)
    peer.sendData(path: "jp-debug", data: Data(verb.utf8)) { [weak self] data, error in
      DispatchQueue.main.async {
        guard let self, self.flow.receive(token, step) else { return }
        guard error == nil, let data, data.count <= 320, let text = String(data: data, encoding: .utf8) else {
          self.close(failed: true); return
        }
        if verb == "status", self.report != text { self.report = text }
        let next = self.queue.finish()
        next?()
      }
    }
  }

  func provision(_ ssid: String, _ password: String) {
    guard let peer, !busy, flow.step == .networks, peer.isSessionEstablished(),
          report.contains("setup:1"), WiFiFlow.valid(ssid, password) else { return }
    guard queue.start({ [weak self] in self?.provision(ssid, password) }) else { return }
    let token = begin(.sending, seconds: 60)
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
}

struct WiFiSetup: View {
  @State private var scanning = false
  @State private var manual = false
  @StateObject private var link = BenchLink()
  @State private var proof = ""
  @State private var ssid = ""
  @State private var password = ""
  @Environment(\.dismiss) private var dismiss
  private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

  var body: some View {
    NavigationStack {
      Form {
        switch link.flow.step {
        case .idle, .failed:
          if link.flow.step == .failed { Text("Connection failed. Check Bluetooth and the display code.") }
          Text("Press BOOT after startup. Match the name on the display.")
          Button("Find Jetpack") { link.search() }
        case .devices:
          Button("Scan QR code") {
            Task {
              let allowed = await AVCaptureDevice.requestAccess(for: .video)
              guard link.flow.step == .devices else { return }
              scanning = allowed && DataScannerViewController.isSupported && DataScannerViewController.isAvailable
              manual = !scanning
            }
          }
          if manual { Text("Enter the display code manually.") }
          SecureField("Display code", text: $proof).textInputAutocapitalization(.characters)
          ForEach(link.devices.indices, id: \.self) { i in
            Button(link.devices[i].name) { link.connect(link.devices[i], proof: proof); proof = "" }
              .disabled(!WiFiFlow.code(proof))
          }
        case .networks, .success:
          Text(verbatim: link.report).font(.system(.footnote, design: .monospaced))
          Section {
            Button("Start simulation") { link.send("sim") }
            Button("Replay USB route") { link.send("ride") }
            Button("Pause") { link.send("pause") }
            Button("Resume") { link.send("resume") }
            Button("Stop") { link.send("stop") }
            Button("GPS screen") { link.send("gps") }
          }.disabled(link.busy || link.report.isEmpty)
          if link.flow.step == .success { Text("Wi-Fi connected") }
          else if link.report.contains("setup:1") {
            Section("Wi-Fi · 2.4 GHz") {
              TextField("Network name", text: $ssid).textInputAutocapitalization(.never).autocorrectionDisabled()
              SecureField("Wi-Fi password", text: $password)
              Button("Set up Wi-Fi") { link.provision(ssid, password); password = "" }
                .disabled(link.busy || !WiFiFlow.valid(ssid, password))
            }
          }
        default: ProgressView()
        }
      }
      .navigationTitle("Jetpack debug")
      .sheet(isPresented: $scanning) {
        PairScanner { text in
          guard scanning else { return }
          scanning = false
          let matches = link.devices.filter { WiFiFlow.scan(text, $0.name) != nil }
          guard matches.count == 1, let device = matches.first,
                let code = WiFiFlow.scan(text, device.name) else { manual = true; return }
          proof = ""
          link.connect(device, proof: code)
        }.presentationDetents([.medium]).presentationDragIndicator(.visible)
      }
      .toolbar { Button("Disconnect") { dismiss() } }
      .onReceive(timer) { _ in link.send("status") }
      .onDisappear { link.close(); proof = ""; password = "" }
    }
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
    catch { DispatchQueue.main.async { [weak coordinator = context.coordinator] in coordinator?.result?("") } }
    return scanner
  }
  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}
  static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
    coordinator.result = nil
    scanner.stopScanning()
  }
}
#endif
