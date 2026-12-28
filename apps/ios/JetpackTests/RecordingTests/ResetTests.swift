import Foundation
import Testing

@testable import Jetpack

@MainActor struct ResetTests {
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
}
