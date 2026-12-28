import CoreLocation
import SwiftUI
import WidgetKit

struct TripWidgetSettings: View {
    @AppStorage("widgets.trip.location", store: Shared.defaults) private var enabled = false
    @State private var manager = CLLocationManager()

    var body: some View {
        Section {
            Toggle("My location on the Trip widget", isOn: $enabled)
                .onChange(of: enabled) { _, enabled in
                    if enabled, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
                    WidgetCenter.shared.reloadTimelines(ofKind: "HMTrip")
                }
        } header: {
            Text("Widgets")
        } footer: {
            Text("Shows your location near the trip’s places when iOS can get a fix during a widget refresh. Your location stays on this device.")
        }
    }
}
