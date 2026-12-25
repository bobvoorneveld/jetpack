import CoreLocation
import SwiftUI

struct InstrumentView: View {
  @ObservedObject var rec: Recorder
  let round: Bool
  let sectors: Bool
  @StateObject private var compass = DeviceCompass()
  @Environment(\.scenePhase) private var lifecycle

  private func image(angle: Double?, meters: Int?, reference: InstrumentHeading) -> CGImage? {
    let relative = reference.degrees != nil
    let width = round ? 240 : 128
    let height = round ? 240 : 64
    var rgba = [UInt8]()
    rgba.reserveCapacity(width * height * 4)
    if round {
      let center =
        meters == nil
        ? nil
        : rec.position.map {
          Grid(factor: sectors ? 1 : 8).cell(
            lat: $0.coordinate.latitude, lon: $0.coordinate.longitude)
        }
      let display = RoundDisplay(
        angle: angle, meters: meters, sectors: sectors, relative: relative, center: center,
        visited: sectors ? rec.sectors : rec.sparks,
        fresh: sectors ? rec.newSectors : rec.newSparks,
        course: reference.degrees ?? 0)
      for pixel in display.pixels {
        rgba.append(UInt8((pixel >> 11) * 255 / 31))
        rgba.append(UInt8(((pixel >> 5) & 63) * 255 / 63))
        rgba.append(UInt8((pixel & 31) * 255 / 31))
        rgba.append(255)
      }
    } else {
      let display = OLED(angle: angle, meters: meters, sectors: sectors, relative: relative)
      for y in 0..<height {
        for x in 0..<width {
          let value: UInt8 = display.lit(x, y) ? 255 : 0
          rgba.append(contentsOf: [value, value, value, 255])
        }
      }
    }
    guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 3)) { _ in
      let target = rec.position.flatMap { fix -> DiscoveryTarget? in
        guard abs(fix.timestamp.timeIntervalSinceNow) <= 15, fix.horizontalAccuracy <= 50 else {
          return nil
        }
        return Grid(factor: sectors ? 1 : 8).target(
          lat: fix.coordinate.latitude, lon: fix.coordinate.longitude,
          visited: sectors ? rec.sectors : rec.sparks)
      }
      let reference = compass.reference(course: rec.heading.flying ? rec.heading.angle : nil)
      let course = reference.degrees
      let angle = target.map { $0.turn(from: course ?? 0) }
      let meters = target.map { Int(ceil($0.meters)) }
      VStack(spacing: 16) {
        if let frame = image(angle: angle, meters: meters, reference: reference) {
          Image(decorative: frame, scale: 1).interpolation(.none).resizable().scaledToFit().frame(
            maxWidth: 340, maxHeight: 340)
        }
        let label: LocalizedStringKey =
          target == nil
          ? "Waiting for GPS…"
          : meters == 0
            ? "Already inside an unexplored cell"
            : reference.usesCompass
              ? "Compass · top of screen"
              : course == nil ? "North is up" : "Arrow relative to travel direction"
        Text(label).font(.caption).foregroundStyle(.secondary)
      }.padding(.horizontal, 16).padding(.bottom, 72)
    }
    .onChange(of: lifecycle, initial: true) {
      compass.update(lifecycle == .active && rec.wantsLocation)
    }
    .onChange(of: rec.wantsLocation) { compass.update(lifecycle == .active && rec.wantsLocation) }
    .onGeometryChange(for: CGSize.self) {
      $0.size
    } action: { _ in
      compass.update(lifecycle == .active && rec.wantsLocation)
    }
    .onDisappear { compass.update(false) }
  }
}
