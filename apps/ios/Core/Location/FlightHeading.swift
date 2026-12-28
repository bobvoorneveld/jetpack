import Combine
import CoreLocation
import Foundation

#if os(iOS)
  import UIKit
#endif

struct InstrumentHeading {
  let degrees: Double?
  let usesCompass: Bool
  init(trueNorth: Double, accuracy: Double, age: Double, course: Double?) {
    usesCompass = (0..<360).contains(trueNorth) && (0...25).contains(accuracy) && abs(age) <= 12
    degrees = usesCompass ? trueNorth : course
  }
}

final class DeviceCompass: NSObject, ObservableObject, CLLocationManagerDelegate {
  @Published private var sample: (Double, Double, Date)?
  #if os(iOS)
    private let manager = CLLocationManager()
    @MainActor func update(_ active: Bool) {
      guard active, CLLocationManager.headingAvailable() else {
        manager.stopUpdatingHeading()
        sample = nil
        return
      }
      let orientation = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first(where: { $0.activationState == .foregroundActive })?.effectiveGeometry
        .interfaceOrientation
      switch orientation {
      case .landscapeLeft: manager.headingOrientation = .landscapeRight
      case .landscapeRight: manager.headingOrientation = .landscapeLeft
      case .portraitUpsideDown: manager.headingOrientation = .portraitUpsideDown
      default: manager.headingOrientation = .portrait
      }
      manager.delegate = self
      manager.headingFilter = 2
      manager.startUpdatingHeading()
    }
    func locationManager(_ manager: CLLocationManager, didUpdateHeading value: CLHeading) {
      sample = (value.trueHeading, value.headingAccuracy, value.timestamp)
    }
  #else
    func update(_ active: Bool) {}
  #endif
  func reference(course: Double?) -> InstrumentHeading {
    InstrumentHeading(
      trueNorth: sample?.0 ?? -1, accuracy: sample?.1 ?? -1,
      age: sample?.2.timeIntervalSinceNow ?? .infinity, course: course)
  }
}

struct FlightHeading {
  private(set) var angle: Double?
  private(set) var flying = false

  mutating func update(course: Double, speed: Double, uncertainty: Double) {
    flying = speed >= 0.6 && (0..<360).contains(course) && (0...45).contains(uncertainty)
    guard flying else { return }
    let previous = angle ?? course
    angle = previous + (course - previous).remainder(dividingBy: 360)
  }
}
