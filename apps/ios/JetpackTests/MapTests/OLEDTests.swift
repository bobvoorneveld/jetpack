import Testing

@testable import Jetpack

@Test func honeycombRotatesAndScaleSwitches() {
  let home = Cell(q: 0, r: 0)
  let east = home.neighbors[0]
  let frame = RoundDisplay(
    angle: 90, meters: 24, sectors: false, relative: false, center: home, visited: [home, east],
    fresh: [east], course: 0)
  let turned = RoundDisplay(
    angle: 0, meters: 24, sectors: true, relative: true, center: home, visited: [home, east],
    fresh: [east], course: 90)
  #expect(frame.pixels[93 * 240 + 144] == 0xAFE5)
  #expect(turned.pixels[69 * 240 + 120] == 0xFA8F)
  #expect(LayerMode.both.switched == .sectors)
  #expect(LayerMode.sparks.switched == .sectors)
  #expect(LayerMode.sectors.switched == .sparks)
}

@Test func roundDisplayClipsCornersAndShowsTarget() {
  let frame = RoundDisplay(angle: 90, meters: 98, sectors: false, relative: true)
  #expect(frame.pixels.count == 240 * 240)
  #expect(frame.pixels[0] == 0 && frame.pixels[239 * 240 + 239] == 0)
  #expect(frame.pixels[93 * 240 + 170] != 0)
  #expect(frame.pixels[93 * 240 + 120] != 0)
}

@Test func displayUsesOneBitPagesAndRotatesArrow() {
  let north = OLED(angle: 0, meters: 98, sectors: false, relative: true)
  let east = OLED(angle: 90, meters: 98, sectors: false, relative: true)
  #expect(north.bytes.count == 1024)
  #expect(north.lit(31, 8) && !north.lit(55, 32))
  #expect(east.lit(55, 32) && !east.lit(31, 8))
  #expect(north.bytes[128 + 31] & 1 == 1)
  #expect(!north.lit(128, 0))
}
