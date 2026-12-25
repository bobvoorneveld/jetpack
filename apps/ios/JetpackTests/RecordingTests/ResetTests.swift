import Foundation
import Testing

@testable import Jetpack

@MainActor struct ResetTests {
  @Test func resetsBothLayersAndLegacyTrack() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let sample = Sample(lat: 53.21938, lon: 6.56821, time: Date(), segment: UUID())
    try JSONEncoder().encode(sample).write(to: file)
    let rec = Recorder(file: file)
    #expect(rec.last != nil && !rec.sparks.isEmpty && !rec.sectors.isEmpty)
    rec.stop(paused: true)
    rec.resetWorld()
    #expect(rec.last == nil && rec.sparks.isEmpty && rec.sectors.isEmpty && rec.phase == .idle)
    let restored = Recorder(file: file)
    #expect(restored.last == nil && restored.sparks.isEmpty && restored.sectors.isEmpty)
    restored.resetWorld()
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }
}
