import CoreLocation
import SwiftUI

enum MapPersistenceError: String, Identifiable {
  case load
  case reset

  var id: String { rawValue }
  var title: String {
    switch self {
    case .load: String(localized: "Map could not be loaded")
    case .reset: String(localized: "Map could not be reset")
    }
  }
  var message: String {
    switch self {
    case .load:
      String(localized: "Your saved Missions were not changed. Reset is disabled to protect them.")
    case .reset:
      String(localized: "Your saved Missions and the map currently shown were not changed.")
    }
  }
}

struct LocalRide: Identifiable, Equatable {
  let id: UUID
  var start: Date
  var fixes: Int
}

final class MapModel: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published private(set) var rides: [LocalRide]? = []
  @Published private(set) var sparks = Set<Cell>()
  @Published private(set) var sectors = Set<Cell>()
  @Published private(set) var newSparks = Set<Cell>()
  @Published private(set) var newSectors = Set<Cell>()
  private var mission: UUID?
  private(set) var trail: [[CLLocationCoordinate2D]] = []
  private var simulated = false
  private var visible = false
  @Published private(set) var last: Sample?
  @Published private(set) var position: CLLocation?
  @Published private(set) var heading = FlightHeading()
  @Published private(set) var wantsLocation = false
  @Published private(set) var persistenceError: MapPersistenceError?
  @Published private(set) var canReset = true
  private let store: MissionStore
  private let gps = CLLocationManager()

  convenience override init() {
    self.init(file: URL.documentsDirectory.appending(path: "missions.jsonl"))
  }

  convenience init(file: URL) {
    self.init(store: MissionStore(file: file))
  }

  init(store: MissionStore) {
    self.store = store
    super.init()
    gps.desiredAccuracy = kCLLocationAccuracyBest
    gps.delegate = self
    do {
      var index: [UUID: LocalRide] = [:]
      for sample in try store.load() {
        apply(sample)
        guard let id = sample.mission else { continue }
        var ride = index[id] ?? LocalRide(id: id, start: sample.time, fixes: 0)
        ride.start = min(ride.start, sample.time)
        ride.fixes += 1
        index[id] = ride
      }
      rides = index.values.sorted {
        $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start > $1.start
      }
    } catch {
      rides = nil
      persistenceError = .load
      canReset = false
    }
  }

  func setForeground(_ active: Bool, authorization: CLAuthorizationStatus? = nil) {
    visible = active
    simulated = authorization != nil
    let status = authorization ?? gps.authorizationStatus
    #if os(iOS)
      wantsLocation = active && (status == .authorizedAlways || status == .authorizedWhenInUse)
    #else
      wantsLocation = active && status == .authorizedAlways
    #endif
    if !wantsLocation { position = nil }
    guard authorization == nil else { return }
    if wantsLocation {
      gps.startUpdatingLocation()
    } else {
      gps.stopUpdatingLocation()
      if active && status == .notDetermined { gps.requestWhenInUseAuthorization() }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    if !simulated { setForeground(visible) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    position = nil
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard visible, wantsLocation else { return }
    guard let latest = locations.last(where: {
      $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) <= 15
    }) else { return }
    position = latest
    heading.update(course: latest.course, speed: latest.speed, uncertainty: latest.courseAccuracy)
  }

  private func beginMission(_ id: UUID?) {
    mission = id
    trail.removeAll()
    newSparks.removeAll()
    newSectors.removeAll()
  }

  private func apply(_ sample: Sample) {
    if mission != sample.mission { beginMission(sample.mission) }
    let end = sample.point
    var start = end
    if let prev = last, prev.segment == sample.segment,
      abs(prev.point.x - end.x) < 0.00015, abs(prev.point.y - end.y) < 0.00015
    {
      start = prev.point
    } else if sample.mission != nil {
      trail.append([])
    }
    if sample.mission != nil {
      if trail.isEmpty { trail.append([]) }
      trail[trail.count - 1].append(sample.coordinate)
    }
    let small = Grid(factor: 8).touched(start, end)
    let large = Grid(factor: 1).touched(start, end)
    if mission != nil {
      newSparks.formUnion(small.subtracting(sparks))
      newSectors.formUnion(large.subtracting(sectors))
    }
    sparks.formUnion(small)
    sectors.formUnion(large)
    last = sample
  }

  func resetWorld() {
    guard canReset else { return }
    do {
      try store.clear()
      rides = []
      beginMission(nil)
      sparks.removeAll()
      sectors.removeAll()
      last = nil
    } catch {
      persistenceError = .reset
    }
  }

  func dismissPersistenceError() {
    persistenceError = nil
  }
}
