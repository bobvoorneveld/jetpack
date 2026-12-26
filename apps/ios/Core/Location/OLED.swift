import Foundation

struct OLED {
  private(set) var bytes = [UInt8](repeating: 0, count: 1024)
  func lit(_ x: Int, _ y: Int) -> Bool {
    guard (0..<128).contains(x), (0..<64).contains(y) else { return false }
    return bytes[x + 128 * (y / 8)] & (1 << (y % 8)) != 0
  }
  private mutating func pixel(_ x: Int, _ y: Int) {
    guard (0..<128).contains(x), (0..<64).contains(y) else { return }
    bytes[x + 128 * (y / 8)] |= 1 << (y % 8)
  }
  static let glyphs: [Character: [Int]] = [
    "0": [7, 5, 5, 5, 7], "1": [2, 6, 2, 2, 7], "2": [7, 1, 7, 4, 7], "3": [7, 1, 7, 1, 7],
    "4": [5, 5, 7, 1, 1],
    "5": [7, 4, 7, 1, 7], "6": [7, 4, 7, 5, 7], "7": [7, 1, 2, 2, 2], "8": [7, 5, 7, 5, 7],
    "9": [7, 5, 7, 1, 7],
    "S": [7, 4, 7, 1, 7], "P": [6, 5, 6, 4, 4], "A": [2, 5, 7, 5, 5], "R": [6, 5, 6, 5, 5],
    "K": [5, 5, 6, 5, 5],
    "E": [7, 4, 6, 4, 7], "C": [7, 4, 4, 4, 7], "T": [7, 2, 2, 2, 2], "O": [7, 5, 5, 5, 7],
    "M": [5, 7, 7, 5, 5],
    "N": [5, 7, 7, 7, 5], "H": [5, 5, 7, 5, 5], "U": [5, 5, 5, 5, 7], "G": [7, 4, 5, 5, 7],
    "-": [0, 0, 7, 0, 0],
  ]
  private mutating func text(_ string: String, y: Int, scale: Int) {
    let x = 96 - ((string.count * 4 - 1) * scale) / 2
    for (i, c) in string.enumerated() {
      guard let rows = Self.glyphs[c] else { continue }
      for row in 0..<5 {
        for col in 0..<3 where rows[row] & (4 >> col) != 0 {
          for a in 0..<scale {
            for b in 0..<scale { pixel(x + (i * 4 + col) * scale + a, y + row * scale + b) }
          }
        }
      }
    }
  }
  init(angle: Double?, meters: Int?, sectors: Bool, relative: Bool) {
    for y in 4..<60 { pixel(63, y) }
    text(sectors ? "SECTOR" : "SPARK", y: 5, scale: 2)
    let range = meters.map { "\($0)M" } ?? "--"
    let scale = min(4, 60 / (4 * range.count - 1))
    text(range, y: 32 - 5 * scale / 2, scale: scale)
    text(
      meters == nil ? "GPS" : meters == 0 ? "HERE" : relative ? "TURN" : "NORTH", y: 50, scale: 2)
    let a = (angle ?? 0) * Double.pi / 180
    for y in 0..<64 {
      for x in 0..<63 {
        let dx = Double(x - 31)
        let dy = Double(y - 32)
        let radius = hypot(dx, dy)
        if abs(radius - 29) < 0.6 { pixel(x, y) }
        guard angle != nil else { continue }
        if meters == 0 {
          if radius < 5 { pixel(x, y) }
          continue
        }
        let across = abs(dx * cos(a) + dy * sin(a))
        let forward = dx * sin(a) - dy * cos(a)
        if forward <= 24.01 - across * 1.95 && forward >= -11 - across * 0.52 { pixel(x, y) }
      }
    }
  }
}
