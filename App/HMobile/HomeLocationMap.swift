import HMSDK
import MapKit
import SwiftUI

extension HomeLocation {
    var coordinate: CLLocationCoordinate2D? {
        guard hasPoint, let lat, let lon else { return nil }
        return .init(latitude: lat, longitude: lon)
    }
    func inside(_ region: MKCoordinateRegion?) -> HomeLocation? {
        guard let region, isInside(lat: region.center.latitude, lon: region.center.longitude,
                                  latSpan: region.span.latitudeDelta, lonSpan: region.span.longitudeDelta) else { return nil }
        return self
    }
}

private final class HomeAnnotation: NSObject, MKAnnotation {
    let location: HomeLocation
    let title: String? = translated("Home")
    var coordinate: CLLocationCoordinate2D { location.coordinate! }
    init(_ location: HomeLocation) { self.location = location }
}

/// Decorations never call setRegion/showAnnotations. Existing content alone owns camera fitting.
@MainActor enum HomeMapDecoration {
    static func update(_ map: MKMapView, location: HomeLocation?) {
        let old = map.annotations.compactMap { $0 as? HomeAnnotation }
        let value = location?.inside(map.region)
        guard old.first?.location != value || old.count > 1 else { return }
        map.removeAnnotations(old)
        map.removeOverlays(map.overlays.filter { ($0 as? MKCircle)?.title == "Home" })
        guard let value, let coordinate = value.coordinate else { return }
        let circle = MKCircle(center: coordinate, radius: value.radiusM ?? 0)
        circle.title = "Home"
        map.addOverlay(circle, level: .aboveLabels)
        map.addAnnotation(HomeAnnotation(value))
    }
    static func renderer(_ overlay: any MKOverlay) -> MKOverlayRenderer? {
        guard let circle = overlay as? MKCircle, circle.title == "Home" else { return nil }
        let renderer = MKCircleRenderer(circle: circle)
        renderer.strokeColor = .systemOrange; renderer.fillColor = .systemOrange.withAlphaComponent(0.13)
        renderer.lineWidth = 2
        return renderer
    }
    static func view(_ map: MKMapView, annotation: any MKAnnotation) -> MKAnnotationView? {
        guard annotation is HomeAnnotation else { return nil }
        let view = map.dequeueReusableAnnotationView(withIdentifier: "home") as? MKMarkerAnnotationView ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: "home")
        view.annotation = annotation; view.markerTintColor = .systemOrange
        view.glyphImage = UIImage(systemName: "house.fill"); view.displayPriority = .required
        view.isAccessibilityElement = true; view.accessibilityLabel = translated("Home")
        return view
    }
}
