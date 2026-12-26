import Foundation
import Testing

@testable import Jetpack

@Test func sharedViewportCoversBothGrids() {
  let center = Grid.origin
  let width = Grid(factor: 8).width
  let rect = CGRect(
    x: center.x - width * 4, y: center.y - width * 8, width: width * 8, height: width * 16)
  let layers = VisibleGrid(rect: rect)
  #expect(layers.sparks.contains(Cell(q: 0, r: 0)))
  #expect(layers.sectors.contains(Cell(q: 0, r: 0)))
  #expect(layers.sparks.contains(Cell(q: 0, r: 8)))
  #expect(layers.sectors.count < layers.sparks.count)
  let globe = VisibleGrid(rect: CGRect(x: 0, y: 0, width: 1, height: 1))
  #expect(globe.sparks.isEmpty && globe.sectors.isEmpty)
}
