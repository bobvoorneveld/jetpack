import MapKit
import SwiftUI

enum MapTheme: String {
  var trailColor: Color {
    self == .nightFlight ? Color(red: 58.0 / 255, green: 239.0 / 255, blue: 1) : .indigo
  }
  case nightFlight, standard
  init(saved: String?) { self = saved.flatMap(Self.init(rawValue:)) ?? .nightFlight }
  var showsPlaces: Bool { self == .standard }
  var style: MapStyle {
    if showsPlaces { return .standard }
    return .standard(
      elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: false)
  }
}
