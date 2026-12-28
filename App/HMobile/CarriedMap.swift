import CoreText
import HMSDK
import MapKit
import SwiftUI

/// Country outlines ship with the app. The geographic canvas never needs tiles,
/// geocoding or a visited region; MapKit still owns native pan/zoom and pin input.
struct CarriedMap: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    let clusters: [MapCluster]
    let region: MKCoordinateRegion
    let count: Int
    let title: (MapCluster) -> String
    let pin: (MapCluster) -> AnyView
    let changed: (MKCoordinateRegion, Bool) -> Void
    let select: (MapCluster) -> Void
    var identifier = "hm.carried.map"
    var home: HomeLocation?
    var showsPerson = false

    static var available: Bool { !CountryGeometry.all.isEmpty }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.pointOfInterestFilter = .excludingAll
        map.showsBuildings = false
        map.accessibilityIdentifier = identifier
        map.addOverlay(CountryWorld(), level: .aboveLabels)
        return map
    }
    func updateUIView(_ map: MKMapView, context: Context) {
        let owner = context.coordinator
        owner.parent = self
        map.accessibilityValue = translated("\(count) items")
        if owner.dark != (scheme == .dark) {
            owner.dark = scheme == .dark
            for overlay in map.overlays { (map.renderer(for: overlay) as? CountryRenderer)?.setDark(owner.dark) }
        }
        if owner.requested.map({ !Self.same($0, region) }) ?? true {
            owner.requested = region
            map.setRegion(region, animated: false)
        }
        if owner.clusters != clusters {
            owner.clusters = clusters
            // Only the pins that changed: a zoom step regroups some cells, and replacing every
            // pin made every pin's picture again (hmobile#270).
            let shown = map.annotations.compactMap { $0 as? CountryPin }
            let wanted = Set(clusters)
            let gone = shown.filter { !wanted.contains($0.cluster) }
            let kept = Set(shown.map(\.cluster)).intersection(wanted)
            map.removeAnnotations(gone)
            map.addAnnotations(clusters.filter { !kept.contains($0) }.map { CountryPin($0, title: title($0)) })
        }
        HomeMapDecoration.update(map, location: home)
        if map.showsUserLocation != showsPerson { map.showsUserLocation = showsPerson }
    }
    static func same(_ a: MKCoordinateRegion, _ b: MKCoordinateRegion) -> Bool {
        abs(a.center.latitude - b.center.latitude) < 1e-7 && abs(a.center.longitude - b.center.longitude) < 1e-7 &&
        abs(a.span.latitudeDelta - b.span.latitudeDelta) < 1e-7 && abs(a.span.longitudeDelta - b.span.longitudeDelta) < 1e-7
    }
    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: CarriedMap
        var requested: MKCoordinateRegion?
        var clusters: [MapCluster] = []
        var dark = false
        var userMoved = false
        init(_ parent: CarriedMap) { self.parent = parent }
        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            HomeMapDecoration.renderer(overlay) ?? CountryRenderer(overlay: overlay, dark: dark)
        }
        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            guard let point = annotation as? CountryPin else { return HomeMapDecoration.view(mapView, annotation: annotation) }
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: "carried") ?? MKAnnotationView(annotation: point, reuseIdentifier: "carried")
            view.annotation = point
            view.subviews.forEach { $0.removeFromSuperview() }
            let content = UIHostingConfiguration { parent.pin(point.cluster).allowsHitTesting(false).accessibilityHidden(true) }
                .margins(.all, 0).makeContentView()
            view.frame = CGRect(x: 0, y: 0, width: 68, height: 68)
            content.frame = view.bounds
            view.addSubview(content)
            view.isAccessibilityElement = true
            view.accessibilityLabel = point.title
            view.accessibilityTraits = .button
            return view
        }
        func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
            guard let point = annotation as? CountryPin else { return }
            mapView.deselectAnnotation(annotation, animated: false)
            parent.select(point.cluster)
        }
        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            func touching(_ view: UIView) -> Bool {
                view.gestureRecognizers?.contains { [.began, .changed].contains($0.state) } == true || view.subviews.contains(where: touching)
            }
            userMoved = touching(mapView)
        }
        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let region = mapView.region, moved = userMoved
            HomeMapDecoration.update(mapView, location: parent.home)
            DispatchQueue.main.async { [weak self] in self?.parent.changed(region, moved) }
        }
    }
}

