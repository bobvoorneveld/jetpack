import MapKit
import SwiftUI

struct SectorStyle {
  let fill: Double
  let opacity: Double
  let width: CGFloat

  init(seen: Bool, fresh: Bool, layers: LayerMode) {
    fill = seen ? (layers == .both ? 0.26 : 0.40) : 0
    opacity = seen ? 1 : 0.32
    width = 1.2
  }
}

struct WorldMap: View {
  @ObservedObject var model: MapModel
  let layers: LayerMode
  let theme: MapTheme
  @State private var camera: MapCameraPosition = .automatic
  @State private var visible = VisibleGrid(rect: .zero)
  @State private var outline: [CLLocationCoordinate2D] = []
  private let sparkGrid = Grid(factor: 8)
  private let sectorGrid = Grid(factor: 1)
  private var focus: CLLocationCoordinate2D {
    model.position?.coordinate ?? model.last?.coordinate
      ?? .init(latitude: 53.21938073, longitude: 6.56821468)
  }
  private func border(_ cell: Cell, on grid: Grid) -> [CLLocationCoordinate2D] {
    grid.vertices(cell).map {
      MKMapPoint(x: $0.x * MKMapSize.world.width, y: $0.y * MKMapSize.world.height).coordinate
    }
  }
  private func center() {
    let span: Double =
      switch layers {
      case .both: 2100
      case .sectors: 8800
      case .sparks: 1100
      }
    camera = .region(.init(center: focus, latitudinalMeters: span, longitudinalMeters: span))
  }
  @MapContentBuilder private var gridContent: some MapContent {
    if layers != .sectors {
      ForEach(visible.sparks, id: \.self) { cell in
        let seen = model.sparks.contains(cell)
        let fresh = model.newSparks.contains(cell)
        let base = theme == .nightFlight ? Color(red: 0.19, green: 0.93, blue: 0.82) : Color.teal
        let color = fresh ? Color(red: 0.69, green: 0.99, blue: 0.18) : base
        MapPolygon(coordinates: border(cell, on: sparkGrid))
          .foregroundStyle(color.opacity(fresh ? 0.62 : seen ? 0.41 : 0.01))
          .stroke(color.opacity(seen ? 0.86 : 0.32), lineWidth: fresh ? 2 : 0.85)
      }
    }
    if layers != .sparks {
      ForEach(visible.sectors, id: \.self) { cell in
        let seen = model.sectors.contains(cell)
        let fresh = model.newSectors.contains(cell)
        let gold =
          theme == .nightFlight
          ? Color(red: 1, green: 0.83, blue: 0.12) : Color(red: 0.94, green: 0.57, blue: 0)
        let color = fresh ? Color(red: 1, green: 0.31, blue: 0.47) : gold
        let style = SectorStyle(seen: seen, fresh: fresh, layers: layers)
        MapPolygon(coordinates: border(cell, on: sectorGrid))
          .foregroundStyle(color.opacity(style.fill))
          .stroke(color.opacity(style.opacity), lineWidth: style.width)
      }
      if !outline.isEmpty {
        MapPolyline(coordinates: outline)
          .stroke(
            theme == .nightFlight ? Color.yellow : Color.orange,
            style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
      }
    }
  }
  var body: some View {
    Map(position: $camera, interactionModes: [.pan, .zoom]) {
      gridContent.mapOverlayLevel(level: .aboveLabels)
      ForEach(model.trail.indices, id: \.self) { i in
        if model.trail[i].count > 1 {
          MapPolyline(coordinates: model.trail[i])
            .stroke(
              theme.trailColor,
              style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round)
            )
            .mapOverlayLevel(level: .aboveLabels)
        }
      }
      if model.position != nil {
        Annotation("GPS", coordinate: focus) { Delta(heading: model.heading) }.annotationTitles(
          .hidden)
      } else {
        Marker(
          model.last == nil
            ? LocalizedStringKey("Martinitoren") : LocalizedStringKey("Last location"),
          coordinate: focus
        ).tint(.orange)
      }
    }
    .mapStyle(theme.style)
    .onChange(of: model.sectors, initial: true) {
      outline = SectorOutline.exterior(model.sectors).map {
        MKMapPoint(x: $0.x * MKMapSize.world.width, y: $0.y * MKMapSize.world.height).coordinate
      }
    }
    .onMapCameraChange(frequency: .onEnd) { context in
      let rect = context.rect
      let size = MKMapSize.world.width
      visible = VisibleGrid(
        rect: CGRect(
          x: rect.minX / size, y: rect.minY / size, width: rect.width / size,
          height: rect.height / size))
    }
    .overlay(alignment: .trailing) {
      Button(action: center) {
        Image(systemName: "scope").padding(14).background(.regularMaterial, in: Circle())
      }.padding().accessibilityLabel("Recenter")
    }
    .overlay {
      if layers == .sparks ? visible.sparks.isEmpty : visible.sectors.isEmpty {
        Text("Zoom in to see the grid").font(.caption).padding(8).background(
          .regularMaterial, in: Capsule()
        ).allowsHitTesting(false)
      }
    }
    .onAppear { center() }.onChange(of: layers) { center() }
    .onChange(of: model.position?.timestamp) { if !camera.positionedByUser { center() } }
    .onChange(of: model.last?.time) { if model.last == nil { center() } }
  }
}
