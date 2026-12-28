import Foundation

/// Public, privacy-minimized household location (§6). Address/postcode text is never retained here.
public struct HomeLocation: Sendable, Equatable, Codable {
    public let precision: String
    public let lat: Double?
    public let lon: Double?
    public let radiusM: Double?
    public let country: String?
    public let city: String?
    public let timezone: String?
    enum CodingKeys: String, CodingKey { case precision, lat, lon, country, city, timezone, radiusM = "radius_m" }

    public init(precision: String, lat: Double? = nil, lon: Double? = nil, radiusM: Double? = nil,
                country: String? = nil, city: String? = nil, timezone: String? = nil) {
        self.precision = precision; self.lat = lat; self.lon = lon; self.radiusM = radiusM
        self.country = country; self.city = city; self.timezone = timezone
    }
    public var hasPoint: Bool {
        guard ["country", "city", "postcode", "address"].contains(precision),
              let lat, let lon, let radiusM else { return false }
        return Self.validPoint(lat, lon) && radiusM.isFinite && radiusM >= 0
    }
    public static func validPoint(_ lat: Double, _ lon: Double) -> Bool {
        lat.isFinite && lon.isFinite && (-90...90).contains(lat) && (-180...180).contains(lon)
    }
    /// Wrapped longitude keeps Home visible when a camera straddles the date line.
    public func isInside(lat centerLat: Double, lon centerLon: Double, latSpan: Double, lonSpan: Double) -> Bool {
        guard hasPoint, let lat, let lon else { return false }
        let d = abs((lon - centerLon).truncatingRemainder(dividingBy: 360))
        return abs(lat - centerLat) <= latSpan / 2 && min(d, 360 - d) <= lonSpan / 2
    }
    public var summary: String {
        guard hasPoint, let radiusM else { return translated("Not set") }
        let distance = radiusM < 1000 ? "\(Int(radiusM.rounded())) m" : "\(String(format: "%g", radiusM / 1000)) km"
        return translated("\(city.flatMap { $0.isEmpty ? nil : $0 } ?? country ?? translated("Home")), within \(distance)")
    }
    public static func from(_ value: JSONValue?) -> HomeLocation? {
        guard let value, let data = try? JSONEncoder().encode(value),
              let location = try? JSONDecoder().decode(Self.self, from: data), location.hasPoint else { return nil }
        return location
    }
}

extension Home {
    public var supportsHomeLocation: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major == 2 || (version.major == 1 && version.minor >= 35)
    }
}

extension HMCClient {
    /// Capability-gated to avoid probing a route absent from older servers.
    public func homeLocation(advertisedBy home: Home) async throws(HMError) -> HomeLocation? {
        guard home.supportsHomeLocation else { return nil }
        let data = try await HTTP.authorized(URLRequest(url: api("location")), auth: self, http: http,
                                             delegate: SettingsRequestDelegate())
        let value = try HTTP.decode(HomeLocation.self, data)
        guard value.precision == "none" || value.hasPoint else { throw .decoding("Invalid home location") }
        return value
    }
}