extension CLLocationCoordinate2D {
    /// Where a pin is put. MapKit (seen on iOS 27.0) draws an annotation at exactly 0,0 far off
    /// the screen, in MKMapView and in the SwiftUI Map; about a centimetre beside it is placed
    /// right (hmobile#457). A camera without a fix writes 0,0, so such items are real.
    static func pin(_ lat: Double, _ lon: Double) -> Self {
        lat == 0 && lon == 0 ? .init(latitude: 1e-7, longitude: 1e-7) : .init(latitude: lat, longitude: lon)
    }
}

private final class CountryPin: NSObject, MKAnnotation {
    let cluster: MapCluster
    let title: String?
    var coordinate: CLLocationCoordinate2D { .pin(cluster.lat, cluster.lon) }
    init(_ cluster: MapCluster, title: String) { self.cluster = cluster; self.title = title }
}

final class CountryWorld: NSObject, MKOverlay {
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    let boundingMapRect = MKMapRect.world
    func canReplaceMapContent() -> Bool { true }
}

/// Immutable paths and colors are consumed by MapKit's background drawing queues.
final class CountryRenderer: MKOverlayRenderer {
    private let lock = NSLock()
    private var darkValue: Bool
    init(overlay: any MKOverlay, dark: Bool) {
        darkValue = dark
        super.init(overlay: overlay)
    }
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        // Palette is captured on the main thread before MapKit asks for a redraw.
        let palette = lock.withLock { darkValue }
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: 1) }
        context.setFillColor(palette ? color(0.08, 0.15, 0.22) : color(0.73, 0.85, 0.93))
        context.fill(rect(for: mapRect))
        context.setFillColor(palette ? color(0.22, 0.30, 0.25) : color(0.94, 0.92, 0.85))
        context.setStrokeColor(palette ? color(0.53, 0.60, 0.54) : color(0.48, 0.55, 0.49))
        context.setLineWidth(1 / zoomScale)
        for country in CountryGeometry.all where country.bounds.intersects(rect(for: mapRect)) {
            context.addPath(country.path)
            context.drawPath(using: .eoFillStroke)
        }
        let textColor = palette ? color(0.88, 0.90, 0.88) : color(0.19, 0.25, 0.21)
        for country in CountryGeometry.all where country.bounds.width * zoomScale > 90 && country.bounds.height * zoomScale > 55 {
            guard rect(for: mapRect).insetBy(dx: -240 / zoomScale, dy: -30 / zoomScale).contains(country.label) else { continue }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: country.name, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            guard country.bounds.width * zoomScale > width + 12 else { continue }
            context.saveGState()
            context.translateBy(x: country.label.x, y: country.label.y)
            context.scaleBy(x: 1 / zoomScale, y: -1 / zoomScale)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: -width / 2, y: 0)
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
    func setDark(_ value: Bool) {
        lock.withLock { darkValue = value }
        setNeedsDisplay()
    }
}

private struct CountryGeometry: @unchecked Sendable {
    let path: CGPath
    let bounds: CGRect
    let name: String
    let label: CGPoint
    static let all: [CountryGeometry] = {
        guard let url = Bundle.main.url(forResource: "carried-world", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let shapes = try? JSONSerialization.jsonObject(with: bytes) as? [[String: Any]] else { return [] }
        return shapes.compactMap { shape in
            guard let rings = shape["rings"] as? [[[Double]]] else { return nil }
            let path = CGMutablePath()
            for ring in rings {
                for (index, pair) in ring.enumerated() where pair.count == 2 {
                    let point = MKMapPoint(CLLocationCoordinate2D(latitude: max(-85.0511, min(85.0511, pair[1])), longitude: pair[0]))
                    if index == 0 { path.move(to: CGPoint(x: point.x, y: point.y)) }
                    else { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
                }
                path.closeSubpath()
            }
            guard let name = shape["name"] as? String, let label = shape["label"] as? [Double], label.count == 2 else { return nil }
            let point = MKMapPoint(CLLocationCoordinate2D(latitude: label[1], longitude: label[0]))
            return CountryGeometry(path: path.copy()!, bounds: path.boundingBoxOfPath, name: name, label: CGPoint(x: point.x, y: point.y))
        }
    }()
}
