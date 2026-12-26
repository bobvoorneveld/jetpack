import Foundation

struct RoundDisplay {
  private(set) var pixels = [UInt16](repeating: 0, count: 240 * 240)
  private mutating func label(_ text: String, y: Int, scale: Int, color: UInt16) {
    let x = 120 - (4 * text.count - 1) * scale / 2
    for (i, c) in text.enumerated() {
      guard let rows = OLED.glyphs[c] else { continue }
      for row in 0..<5 {
        for col in 0..<3 where rows[row] & (4 >> col) != 0 {
          for a in 0..<scale {
            for b in 0..<scale {
              let px = x + (i * 4 + col) * scale + a
              let py = y + row * scale + b
              if (px - 120) * (px - 120) + (py - 120) * (py - 120) < 14400 {
                pixels[py * 240 + px] = color
              }
            }
          }
        }
      }
    }
  }
  init(
    angle: Double?, meters: Int?, sectors: Bool, relative: Bool, center: Cell? = nil,
    visited: Set<Cell> = [], fresh: Set<Cell> = [], course: Double = 0
  ) {
    let accent: UInt16 = sectors ? 0xFE23 : 0x2F79
    let a = (angle ?? 0) * Double.pi / 180
    let co = cos(a)
    let si = sin(a)
    for y in 0..<240 {
      for x in 0..<240 {
        let dx = Double(x - 120)
        let dy = Double(y - 120)
        let r = hypot(dx, dy)
        guard r < 119 else { continue }
        var ink: UInt16 = 0x0884
        if r > 115 { ink = accent }
        if r > 103 && r < 112 && abs(sin(atan2(dx, -dy) * 12)) < 0.1 { ink = 0xA556 }
        let across = dx * co + (dy + 27) * si
        let forward = dx * si - (dy + 27) * co
        if center != nil {
          if angle != nil && meters != 0 && forward >= 39 && forward <= 52 - abs(across) * 1.25 {
            ink = 0xffff
          }
        } else if angle != nil {
          if meters == 0 {
            if hypot(dx, dy + 27) < 14 || abs(hypot(dx, dy + 27) - 30) < 2 { ink = accent }
          } else if forward <= 52 - abs(across) * 1.95 && forward >= -19 - abs(across) * 0.43 {
            ink = across < 0 ? accent : 0xffff
            if forward < 16 - abs(across) * 3 && forward > -9 { ink = 0x0884 }
          }
        }
        pixels[y * 240 + x] = ink
      }
    }
    if let center {
      let rotation = course * .pi / 180
      let cosine = cos(rotation)
      let sine = sin(rotation)
      for cell in [center] + center.neighbors {
        let u = Double(cell.q - center.q) * 24 + Double(cell.r - center.r) * 12
        let v = Double(cell.r - center.r) * sqrt(432.0)
        let fill: UInt16 =
          fresh.contains(cell)
          ? (sectors ? 0xFA8F : 0xAFE5) : visited.contains(cell) ? accent : 0x0884
        for y in -38...38 {
          for x in -38...38 {
            let dx = abs(Double(x) * cosine - Double(y) * sine - u)
            let dy = abs(Double(x) * sine + Double(y) * cosine - v)
            let edge = max(dx, dx * 0.5 + dy * sqrt(0.75))
            guard edge < 11.6 else { continue }
            let index = (y + 93) * 240 + x + 120
            pixels[index] = edge > 10 ? (cell == center ? 0xffff : 0x7C30) : fill
            if x * x + y * y <= 16 { pixels[index] = x * x + y * y <= 6 ? 0xffff : 0x0000 }
          }
        }
      }
    }
    label(sectors ? "SECTOR" : "SPARK", y: 22, scale: 3, color: accent)
    let range = meters.map { "\($0)M" } ?? "--"
    let scale = min(6, 156 / (4 * range.count - 1))
    label(range, y: 164 - 5 * scale / 2, scale: scale, color: 0xffff)
    label(
      meters == nil ? "GPS" : meters == 0 ? "HERE" : relative ? "TURN" : "NORTH", y: 196,
      scale: 3, color: accent)
  }
}
