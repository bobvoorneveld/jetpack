import Foundation
import Testing

@testable import Jetpack

@MainActor struct CompanionTests {
  private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  @Test func offlineTabsKeepDebugIndependentOfAccessoryControl() {
    var nav = CompanionNavigation()
    #expect(nav.showsMap)
    nav.select(.rides)
    #expect(nav.page == .rides && !nav.showsMap)
    nav.openJetpack(nil)
    #expect(!nav.showBench)
    nav.select(.explore)
    #expect(nav.showsMap)
    nav.openDebug()
    #expect(nav.showBench)
    var taps = 0
    nav.openJetpack { taps += 1 }
    #expect(taps == 0)
  }

  @Test func onlyAnExplicitTapCanInvokeAvailableControls() {
    var nav = CompanionNavigation()
    var taps = 0
    nav.select(.rides)
    #expect(taps == 0)
    nav.openJetpack { taps += 1 }
    nav.openJetpack(nil)
    #expect(taps == 1)
    #expect(nav.page == .rides && !nav.showBench)
  }

  @Test func companionLabelsInBothLanguages() throws {
    #if SWIFT_PACKAGE && os(macOS)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "Resources/Localization")
    #else
    let root = try #require(Bundle.main.resourceURL)
    #endif
    let labels = ["Explore": "Verkennen", "Jetpack": "Jetpack", "Rides": "Ritten",
      "Unavailable": "Niet beschikbaar", "No local rides": "Geen lokale ritten",
      "Local rides unavailable": "Lokale ritten niet beschikbaar",
      "GPS points: %lld": "Gps-punten: %lld",
      "Only rides stored on this iPhone appear here.": "Hier zie je alleen ritten die op deze iPhone zijn opgeslagen."]
    for language in ["en", "nl"] {
      let url = root.appending(path: "\(language).lproj/Localizable.strings")
      let strings = try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: url))
      for (key, dutch) in labels {
        #expect(strings[key] == (language == "nl" ? dutch : key))
      }
    }
  }

  @Test func localRidesGroupByMissionNotSegmentAndPreserveSource() throws {
    let first = UUID(), second = UUID()
    func sample(_ id: UUID?, _ seconds: Double) -> Sample {
      Sample(lat: 53.21938, lon: 6.56821, time: Date(timeIntervalSince1970: seconds),
             segment: UUID(), mission: id)
    }
    let samples = [sample(first, 20), sample(second, 30), sample(first, 10), sample(nil, 40)]
    let data = try samples.reduce(into: Data()) { bytes, sample in
      bytes.append(try JSONEncoder().encode(sample))
      bytes.append(10)
    }
    try data.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let map = MapModel(file: file)
    #expect(map.last?.time == samples.last?.time)
    #expect(!map.sparks.isEmpty && !map.sectors.isEmpty)
    #expect(try Data(contentsOf: file) == data)
    #expect(map.rides == [LocalRide(id: second, start: samples[1].time, fixes: 1),
                          LocalRide(id: first, start: samples[2].time, fixes: 2)])
    let failed = MapModel(store: MissionStore(file: file, remove: { _ in throw CocoaError(.fileWriteUnknown) }))
    failed.resetWorld()
    #expect(failed.rides == map.rides)
    map.resetWorld()
    #expect(map.rides == [])
  }

  @Test func unreadableIsNotEmptyEvenAfterDismissingAlert() throws {
    #expect(MapModel(file: file).rides == [])
    try Data("broken".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let map = MapModel(file: file)
    map.dismissPersistenceError()
    map.resetWorld()
    #expect(map.rides == nil)
    #expect(try Data(contentsOf: file) == Data("broken".utf8))
  }
}
