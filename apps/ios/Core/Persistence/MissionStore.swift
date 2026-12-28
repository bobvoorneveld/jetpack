import CoreLocation
import Foundation

struct Sample: Codable {
  let lat, lon: Double
  let time: Date
  let segment: UUID
  var mission: UUID? = nil
  var point: CGPoint { Grid.project(lat, lon) }
  var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct MissionStore {
  let file: URL
  private var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

  func load() throws -> [Sample] {
    guard exists else { return [] }
    let decoder = JSONDecoder()
    return try Data(contentsOf: file).split(separator: 10).map {
      try decoder.decode(Sample.self, from: $0)
    }
  }

  func clear() throws {
    if exists { try FileManager.default.removeItem(at: file) }
  }
}
