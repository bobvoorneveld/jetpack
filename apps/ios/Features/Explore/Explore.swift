import MapKit
import SwiftUI

extension LayerMode {
  var switched: LayerMode { self == .sectors ? .sparks : .sectors }
}

struct Explore: View {
  @StateObject private var rec = Recorder()
  @AppStorage("mapLayers") private var layers: LayerMode = .both
  @AppStorage("mapTheme") private var theme: MapTheme = .nightFlight
  #if os(iOS) && DEBUG
  @State private var showBench = false
  #endif
  @State private var confirmReset = false
  @AppStorage("instrument") private var instrument = 0
  @Environment(\.scenePhase) private var lifecycle

  var body: some View {
    ZStack {
      if instrument == 0 {
        WorldMap(rec: rec, layers: layers, theme: theme).ignoresSafeArea()
      } else {
        Color.black.ignoresSafeArea()
        InstrumentView(rec: rec, round: instrument == 1, sectors: layers == .sectors)
      }
      VStack(spacing: 8) {
        HStack {
          Picker(
            "Layer",
            selection: Binding(
              get: { instrument != 0 && layers == .both ? .sparks : layers }, set: { layers = $0 })
          ) {
            if instrument == 0 { Text("Both").tag(LayerMode.both) }
            Text("Sparks · \(rec.sparks.count)").tag(LayerMode.sparks)
            Text("Sectors · \(rec.sectors.count)").tag(LayerMode.sectors)
          }.pickerStyle(.segmented)
          Menu {
            #if os(iOS) && DEBUG
            Button("Jetpack debug") { showBench = true }
            #endif
            Picker("Display", selection: $instrument) {
              Text("Map").tag(0)
              Text("Jetpack · 240 × 240").tag(1)
              Text("OLED · 128 × 64").tag(2)
            }
            Divider()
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
            if instrument != 0 {
              Button {
                layers = layers.switched
              } label: {
                Label(
                  layers == .sectors ? LocalizedStringKey("Spark") : LocalizedStringKey("Sector"),
                  systemImage: "arrow.triangle.2.circlepath")
              }.buttonStyle(.bordered).tint(.mint)
            }
            Button {
              if rec.phase == .active { rec.stop(paused: true) } else { rec.start() }
            } label: {
              let title: LocalizedStringKey =
                rec.phase == .active ? "Pause" : rec.phase == .paused ? "Resume" : "Start Mission"
              Text(title).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(.teal).disabled(!rec.wantsLocation)
            if rec.phase != .idle || instrument != 0 {
              Button("Stop", role: .destructive) { rec.stop() }.buttonStyle(.bordered).disabled(
                rec.phase == .idle)
            }
          }.controlSize(.large)
        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
      }.padding(.horizontal, 14).padding(.vertical, 8)
    }
    .preferredColorScheme(instrument != 0 || theme == .nightFlight ? .dark : nil)
    #if os(iOS) && DEBUG
    .sheet(isPresented: $showBench) { WiFiSetup() }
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
