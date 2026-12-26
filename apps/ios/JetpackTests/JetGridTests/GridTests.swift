import Foundation
import Testing

@testable import Jetpack

struct GridTests {
  @Test(arguments: [1, 8]) func referenceCities(factor: Int) {
    let grid = Grid(factor: factor)
    #expect(grid.cell(lat: 53.21938073, lon: 6.56821468) == Cell(q: 0, r: 0))
    #expect(
      grid.cell(lat: 39.4753, lon: -0.375)
        == (factor == 8 ? Cell(q: -6278, r: 7851) : Cell(q: -785, r: 981)))
    #expect(
      grid.cell(lat: 67.849, lon: 20.301)
        == (factor == 8 ? Cell(q: 10590, r: -11874) : Cell(q: 1324, r: -1484)))
  }
  @Test func includesCrossingsAndCorners() {
    let grid = Grid(factor: 8)
    let origin = Cell(q: 0, r: 0)
    let a = grid.center(origin)
    let b = grid.center(Cell(q: 2, r: 0))
    #expect(grid.touched(a, b) == Set([origin, Cell(q: 1, r: 0), Cell(q: 2, r: 0)]))
    let corner = CGPoint(x: a.x + grid.width / 2, y: a.y + grid.width / sqrt(12))
    #expect(grid.touched(a, corner).count == 3)
  }
}
