import Foundation

struct DiscoveryTarget {
  let cell: Cell
  let meters: Double
  let bearing: Double
  func turn(from course: Double) -> Double { (bearing - course).remainder(dividingBy: 360) }
}

extension Grid {
  func target(lat: Double, lon: Double, visited: Set<Cell>) -> DiscoveryTarget? {
    let p = Grid.project(lat, lon)
    let current = cell(lat: lat, lon: lon)
    let scale = 2 * Double.pi * 6_378_137 * cos(lat * .pi / 180)
    if !visited.contains(current) { return DiscoveryTarget(cell: current, meters: 0, bearing: 0) }
    var best: DiscoveryTarget?
    var frontier = Set([current])
    var checked = frontier
    var ring = 0
    while !frontier.isEmpty {
      var next = Set<Cell>()
      for c in frontier {
        for n in c.neighbors where checked.insert(n).inserted {
          if visited.contains(n) {
            next.insert(n)
            continue
          }
          let vertices = vertices(n)
          var distance = Double.infinity
          var closest = p
          for i in vertices.indices {
            let a = vertices[i]
            let b = vertices[(i + 1) % 6]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)))
            let point = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
            let range = hypot(point.x - p.x, point.y - p.y) * scale
            if range < distance {
              distance = range
              closest = point
            }
          }
          if let prior = best {
            if distance > prior.meters + 0.001 { continue }
            if abs(distance - prior.meters) <= 0.001 && !n.precedes(prior.cell) { continue }
          }
          let angle = atan2(closest.x - p.x, p.y - closest.y) * 180 / .pi
          best = DiscoveryTarget(
            cell: n, meters: distance, bearing: angle < 0 ? angle + 360 : angle)
        }
      }
      ring += 1
      // Lower bound for every later ring, allowing a cell radius at both ends.
      let lowerBound = (Double(ring + 1) * sqrt(0.75) - 2 / sqrt(3.0)) * width * scale
      if let best, lowerBound > best.meters { return best }
      frontier = next
    }
    return best
  }
}
