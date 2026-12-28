import MapKit
import SwiftUI

struct Explore: View {
  @StateObject private var rec: Recorder
  @AppStorage("mapLayers") private var layers: LayerMode = .both
  @AppStorage("mapTheme") private var theme: MapTheme = .nightFlight
  @AppStorage("instrument") private var legacyInstrument = 0
  #if os(iOS) && DEBUG
  @State private var showBench = false
  @State private var reconnect = BenchReconnect()
  #endif
  @State private var confirmReset = false
  @Environment(\.scenePhase) private var lifecycle

  init(recorder: Recorder = Recorder(), defaults: UserDefaults = .standard) {
    _rec = StateObject(wrappedValue: recorder)
    _layers = AppStorage(wrappedValue: .both, "mapLayers", store: defaults)
    _theme = AppStorage(wrappedValue: .nightFlight, "mapTheme", store: defaults)
    _legacyInstrument = AppStorage(wrappedValue: 0, "instrument", store: defaults)
  }

  func mapContent(forLegacyInstrument _: Int) -> WorldMap {
    WorldMap(rec: rec, layers: layers, theme: theme)
  }

  var body: some View {
    ZStack {
      mapContent(forLegacyInstrument: legacyInstrument).ignoresSafeArea()
      VStack(spacing: 8) {
        HStack {
          Picker(
            "Layer",
            selection: $layers
          ) {
            Text("Both").tag(LayerMode.both)
            Text("Sparks · \(rec.sparks.count)").tag(LayerMode.sparks)
            Text("Sectors · \(rec.sectors.count)").tag(LayerMode.sectors)
          }.pickerStyle(.segmented)
          Menu {
            #if os(iOS) && DEBUG
            Button("Jetpack debug") { showBench = true }
            #endif
            Picker("Map style", selection: $theme) {
              Text("Night Flight").tag(MapTheme.nightFlight)
              Text("Standard").tag(MapTheme.standard)
            }
            Divider()
            Button(role: .destructive) {
              confirmReset = true
            } label: {
              Label("Start over…", systemImage: "trash")
            }.disabled(rec.phase == .active)
          } label: {
            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
          }
          .accessibilityLabel("Settings")
        }.padding(.leading, 10).background(.regularMaterial, in: Capsule())
        Spacer()
        VStack(spacing: 8) {
          if let fix = rec.position {
            Text("GPS ±\(Int(fix.horizontalAccuracy)) m").font(.caption.monospacedDigit())
              .foregroundStyle(fix.horizontalAccuracy > 50 ? Color.orange : .secondary)
          }
          Text(rec.notice).font(.subheadline).multilineTextAlignment(.center)
          HStack {
            Button {
              if rec.phase == .active { rec.stop(paused: true) } else { rec.start() }
            } label: {
              let title: LocalizedStringKey =
                rec.phase == .active ? "Pause" : rec.phase == .paused ? "Resume" : "Start Mission"
              Text(title).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(.teal).disabled(!rec.wantsLocation)
            if rec.phase != .idle {
              Button("Stop", role: .destructive) { rec.stop() }.buttonStyle(.bordered).disabled(
                rec.phase == .idle)
            }
          }.controlSize(.large)
        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
      }.padding(.horizontal, 14).padding(.vertical, 8)
    }
    .preferredColorScheme(theme == .nightFlight ? .dark : nil)
    #if os(iOS) && DEBUG
    .sheet(isPresented: $showBench) { WiFiSetup(reconnect: reconnect) }
    .onChange(of: lifecycle) { if lifecycle == .background { reconnect.enterBackground() } }
    .task(id: reconnect.deadline) {
      guard let deadline = reconnect.deadline else { return }
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      if reconnect.deadline == deadline { reconnect.clear() }
    }
    #endif
    .alert("Reset your world?", isPresented: $confirmReset) {
      Button("Cancel", role: .cancel) {}
      Button("Delete everything", role: .destructive) { rec.resetWorld() }
    } message: {
      Text(
        "All local tracks, Sparks and Sectors will be permanently deleted. This cannot be undone.")
    }
    .onChange(of: lifecycle, initial: true) {
      if lifecycle != .inactive { rec.setForeground(lifecycle == .active) }
    }
  }
}
