import SwiftUI

struct TripMap: Sendable {
    struct Pin: Identifiable, Sendable {
        let id: Int
        let point: CGPoint
        let name: String
        let uri: String?
    }

    let image: UIImage
    let pins: [Pin]
    let location: CGPoint?
    var next: String? = nil

    func highlighting(_ uri: String?) -> Self {
        var map = self
        map.next = uri
        return map
    }

    var imageView: some View {
        GeometryReader { proxy in
            let scale = max(proxy.size.width / image.size.width, proxy.size.height / image.size.height)
            let x = (proxy.size.width - image.size.width * scale) / 2
            let y = (proxy.size.height - image.size.height * scale) / 2
            ZStack {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                ForEach(pins) { pin in
                    if pin.uri == nil || pin.uri != next {
                        Circle().fill(.red).strokeBorder(.white, lineWidth: 1.5)
                            .frame(width: 8, height: 8)
                            .position(x: x + pin.point.x * scale, y: y + pin.point.y * scale)
                    }
                }
                if let pin = pins.first(where: { $0.uri != nil && $0.uri == next }) {
                    Image(systemName: "mappin.circle.fill").font(.title3).foregroundStyle(.red, .white)
                        .position(x: x + pin.point.x * scale, y: y + pin.point.y * scale)
                }
                if let location {
                    Circle().fill(.blue).strokeBorder(.white, lineWidth: 2)
                        .frame(width: 12, height: 12)
                        .position(x: x + location.x * scale, y: y + location.y * scale)
                }
            }
            .clipped()
        }
        .accessibilityLabel(Text("Trip map"))
        .accessibilityValue(Text(pins.map(\.name).joined(separator: ", ")))
    }
}

#if HM_TRIP_WIDGET
import CoreLocation
import HMSDK
import MapKit
import WidgetKit

extension TripMap {
    @MainActor static func make(places: [WidgetFeed.Place], size: CGSize, medium: Bool) async -> Self? {
        let points = places.compactMap { place -> (WidgetFeed.Place, CLLocationCoordinate2D)? in
            let coordinate = CLLocationCoordinate2D(latitude: place.lat, longitude: place.lon)
            return CLLocationCoordinate2DIsValid(coordinate) ? (place, coordinate) : nil
        }
        guard let anchor = points.first?.1 else { return nil }

        // Wrap around the first stop so a city near the date line stays together.
        let latitudes = points.map { $0.1.latitude }
        let offsets = points.map { ($0.1.longitude - anchor.longitude).remainder(dividingBy: 360) }
        guard let south = latitudes.min(), let north = latitudes.max(),
              let west = offsets.min(), let east = offsets.max() else { return nil }
        let center = CLLocationCoordinate2D(latitude: (south + north) / 2,
            longitude: (anchor.longitude + (west + east) / 2).remainder(dividingBy: 360))

        let options = MKMapSnapshotter.Options()
        let mapWidth = medium ? (size.width - 42) / 2 : size.width - 32
        let mapHeight = medium ? size.height - 32 : size.height - 104
        options.size = CGSize(width: max(100, mapWidth), height: max(100, mapHeight))
        options.traitCollection = UITraitCollection(displayScale: 2)
        options.region = MKCoordinateRegion(center: center, span: MKCoordinateSpan(
            latitudeDelta: max(0.025, min(160, (north - south) * 1.6)),
            longitudeDelta: max(0.025, min(360, (east - west) * 1.6))))
        options.preferredConfiguration = MKStandardMapConfiguration(emphasisStyle: .muted)
        let location = await TripWidgetLocation().current()
        let bounds = CGRect(origin: .zero, size: options.size).insetBy(dx: 6, dy: 6)
        return await MapRead(options).snapshot { snapshot in
            let pins = points.enumerated().map { index, pair in
                Pin(id: index, point: snapshot.point(for: pair.1), name: pair.0.name, uri: pair.0.uri)
            }
            // Location never affects the map request.
            let dot = location.map { snapshot.point(for: $0) }.flatMap { bounds.contains($0) ? $0 : nil }
            return TripMap(image: snapshot.image, pins: pins, location: dot)
        }
    }
}

@MainActor private final class MapRead {
    private let snapshotter: MKMapSnapshotter
    private var result: CheckedContinuation<TripMap?, Never>?
    private var deadline: Task<Void, Never>?

    init(_ options: MKMapSnapshotter.Options) { snapshotter = MKMapSnapshotter(options: options) }

    func snapshot(render: @escaping @Sendable (MKMapSnapshotter.Snapshot) -> TripMap) async -> TripMap? {
        await withCheckedContinuation { result in
            self.result = result
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.finish(nil)
            }
            snapshotter.start(with: .main) { [weak self] snapshot, _ in
                let map = snapshot.map(render)
                Task { @MainActor in self?.finish(map) }
            }
        }
    }

    private func finish(_ snapshot: TripMap?) {
        guard let result else { return }
        self.result = nil
        deadline?.cancel()
        if snapshot == nil { snapshotter.cancel() }
        result.resume(returning: snapshot)
    }
}

@MainActor private final class TripWidgetLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var result: CheckedContinuation<CLLocationCoordinate2D?, Never>?
    private var deadline: Task<Void, Never>?

    func current() async -> CLLocationCoordinate2D? {
        guard Shared.defaults.bool(forKey: "widgets.trip.location"), manager.isAuthorizedForWidgetUpdates,
              manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
        else { return nil }
        return await withCheckedContinuation { result in
            self.result = result
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyKilometer
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.finish(nil)
            }
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        let coordinate = location.flatMap { value in
            value.horizontalAccuracy >= 0 && abs(value.timestamp.timeIntervalSinceNow) < 300 ? value.coordinate : nil
        }
        Task { @MainActor in finish(coordinate) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        Task { @MainActor in finish(nil) }
    }

    private func finish(_ coordinate: CLLocationCoordinate2D?) {
        guard let result else { return }
        self.result = nil
        deadline?.cancel()
        manager.stopUpdatingLocation()
        result.resume(returning: coordinate)
    }
}

@main
struct HMTripWidget: Widget {
    init() { Shared.useLanguage() }

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "HMTrip", provider: ScheduleProvider(kind: .trip)) { HMWidgetView(entry: $0).environment(\.locale, EuropeanFormat.locale()) }
            .configurationDisplayName("Trip")
            .description("Days until your trip, its next leg and the places on its map.")
            .supportedFamilies(allFamilies)
    }
}
#endif
