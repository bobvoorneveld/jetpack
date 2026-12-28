import Foundation

extension Cell {
  var neighbors: [Cell] {
    [(1, 0), (0, 1), (-1, 1), (-1, 0), (0, -1), (1, -1)].map { Cell(q: q + $0.0, r: r + $0.1) }
  }
  func precedes(_ other: Cell) -> Bool { (r, q) < (other.r, other.q) }
}

enum SectorOutline {
  private struct Vertex: Hashable {
    let x, y: Int
    var point: CGPoint {
      let w = Grid(factor: 1).width
      return CGPoint(
        x: Grid.origin.x + Double(x) * w / 2, y: Grid.origin.y + Double(y) * w / sqrt(12))
    }
  }

  static func exterior(_ visited: Set<Cell>) -> [CGPoint] {
    trace(visited.filter { $0.neighbors.allSatisfy(visited.contains) })
  }

  static func trace(_ cells: Set<Cell>) -> [CGPoint] {
    var remaining = cells
    var largest = [Cell]()
    for first in cells.sorted(by: { $0.precedes($1) }) where remaining.remove(first) != nil {
      var component = [first]
      var index = 0
      while index < component.count {
        for neighbor in component[index].neighbors where remaining.remove(neighbor) != nil {
          component.append(neighbor)
        }
        index += 1
      }
      if component.count > largest.count { largest = component }
    }
    // Integer corners make shared vertices identical without rounding Mercator coordinates.
    var next = [Vertex: Vertex]()
    for cell in largest {
      let x = cell.q * 2 + cell.r
      let y = cell.r * 3
      let corners = [(1, -1), (1, 1), (0, 2), (-1, 1), (-1, -1), (0, -2)].map {
        Vertex(x: x + $0.0, y: y + $0.1)
      }
      for (i, n) in cell.neighbors.enumerated() where !cells.contains(n) {
        next[corners[i]] = corners[(i + 1) % 6]
      }
    }
    // The northernmost vertex is on the outside, never on a hole.
    guard let start = next.keys.min(by: { ($0.y, $0.x) < ($1.y, $1.x) }) else { return [] }
    var cursor = start
    var result = [start.point]
    while let end = next.removeValue(forKey: cursor) {
      result.append(end.point)
      if end == start { break }
      cursor = end
    }
    return result
  }
}
