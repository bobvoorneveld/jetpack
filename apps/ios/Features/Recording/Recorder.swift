import CoreLocation
import SwiftUI

final class Recorder: NSObject, ObservableObject, CLLocationManagerDelegate {
  enum Phase { case idle, active, paused }
  @Published var phase = Phase.idle
  @Published private(set) var sparks = Set<Cell>()
  @Published private(set) var sectors = Set<Cell>()
  @Published private(set) var newSparks = Set<Cell>()
  @Published private(set) var newSectors = Set<Cell>()
  private var mission: UUID?
  private(set) var trail: [[CLLocationCoordinate2D]] = []
  private var simulated = false
  @Published private(set) var last: Sample?
  @Published private(set) var position: CLLocation?
  @Published private(set) var heading = FlightHeading()
  @Published private(set) var notice: LocalizedStringKey = "Waiting for GPS…"
  private var segment = UUID()
  private var since = Date()
  private var visible = false
  @Published private(set) var wantsLocation = false
  private let store: MissionStore
  private var storageOK = true
  private let gps = CLLocationManager()

  init(file: URL = URL.documentsDirectory.appending(path: "missions.jsonl")) {
    store = MissionStore(file: file)
    super.init()
    gps.desiredAccuracy = kCLLocationAccuracyBest
    gps.pausesLocationUpdatesAutomatically = false
    gps.delegate = self
    do { try store.load().forEach(apply) } catch {
      storageOK = false
      notice = "Could not load your tracks. Recording is disabled."
    }
  }

  func setForeground(_ active: Bool, authorization: CLAuthorizationStatus? = nil) {
    visible = active
    simulated = authorization != nil
    let status = authorization ?? gps.authorizationStatus
    #if os(iOS)
      wantsLocation =
        (active || phase == .active)
        && (status == .authorizedAlways || status == .authorizedWhenInUse)
    #else
      wantsLocation = (active || phase == .active) && status == .authorizedAlways
    #endif
    if !wantsLocation {
      position = nil
      if phase == .active {
        stop(paused: true)
        notice = "Recording paused in the background. Tap Resume."
      }
      if active && status != .notDetermined {
        notice = "Allow Jetpack to use your location in Settings."
      }
    }
    guard authorization == nil else { return }
    if wantsLocation {
      gps.startUpdatingLocation()
    } else {
      gps.stopUpdatingLocation()
      if active && status == .notDetermined { gps.requestWhenInUseAuthorization() }
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    if !simulated && (visible || phase == .active) { setForeground(visible) }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    position = nil
    notice = "\(error.localizedDescription)"
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    if let latest = locations.last(where: {
      $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) <= 15
    }) {
      position = latest
      heading.update(course: latest.course, speed: latest.speed, uncertainty: latest.courseAccuracy)
      if phase == .idle && storageOK { notice = "Start a Mission to discover your first Spark." }
    }
    guard phase == .active else { return }
    for fix in locations
    where fix.timestamp >= since && fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy <= 50 {
      let sample = Sample(
        lat: fix.coordinate.latitude, lon: fix.coordinate.longitude, time: fix.timestamp,
        segment: segment, mission: mission)
      do {
        try store.append(sample)
        apply(sample)
        notice = "Recording · GPS ±\(Int(fix.horizontalAccuracy)) m"
      } catch {
        stop()
        notice = "Could not save your track. Recording stopped."
        return
      }
    }
  }

  func start() {
    guard storageOK, wantsLocation, visible else { return }
    #if os(iOS)
      if !simulated {
        gps.showsBackgroundLocationIndicator = true
        gps.allowsBackgroundLocationUpdates = true
        gps.startUpdatingLocation()
      }
    #endif
    if phase == .idle { beginMission(UUID()) }
    segment = UUID()
    since = Date()
    phase = .active
    notice = "Waiting for GPS…"
  }

  func stop(paused: Bool = false) {
    phase = paused ? .paused : .idle
    #if os(iOS)
      gps.allowsBackgroundLocationUpdates = false
    #endif
    if !visible {
      wantsLocation = false
      position = nil
      gps.stopUpdatingLocation()
    }
    notice = paused ? "Paused · not recording" : "Stopped · your map stays on this device."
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
    guard phase != .active else { return }
    stop()
    do {
      try store.clear()
      beginMission(nil)
      sparks.removeAll()
      sectors.removeAll()
      last = nil
      segment = UUID()
      storageOK = true
      notice = "Your map is empty. Start a new Mission."
    } catch { notice = "Reset failed. Your map is unchanged." }
  }
}
