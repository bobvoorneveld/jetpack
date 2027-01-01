import MapKit
import SwiftUI

struct CompanionNavigation {
  enum Page { case explore, rides }
  private(set) var page = Page.explore
  var showBench = false
  var showsMap: Bool { page == .explore }
  mutating func select(_ destination: Page) { page = destination }
  mutating func openDebug() { showBench = true }
  func openJetpack(_ control: (() -> Void)?) {
    guard !showBench else { return }
    control?()
  }
}

struct Explore: View {
  @StateObject private var map: MapModel
  @AppStorage("mapLayers") private var layers: LayerMode = .both
  @AppStorage("mapTheme") private var theme: MapTheme = .nightFlight
  @AppStorage("instrument") private var legacyInstrument = 0
  @State private var navigation = CompanionNavigation()
  // Only a live session owner can supply this. Saved credentials are not reachability.
  private let accessoryControl: (() -> Void)?
  #if os(iOS) && DEBUG
  @State private var reconnect = BenchReconnect()
  #endif
  @State private var confirmReset = false
  @Environment(\.scenePhase) private var lifecycle

  init(map: MapModel = MapModel(), defaults: UserDefaults = .standard,
       accessoryControl: (() -> Void)? = nil) {
    self.accessoryControl = accessoryControl
    _map = StateObject(wrappedValue: map)
    _layers = AppStorage(wrappedValue: .both, "mapLayers", store: defaults)
    _theme = AppStorage(wrappedValue: .nightFlight, "mapTheme", store: defaults)
    _legacyInstrument = AppStorage(wrappedValue: 0, "instrument", store: defaults)
  }

  func mapContent(forLegacyInstrument _: Int) -> WorldMap {
    WorldMap(model: map, layers: layers, theme: theme)
  }

  private var explorePage: some View {
    ZStack {
      mapContent(forLegacyInstrument: legacyInstrument).ignoresSafeArea()
      VStack(spacing: 8) {
        HStack {
          Picker(
            "Layer",
            selection: $layers
          ) {
            Text("Both").tag(LayerMode.both)
            Text("Sparks · \(map.sparks.count)").tag(LayerMode.sparks)
            Text("Sectors · \(map.sectors.count)").tag(LayerMode.sectors)
          }.pickerStyle(.segmented)
          Menu {
            #if os(iOS) && DEBUG
            Button("Jetpack debug") { navigation.openDebug() }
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
            }
            .disabled(!map.canReset)
          } label: {
            Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44)
          }
          .accessibilityLabel("Settings")
        }.padding(.leading, 10).background(.regularMaterial, in: Capsule())
        Spacer()
      }.padding(.horizontal, 14).padding(.vertical, 8)
    }
  }

  private var ridesPage: some View {
    NavigationStack {
      Group {
        if let rides = map.rides {
          if rides.isEmpty {
            ContentUnavailableView("No local rides", systemImage: "bicycle",
              description: Text("Only rides stored on this iPhone appear here."))
          } else {
            List {
              Section {
                ForEach(rides) { ride in
                  VStack(alignment: .leading, spacing: 4) {
                    Text(ride.start, format: .dateTime.day().month().year().hour().minute())
                      .font(.headline)
                    Text("GPS points: \(ride.fixes)").foregroundStyle(.secondary)
                  }.accessibilityElement(children: .combine)
                }
              } footer: {
                Text("Only rides stored on this iPhone appear here.")
              }
            }
          }
        } else {
          ContentUnavailableView("Local rides unavailable", systemImage: "exclamationmark.triangle",
            description: Text(MapPersistenceError.load.message))
        }
      }.navigationTitle("Rides")
    }
  }

  private func tab(_ page: CompanionNavigation.Page, _ title: LocalizedStringKey,
                   _ symbol: String) -> some View {
    let selected = navigation.page == page
    return Button { navigation.select(page) } label: {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.title2).symbolVariant(selected ? .fill : .none)
        Text(title).font(.caption.weight(selected ? .bold : .regular))
          .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(selected ? Color.primary : Color.secondary)
      .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }
    .accessibilityLabel(Text(title))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var bottomBar: some View {
    HStack(spacing: 8) {
      tab(.explore, "Explore", "map")
      Button { navigation.openJetpack(accessoryControl) } label: {
        Image("LaunchDelta").renderingMode(.original).resizable().scaledToFit()
          .frame(width: 64, height: 64).background(Color("Space"), in: Circle())
          .saturation(accessoryControl == nil ? 0 : 1)
          .opacity(accessoryControl == nil ? 0.65 : 1)
      }
      .disabled(accessoryControl == nil)
      .accessibilityLabel("Jetpack")
      .accessibilityValue(accessoryControl == nil ? Text("Unavailable") : Text(""))
      .offset(y: -14)
      tab(.rides, "Rides", "bicycle")
    }
    .buttonStyle(.plain).padding(.horizontal).padding(.bottom, 4)
    .background(.regularMaterial).padding(.top, 14)
  }

  var body: some View {
    ZStack {
      explorePage.opacity(navigation.showsMap ? 1 : 0)
        .allowsHitTesting(navigation.showsMap).accessibilityHidden(!navigation.showsMap)
      if !navigation.showsMap { ridesPage }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
    .preferredColorScheme(theme == .nightFlight ? .dark : nil)
    #if os(iOS) && DEBUG
    .sheet(isPresented: $navigation.showBench) { WiFiSetup(reconnect: reconnect) }
    .onChange(of: lifecycle) { if lifecycle == .background { reconnect.enterBackground() } }
    .task(id: reconnect.deadline) {
      guard let deadline = reconnect.deadline else { return }
      do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
      if reconnect.deadline == deadline { reconnect.clear() }
    }
    #endif
    .alert("Reset your world?", isPresented: $confirmReset) {
      Button("Cancel", role: .cancel) {}
      Button("Delete everything", role: .destructive) { map.resetWorld() }
    } message: {
      Text(
        "All local tracks, Sparks and Sectors will be permanently deleted. This cannot be undone.")
    }
    .alert(item: Binding(
      get: { map.persistenceError },
      set: { if $0 == nil { map.dismissPersistenceError() } }
    )) { error in
      Alert(
        title: Text(error.title),
        message: Text(error.message),
        dismissButton: .default(Text("OK"), action: map.dismissPersistenceError)
      )
    }
    .onChange(of: lifecycle, initial: true) {
      if lifecycle != .inactive { map.setForeground(lifecycle == .active && navigation.showsMap) }
    }
    .onChange(of: navigation.page) {
      map.setForeground(lifecycle == .active && navigation.showsMap)
    }
  }
}
