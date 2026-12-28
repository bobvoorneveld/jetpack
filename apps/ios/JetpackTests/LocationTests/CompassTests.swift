import Foundation
import Testing

@testable import Jetpack

@Test func offCenterBearingPointsToEdgeNotCenter() throws {
  for factor in [1, 8] {
    let grid = Grid(factor: factor)
    let center = Cell(q: 0, r: 0)
    let known = Set(center.neighbors + [center]).subtracting([Cell(q: 1, r: 0)])
    let goal = try #require(grid.target(lat: 53.21968073, lon: 6.56821468, visited: known))
    #expect(abs(goal.bearing - 90) < 0.01)
  }
}

@Test func distanceToEdgeAndDirectionToCenter() throws {
  let grid = Grid(factor: 8)
  let origin = Cell(q: 0, r: 0)
  let east = Cell(q: 1, r: 0)
  var known = Set(origin.neighbors + [origin])
  known.remove(east)
  let goal = try #require(grid.target(lat: 53.21938073, lon: 6.56821468, visited: known))
  #expect(goal.cell == east)
  #expect(abs(goal.bearing - 90) < 0.1)
  #expect((97...100).contains(goal.meters))
  #expect(abs(goal.turn(from: 270)) == 180)
  #expect(goal.turn(from: 90) == 0)
  let here = try #require(grid.target(lat: 53.21938073, lon: 6.56821468, visited: []))
  #expect(here.cell == origin && here.meters == 0)
}
