import Testing

@testable import Jetpack

@Test func noOutlineUntilFullySurrounded() {
  let center = Cell(q: 0, r: 0)
  let seven = Set(center.neighbors + [center])
  #expect(SectorOutline.exterior([center]).isEmpty)
  #expect(SectorOutline.exterior(Set(center.neighbors)).isEmpty)
  #expect(SectorOutline.exterior(seven.subtracting([center.neighbors[0]])).isEmpty)
  #expect(SectorOutline.exterior(seven).count == 7)
  let pair = seven.union(center.neighbors[0].neighbors)
  #expect(SectorOutline.exterior(pair).count == 11)
}

@Test func onlyOuterLoopOfLargestIslandGetsAnOutline() {
  let ring = Set([
    Cell(q: 1, r: 0), Cell(q: 0, r: 1), Cell(q: -1, r: 1), Cell(q: -1, r: 0), Cell(q: 0, r: -1),
    Cell(q: 1, r: -1),
  ])
  let cells = ring.union([Cell(q: 30, r: 30), Cell(q: 31, r: 30)])
  let loop = SectorOutline.trace(cells)
  #expect(loop.count == 19)
  #expect(loop.first == loop.last)
  #expect(loop.allSatisfy { abs($0.x - Grid.origin.x) < 2 * Grid(factor: 1).width })
  #expect(SectorOutline.exterior([]).isEmpty)
  #expect(SectorOutline.trace([Cell(q: 0, r: 0), Cell(q: 1, r: 0)]).count == 11)
}
