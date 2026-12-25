import SwiftUI

struct Delta: View {
  let heading: FlightHeading
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Canvas { context, size in
      context.translateBy(x: size.width / 2, y: size.height / 2)
      let ink = Color(red: 0.035, green: 0.13, blue: 0.23)
      func polygon(_ points: [CGPoint], color: Color, outline: Bool = false) {
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        context.fill(path, with: .color(color))
        if outline {
          context.stroke(
            path, with: .color(ink), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
        }
      }
      if heading.flying {
        polygon([.init(x: -5, y: 7), .init(x: 0, y: 22), .init(x: 5, y: 7)], color: .orange)
        polygon([.init(x: -2, y: 7), .init(x: 0, y: 16), .init(x: 2, y: 7)], color: .yellow)
      }
      polygon(
        [.init(x: 0, y: -21), .init(x: 17, y: 14), .init(x: 0, y: 8), .init(x: -17, y: 14)],
        color: .white, outline: true)
      polygon([.init(x: 0, y: -15), .init(x: 0, y: 5), .init(x: -12, y: 10)], color: .mint)
      polygon(
        [.init(x: 0, y: -7), .init(x: 4, y: 4), .init(x: 0, y: 2), .init(x: -4, y: 4)], color: ink)
    }
    .frame(width: 48, height: 48)
    .rotationEffect(.degrees(heading.angle ?? 0))
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: heading.angle)
    .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
  }
}
