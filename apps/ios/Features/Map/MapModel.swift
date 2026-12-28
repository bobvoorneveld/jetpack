import CoreLocation
import SwiftUI

final class MapModel: NSObject, ObservableObject, CLLocationManagerDelegate {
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
  private let store: MissionStore
  private let gps = CLLocationManager()

  init(file: URL = URL.documentsDirectory.appending(path: "missions.jsonl")) {
    store = MissionStore(file: file)
    super.init()
    gps.desiredAccuracy = kCLLocationAccuracyBest
    gps.delegate = self
    try? store.load().forEach(apply)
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
    do {
      try store.clear()
      beginMission(nil)
      sparks.removeAll()
      sectors.removeAll()
      last = nil
    } catch {}
  }
}
