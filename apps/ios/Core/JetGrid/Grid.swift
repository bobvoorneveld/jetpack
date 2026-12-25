import Foundation

struct Cell: Hashable, Codable {
  let q: Int
  let r: Int
}

struct Grid {
  let factor: Int
  static let origin = project(53.21938073, 6.56821468)
  var width: Double { 1 / (15247 * Double(factor)) }
  static func project(_ lat: Double, _ lon: Double) -> CGPoint {
    let phi = min(85.05112878, max(-85.05112878, lat)) * .pi / 180
    return CGPoint(x: (lon + 180) / 360, y: (1 - asinh(tan(phi)) / .pi) / 2)
  }
  func center(_ c: Cell) -> CGPoint {
    CGPoint(
      x: Self.origin.x + width * (Double(c.q) + Double(c.r) / 2),
      y: Self.origin.y + width * sqrt(0.75) * Double(c.r))
  }
  func vertices(_ c: Cell) -> [CGPoint] {
    let p = center(c)
    let radius = width / sqrt(3)
    return (0..<6).map { i in
      let angle = Double.pi * (Double(i) / 3 + 1 / 6)
      return CGPoint(x: p.x + radius * cos(angle), y: p.y + radius * sin(angle))
    }
  }
  // Clip the segment against the six inclusive half-planes of each candidate.
  func touched(_ a: CGPoint, _ b: CGPoint) -> Set<Cell> {
    let step = width * sqrt(0.75)
    let r0 = Int(floor((min(a.y, b.y) - Self.origin.y) / step)) - 1
    let r1 = Int(ceil((max(a.y, b.y) - Self.origin.y) / step)) + 1
    var result = Set<Cell>()
    for r in r0...r1 {
      let base = Self.origin.x + Double(r) * width / 2
      let q0 = Int(floor((min(a.x, b.x) - base) / width)) - 1
      let q1 = Int(ceil((max(a.x, b.x) - base) / width)) + 1
      for q in q0...q1 {
        let c = Cell(q: q, r: r)
        let o = center(c)
        var low = 0.0
        var high = 1.0
        for i in 0..<6 {
          let angle = Double(i) * .pi / 3
          let x = cos(angle)
          let y = sin(angle)
          let gap = width / 2 + 1e-14 - (a.x - o.x) * x - (a.y - o.y) * y
          let slope = (b.x - a.x) * x + (b.y - a.y) * y
          if abs(slope) < 1e-15 {
            if gap < 0 {
              high = -1
              break
            }
          } else if slope > 0 {
            high = min(high, gap / slope)
          } else {
            low = max(low, gap / slope)
          }
        }
        if low <= high { result.insert(c) }
      }
    }
    return result
  }
  func cell(lat: Double, lon: Double) -> Cell {
    let p = Self.project(lat, lon)
    let r = (p.y - Self.origin.y) / (width * sqrt(0.75))
    let q = (p.x - Self.origin.x) / width - r / 2
    let s = -q - r
    var a = q.rounded()
    var b = r.rounded()
    let dx = abs(q - a)
    let dy = abs(r - b)
    let dz = abs(s - s.rounded())
    if dx > dy && dx > dz { a = -b - s.rounded() } else if dy > dz { b = -a - s.rounded() }
    return Cell(q: Int(a), r: Int(b))
  }
}
