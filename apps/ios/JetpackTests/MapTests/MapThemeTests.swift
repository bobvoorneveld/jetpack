import SwiftUI
import Testing

@testable import Jetpack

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
