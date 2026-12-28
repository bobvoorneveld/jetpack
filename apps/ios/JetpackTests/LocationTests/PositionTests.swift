import CoreLocation
import Foundation
import Testing

@testable import Jetpack

@MainActor struct PositionTests {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  func fix(_ accuracy: Double = 10, age: Double = 0, longitude: Double = 6.57) -> CLLocation {
    CLLocation(
      coordinate: .init(latitude: 53.22, longitude: longitude), altitude: 0,
      horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: Date().addingTimeInterval(-age)
    )
  }

  func write(_ samples: [Sample]) throws {
    let data = try samples.reduce(into: Data()) { result, sample in
      result.append(try JSONEncoder().encode(sample))
      result.append(10)
    }
    try data.write(to: file)
  }

  @Test func locationUpdatesRunOnlyWhileTheMapIsForegrounded() {
    let model = MapModel(file: file)
    model.setForeground(true, authorization: .authorizedAlways)
    #expect(model.wantsLocation)
    model.locationManager(CLLocationManager(), didUpdateLocations: [fix(90)])
    #expect(model.position?.horizontalAccuracy == 90 && model.last == nil)
    model.setForeground(false, authorization: .authorizedAlways)
    #expect(!model.wantsLocation && model.position == nil)
    model.setForeground(true, authorization: .denied)
    #expect(!model.wantsLocation)
  }

  @Test func phoneLocationUpdatesNeverExtendAnExistingMission() throws {
    let existing = Sample(
      lat: 53.21938, lon: 6.56821, time: Date().addingTimeInterval(-60), segment: UUID(),
      mission: UUID())
    try write([existing])
    let before = try Data(contentsOf: file)
    let model = MapModel(file: file)
    model.setForeground(true, authorization: .authorizedAlways)
    model.locationManager(CLLocationManager(), didUpdateLocations: [fix()])
    model.setForeground(false, authorization: .authorizedAlways)
    model.locationManager(CLLocationManager(), didUpdateLocations: [fix(longitude: 6.59)])
    #expect(model.position == nil)
    #expect(try Data(contentsOf: file) == before)
    #expect(model.last?.time == existing.time)
  }

  @Test func readsExistingMissionsWithoutBridgingTheirSegments() throws {
    let mission = UUID()
    let firstSegment = UUID()
    let secondSegment = UUID()
    try write([
      Sample(lat: 53.22, lon: 6.57, time: Date(), segment: firstSegment, mission: mission),
      Sample(lat: 53.22, lon: 6.571, time: Date(), segment: firstSegment, mission: mission),
      Sample(lat: 53.22, lon: 6.59, time: Date(), segment: secondSegment, mission: mission),
      Sample(lat: 53.22, lon: 6.591, time: Date(), segment: secondSegment, mission: mission),
    ])
    let model = MapModel(file: file)
    #expect(model.trail.map(\.count) == [2, 2])
    #expect(!model.sparks.isEmpty && !model.sectors.isEmpty)
  }

  @Test func ignoresStaleAndInvalidPositions() {
    let model = MapModel(file: file)
    model.setForeground(true, authorization: .authorizedAlways)
    model.locationManager(CLLocationManager(), didUpdateLocations: [fix(age: 120), fix(-1)])
    #expect(model.position == nil)
  }

  @Test func displaysForegroundPositionWithoutChangingThePrivateMap() {
    let model = MapModel(file: file)
    model.setForeground(true, authorization: .authorizedAlways)
    let point = fix()
    model.locationManager(CLLocationManager(), didUpdateLocations: [point])
    #expect(model.position?.coordinate.longitude == point.coordinate.longitude)
    #expect(model.last == nil && model.sparks.isEmpty && model.sectors.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}
