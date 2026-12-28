import Foundation
import Testing

@testable import Jetpack

@MainActor struct ResetTests {
  private func encoded(_ sample: Sample) throws -> Data {
    try JSONEncoder().encode(sample)
  }

  @Test func resetsBothLayersAndLegacyTrack() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sample = Sample(lat: 53.21938, lon: 6.56821, time: Date(), segment: UUID())
    try JSONEncoder().encode(sample).write(to: file)
    let map = MapModel(file: file)
    #expect(map.last != nil && !map.sparks.isEmpty && !map.sectors.isEmpty)
    map.resetWorld()
    #expect(map.last == nil && map.sparks.isEmpty && map.sectors.isEmpty)
    let restored = MapModel(file: file)
    #expect(restored.last == nil && restored.sparks.isEmpty && restored.sectors.isEmpty)
    restored.resetWorld()
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func missingStoreStartsEmptyWithoutAnError() {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    let map = MapModel(file: file)

    #expect(map.persistenceError == nil)
    #expect(map.canReset)
    #expect(map.sparks.isEmpty && map.sectors.isEmpty)
  }

  @Test func malformedPartialLineReportsLoadFailureAndDisablesReset() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sample = Sample(lat: 53.21938, lon: 6.56821, time: Date(), segment: UUID())
    var contents = try encoded(sample)
    contents.append(Data("\n{\"lat\":".utf8))
    try contents.write(to: file)

    let map = MapModel(file: file)

    #expect(map.persistenceError == .load)
    #expect(!map.canReset)
    map.resetWorld()
    #expect(try Data(contentsOf: file) == contents)
  }

  @Test func unreadableStoreReportsLoadFailureAndDisablesReset() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: file) }

    let map = MapModel(file: file)

    #expect(map.persistenceError == .load)
    #expect(!map.canReset)
  }

  @Test func failedDeleteReportsErrorAndKeepsReadableMap() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sample = Sample(lat: 53.21938, lon: 6.56821, time: Date(), segment: UUID())
    try encoded(sample).write(to: file)
    let store = MissionStore(file: file, remove: { _ in
      throw CocoaError(.fileWriteNoPermission)
    })
    let map = MapModel(store: store)
    let sparks = map.sparks
    let sectors = map.sectors

    map.resetWorld()

    #expect(map.persistenceError == .reset)
    #expect(map.last != nil)
    #expect(map.sparks == sparks)
    #expect(map.sectors == sectors)
    #expect(FileManager.default.fileExists(atPath: file.path))
  }
}
