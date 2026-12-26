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
  @Test func foregroundPreviewAndPausedPreviewNeverRecord() {
    let recorder = Recorder(file: file)
    recorder.setForeground(true, authorization: .authorizedAlways)
    #expect(recorder.wantsLocation)
    recorder.stop(paused: true)
    #expect(recorder.wantsLocation)
    recorder.locationManager(CLLocationManager(), didUpdateLocations: [fix(90)])
    #expect(recorder.position?.horizontalAccuracy == 90 && recorder.last == nil)
    recorder.setForeground(false, authorization: .authorizedAlways)
    #expect(!recorder.wantsLocation && recorder.position == nil)
    recorder.setForeground(true, authorization: .denied)
    #expect(!recorder.wantsLocation)
  }
  @Test func backgroundRecordingOnlyDuringAnActiveMission() throws {
    let recorder = Recorder(file: file)
    defer {
      recorder.stop()
      recorder.resetWorld()
    }
    recorder.setForeground(true, authorization: .authorizedAlways)
    recorder.start()
    recorder.setForeground(false, authorization: .authorizedAlways)
    #expect(recorder.phase == .active && recorder.wantsLocation)
    recorder.locationManager(CLLocationManager(), didUpdateLocations: [fix()])
    #expect(try MissionStore(file: file).load().count == 1)
    recorder.stop(paused: true)
    #expect(!recorder.wantsLocation)
    recorder.locationManager(CLLocationManager(), didUpdateLocations: [fix()])
    #expect(try MissionStore(file: file).load().count == 1)
  }
  @Test func highlightsOnlyFirstVisitsAcrossPauseStopAndReload() throws {
    let rec = Recorder(file: file)
    defer {
      rec.stop()
      rec.resetWorld()
    }
    let manager = CLLocationManager()
    rec.setForeground(true, authorization: .authorizedAlways)
    rec.start()
    rec.locationManager(manager, didUpdateLocations: [fix()])
    #expect(!rec.newSparks.isEmpty && !rec.newSectors.isEmpty)
    let previous = rec.sparks
    rec.stop()
    rec.start()
    rec.locationManager(manager, didUpdateLocations: [fix()])
    #expect(rec.newSparks.isEmpty && rec.newSectors.isEmpty)
    rec.stop(paused: true)
    rec.start()
    rec.locationManager(manager, didUpdateLocations: [fix(longitude: 6.62)])
    rec.stop()
    let restored = Recorder(file: file)
    #expect(restored.newSparks == restored.sparks.subtracting(previous))
    #expect(restored.newSparks.count == 1 && restored.newSectors.count == 1)
    restored.resetWorld()
    #expect(restored.newSparks.isEmpty && restored.newSectors.isEmpty)
  }
  @Test func trailIncludesOnlyCurrentMissionAndNeverBridgesPauses() {
    let rec = Recorder(file: file)
    defer {
      rec.stop()
      rec.resetWorld()
    }
    let manager = CLLocationManager()
    rec.setForeground(true, authorization: .authorizedAlways)
    rec.start()
    rec.locationManager(manager, didUpdateLocations: [fix(), fix(longitude: 6.571)])
    rec.stop(paused: true)
    rec.start()
    rec.locationManager(manager, didUpdateLocations: [fix(longitude: 6.59), fix(longitude: 6.591)])
    rec.stop()
    #expect(rec.trail.map { $0.count } == [2, 2])
    #expect(Recorder(file: file).trail.map { $0.count } == [2, 2])
    rec.start()
    #expect(rec.trail.isEmpty)
  }
  @Test func ignoresStaleAndInvalidPositions() {
    let recorder = Recorder(file: file)
    recorder.locationManager(CLLocationManager(), didUpdateLocations: [fix(age: 120), fix(-1)])
    #expect(recorder.position == nil)
  }
  @Test func displaysPositionBeforeStartingWithoutRecording() {
    let recorder = Recorder(file: file)
    let point = fix()
    recorder.locationManager(CLLocationManager(), didUpdateLocations: [point])
    #expect(
      recorder.position?.coordinate.longitude == point.coordinate.longitude,
      "A live position should be available before Start Mission")
    #expect(recorder.last == nil && recorder.sparks.isEmpty && recorder.sectors.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}
