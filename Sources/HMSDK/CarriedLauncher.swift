import Foundation

/// Last authorized launcher for one verified account. It contains no bearer/refresh token.
public actor CarriedLauncher {
    private let identity: CarriedIdentity
    private let disk: CarriedDisk
    private var locked = false
    private var refused: Bool
    public init(root: URL, origin: URL, account: String) throws {
        identity = CarriedIdentity(origin: origin, account: account, app: "_launcher")
        disk = CarriedDisk(directory: root.appendingPathComponent(identity.storageKey))
        refused = try disk.read(Bool.self, "refused.json") ?? false
    }
    public func read() throws -> Home? {
        guard !locked else { throw CarriedError.locked }
        guard !refused else { throw CarriedError.unavailable }
        return try disk.read(Home.self, "home.json")
    }
    public func save(_ home: Home) throws {
        guard !locked else { throw CarriedError.locked }
        if let handle = home.me?.handle, handle != identity.account { throw CarriedError.protocolViolation("Launcher account mismatch") }
        try disk.write(home, "home.json")
        try disk.write(false, "refused.json"); refused = false
    }
    public func readLocation() throws -> HomeLocation? {
        guard !locked else { throw CarriedError.locked }
        guard !refused, try disk.read(Bool.self, "location-refused.json") != true else { return nil }
        return try disk.read(HomeLocation.self, "location.json")
    }
    public func saveLocation(_ location: HomeLocation) throws {
        guard !locked, !refused else { throw CarriedError.locked }
        try disk.write(location, "location.json")
        try disk.write(false, "location-refused.json")
    }
    public func refuseLocation() throws { try disk.write(true, "location-refused.json") }
    public func refuse() throws {
        refused = true; try disk.write(true, "refused.json")
        try refuseLocation()
    }
    public func lock() { locked = true }
}
