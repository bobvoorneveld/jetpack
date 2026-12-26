import Foundation

enum LayerMode: String { case both, sparks, sectors }

struct VisibleGrid {
  let sparks: [Cell]
  let sectors: [Cell]

  init(rect: CGRect) {
    sparks = Self.cells(in: rect, grid: Grid(factor: 8))
    sectors = Self.cells(in: rect, grid: Grid(factor: 1))
  }

  private static func cells(in rect: CGRect, grid: Grid) -> [Cell] {
    let width = grid.width
    let step = width * sqrt(0.75)
    guard !rect.isEmpty, rect.width / width < 36, rect.height / step < 55,
      rect.width * rect.height / (width * step) < 720
    else { return [] }
    let first = Int(floor((rect.minY - Grid.origin.y) / step)) - 1
    let last = Int(ceil((rect.maxY - Grid.origin.y) / step)) + 1
    var result = [Cell]()
    for r in first...last {
      let base = Grid.origin.x + Double(r) * width / 2
      let left = Int(floor((rect.minX - base) / width))
      let right = Int(ceil((rect.maxX - base) / width))
      for q in left...right { result.append(Cell(q: q, r: r)) }
    }
    return result
  }
}
