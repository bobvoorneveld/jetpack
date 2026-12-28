// Run with `swift Resources/Brand.swift` from apps/ios to regenerate the artwork.
import CoreGraphics
import Foundation
import ImageIO

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ n: Int, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    colorSpace: space,
    components: [
      CGFloat(n >> 16) / 255, CGFloat((n >> 8) & 255) / 255, CGFloat(n & 255) / 255, alpha,
    ])!
}
func render(_ name: String, _ size: Int, icon: Bool) throws {
  let c = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: (icon ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)!
  c.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
  c.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
  func polygon(_ points: [(CGFloat, CGFloat)], _ color: Int, outline: CGFloat = 0) {
    c.beginPath()
    c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    c.closePath()
    c.setFillColor(rgb(color))
    c.setStrokeColor(rgb(0x051224))
    c.setLineJoin(.round)
    c.setLineWidth(outline)
    c.drawPath(using: outline > 0 ? .fillStroke : .fill)
  }
  if icon {
    let gradient = CGGradient(
      colorsSpace: space, colors: [rgb(0x10425A), rgb(0x081D33), rgb(0x041021)] as CFArray,
      locations: [0, 0.64, 1])!
    c.drawRadialGradient(
      gradient, startCenter: CGPoint(x: 0, y: -70), startRadius: 0, endCenter: .zero,
      endRadius: 670, options: .drawsAfterEndLocation)
  }
  for radius: CGFloat in [378, 430] {
    c.beginPath()
    for i in 0..<6 {
      let a = CGFloat(i) * .pi / 3 - .pi / 2
      let point = CGPoint(x: radius * cos(a), y: radius * sin(a))
      if i == 0 { c.move(to: point) } else { c.addLine(to: point) }
    }
    c.closePath()
    c.setStrokeColor(rgb(0x51E9D1, radius == 378 ? 0.48 : 0.14))
    c.setLineWidth(radius == 378 ? 10 : 5)
    c.strokePath()
  }
  c.rotate(by: .pi / 7)
  c.saveGState()
  c.setShadow(offset: .zero, blur: 46, color: rgb(0xFF6500, 0.94))
  polygon([(-82, 130), (0, 432), (82, 130)], 0xFF5C1F)
  c.restoreGState()
  polygon([(-54, 133), (0, 340), (54, 133)], 0xFFB722)
  polygon([(-28, 140), (0, 256), (28, 140)], 0xFFF9C1)
  polygon([(0, -402), (316, 252), (0, 151), (-316, 252)], 0xF5FBFF, outline: 18)
  polygon([(0, -320), (0, 101), (-241, 185)], 0x12E5C1)
  polygon([(0, -320), (0, 101), (241, 185)], 0xBCE7F4)
  polygon([(0, -320), (-103, 128), (0, 101)], 0x00BDAF)
  polygon([(0, -155), (79, 81), (0, 56), (-79, 81)], 0x07192E)
  let url = URL(fileURLWithPath: "Resources/Assets.xcassets/" + name)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(writer, c.makeImage()!, nil)
  precondition(CGImageDestinationFinalize(writer))
}
try render("AppIcon.appiconset/Delta.png", 1024, icon: true)
for scale in 1...3 {
  try render("LaunchDelta.imageset/Delta-\(scale)x.png", 200 * scale, icon: false)
}
