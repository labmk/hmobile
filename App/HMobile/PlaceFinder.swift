import CoreLocation
import Observation

/// Where the person is, asked once per tap on the map's arrow. Nothing is kept or sent.
@Observable @MainActor final class PlaceFinder: NSObject, @preconcurrency CLLocationManagerDelegate {
    private(set) var looking = false
    /// A place was found: the map shows the person's dot from then on.
    private(set) var shown = false
    var refused = false
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var last: CLLocation?

    func find() async -> CLLocationCoordinate2D? {
        guard !looking else { return nil }
        (looking, last) = (true, nil)
        defer { looking = false; manager?.stopUpdatingLocation() }
        let manager = manager ?? CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            // The system's question stays up as long as the person needs.
            while manager.authorizationStatus == .notDetermined, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { refused = true; return nil }
        manager.startUpdatingLocation()
        let end = ContinuousClock.now + .seconds(8)
        while last == nil, ContinuousClock.now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard let last else { refused = !Task.isCancelled; return nil }
        shown = true
        return last.coordinate
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // The first answer can be an old one, from where the phone was before.
        if let fix = locations.last, fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) < 120 { last = fix }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {}
}
