import CoreLocation
import Testing

@testable import Jetpack

struct DeltaTests {
  @Test func compassWinsAtRestAndRejectsBadReadings() {
    let target = DiscoveryTarget(cell: Cell(q: 1, r: 0), meters: 50, bearing: 90)
    let compass = InstrumentHeading(trueNorth: 90, accuracy: 5, age: 1, course: nil)
    #expect(compass.degrees == 90 && compass.usesCompass)
    #expect(target.turn(from: compass.degrees ?? 0) == 0)
    #expect(InstrumentHeading(trueNorth: 180, accuracy: 5, age: 0, course: 45).degrees == 180)
    #expect(InstrumentHeading(trueNorth: 180, accuracy: 60, age: 1, course: 45).degrees == 45)
    #expect(InstrumentHeading(trueNorth: -1, accuracy: 5, age: 0, course: nil).degrees == nil)
    #expect(InstrumentHeading(trueNorth: 180, accuracy: 5, age: 60, course: nil).degrees == nil)
  }
  @Test func followsCourseAcrossNorthAndHoldsWhenStopped() {
    var heading = FlightHeading()
    #expect(heading.angle == nil)
    heading.update(course: 355, speed: 4, uncertainty: 8)
    heading.update(course: 5, speed: 3, uncertainty: 6)
    #expect(heading.angle == 365)
    #expect(heading.flying)
    heading.update(course: 180, speed: 0, uncertainty: 1)
    #expect(heading.angle == 365 && !heading.flying)
    heading.update(course: -1, speed: 3, uncertainty: -1)
    #expect(heading.angle == 365 && !heading.flying)
    heading.update(course: 90, speed: 3, uncertainty: 80)
    #expect(heading.angle == 365 && !heading.flying)
  }
}
