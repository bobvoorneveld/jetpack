import Foundation
import SwiftUI
import Testing

@testable import Jetpack

@Test(arguments: [1, 2])
@MainActor func legacyInstrumentPreferenceRendersWorldMap(_ instrument: Int) {
  let suiteName = "ExploreTests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: suiteName)!
  defer { defaults.removePersistentDomain(forName: suiteName) }
  defaults.set(instrument, forKey: "instrument")
  defaults.set(LayerMode.sectors.rawValue, forKey: "mapLayers")
  defaults.set(MapTheme.standard.rawValue, forKey: "mapTheme")

  let recorder = Recorder(
    file: FileManager.default.temporaryDirectory.appendingPathComponent("ExploreTests-\(UUID())"))
  let explore = Explore(recorder: recorder, defaults: defaults)
  let map: WorldMap = explore.mapContent(forLegacyInstrument: instrument)

  #expect(map.layers == .sectors)
  #expect(map.theme == .standard)
}

@Test func missionTrailMatchesCyanMockup() {
  #expect(MapTheme.nightFlight.trailColor == Color(red: 58.0 / 255, green: 239.0 / 255, blue: 1))
  #expect(MapTheme.standard.trailColor != MapTheme.nightFlight.trailColor)
}

@Test func visitedSectorStandsOutWithoutHidingSparks() {
  let visited = SectorStyle(seen: true, fresh: false, layers: .both)
  let unknown = SectorStyle(seen: false, fresh: false, layers: .both)
  let solo = SectorStyle(seen: true, fresh: false, layers: .sectors)
  #expect((0.22...0.32).contains(visited.fill))
  #expect(solo.fill >= 0.35)
  #expect(visited.width == unknown.width)
  #expect(SectorStyle(seen: true, fresh: true, layers: .both).width == unknown.width)
  #expect(unknown.fill == 0 && unknown.opacity <= 0.4)
}

@Test func quietMapIsDefaultAndStandardRemainsAvailable() {
  #expect(MapTheme(saved: nil) == .nightFlight)
  #expect(MapTheme(saved: "standard") == .standard)
  #expect(MapTheme(saved: "unknown") == .nightFlight)
  #expect(!MapTheme.nightFlight.showsPlaces)
  #expect(MapTheme.standard.showsPlaces)
}
