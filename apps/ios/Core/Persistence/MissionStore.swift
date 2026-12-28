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
  private let read: (URL) throws -> Data
  private let remove: (URL) throws -> Void
  private var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

  init(
    file: URL,
    read: @escaping (URL) throws -> Data = { try Data(contentsOf: $0) },
    remove: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
  ) {
    self.file = file
    self.read = read
    self.remove = remove
  }

  func load() throws -> [Sample] {
    guard exists else { return [] }
    let decoder = JSONDecoder()
    return try read(file).split(separator: 10).map {
      try decoder.decode(Sample.self, from: $0)
    }
  }

  func clear() throws {
    if exists { try remove(file) }
  }
}
