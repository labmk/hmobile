import Foundation

/// The app-relative route and directions advertised by the photo app (§17).
public struct PhotoSyncDeclaration: Decodable, Equatable, Sendable {
    public let path: String
    public let rows: [String: [String]]
    public let corrections: Bool?
}

public enum SyncBoardSave: Sendable {
    case saved(JSONValue)
    case conflict(current: JSONValue)
}

/// Enough of the board envelope to identify first-run setup and reject unfamiliar policy.
public struct SyncBoardSetup: Sendable {
    public let revision: Int
    public let hasPhotoApp: Bool
    public let uploadsNewItems: Bool

    public init(_ value: JSONValue) throws(HMError) {
        guard case .object(let board) = value, let revision = board["revision"]?.int, revision >= 0,
              let sync = board["sync"]?.bool, let app = board["app"], case .object(let rows) = board["rows"],
              case .object(let cleanup) = board["cleanup"], cleanup["keep_favourites"]?.bool != nil,
              let days = cleanup["after_days"],
              days == .null || days.int.map({ (1...3650).contains($0) }) == true else {
            throw .decoding("Invalid photo sync board")
        }
        let knownRows: Set<String> = ["new_items", "new_albums", "album_contents", "deleted_items", "deleted_albums"]
        let directions: Set<String> = ["off", "to_hmfoto", "to_device", "both"]
        guard app == .null || app.string?.isEmpty == false,
              ["equal", "hmfoto_primary", "device_primary", "custom"].contains(board["preset"]?.string ?? ""),
              Set(rows.keys) == knownRows,
              rows.values.allSatisfy({ row in
                  guard case .object(let fields) = row, let current = fields["value"]?.string,
                        case .array(let allowed) = fields["allowed"] else { return false }
                  let offered = Set(allowed.compactMap(\.string))
                  return allowed.allSatisfy { $0.string != nil } && offered.isSubset(of: directions)
                      && offered.contains("off") && offered.contains(current)
              }) else {
            throw .contract(["Update HMC on this iPhone to use these photo sync settings."])
        }
        self.revision = revision
        hasPhotoApp = app.string != nil
        if case .object(let row) = rows["new_items"] {
            uploadsNewItems = !sync || (hasPhotoApp && row["value"]?.string == "to_hmfoto")
        } else {
            uploadsNewItems = !sync
        }
    }
}

/// Effective rules for one direction of album sync. A changed activation starts a new baseline
/// even if both the old and new values allow the same direction.
public struct AlbumDirectionPolicy: Codable, Equatable, Sendable {
    public enum Direction: String, Sendable {
        case toDevice = "to_device"
        case toHMFoto = "to_hmfoto"
    }
    public let revision: Int
    public let creation: String?
    public let contents: String?
    public let deletion: String?
    public var isActive: Bool { creation != nil || contents != nil || deletion != nil }

    public init(board: JSONValue, declaration: PhotoSyncDeclaration?, direction: Direction = .toDevice) throws(HMError) {
        let setup = try SyncBoardSetup(board)
        revision = setup.revision
        let applies = board["sync"]?.bool == true && board["app"]?.string == "hmfoto"
        func activation(_ row: String) throws(HMError) -> String? {
            guard applies, let declaration, let fields = board["rows"]?[row],
                  ["both", direction.rawValue].contains(fields["value"]?.string ?? "") else { return nil }
            guard declaration.rows[row]?.contains(direction.rawValue) == true,
                  let since = fields["since"]?.string,
                  photoSyncDate(since) != nil else {
                throw .decoding("Invalid album sync activation")
            }
            return since
        }
        creation = try activation("new_albums")
        contents = try activation("album_contents")
        deletion = try activation("deleted_albums")
    }
}

/// Effective deleted-items directions, verified against the mounted HMFoto declaration.
public struct BoardPhotoDeletePolicy: Sendable {
    public let revision: Int
    public let toDeviceSince: Date?
    public let toHMFotoSince: Date?

    public init(board: JSONValue, declaration: PhotoSyncDeclaration?) throws(HMError) {
        revision = try SyncBoardSetup(board).revision
        toDeviceSince = try Self.activation(board, declaration: declaration, direction: "to_device")
        toHMFotoSince = try Self.activation(board, declaration: declaration, direction: "to_hmfoto")
    }

    private static func activation(_ board: JSONValue, declaration: PhotoSyncDeclaration?, direction: String) throws(HMError) -> Date? {
        guard board["sync"]?.bool == true, board["app"]?.string == "hmfoto",
              declaration?.rows["deleted_items"]?.contains(direction) == true,
              let row = board["rows"]?["deleted_items"],
              ["both", direction].contains(row["value"]?.string ?? "") else { return nil }
        guard let since = row["since"]?.string, let date = photoSyncDate(since) else {
            throw .decoding("Invalid deleted-items activation")
        }
        return date
    }
}

func photoSyncDate(_ value: String) -> Date? {
    (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true))) ??
    (try? Date(value, strategy: .iso8601))
}

extension Home {
    public var supportsSyncBoard: Bool {
        guard let contract, let version = ContractVersion(contract) else { return false }
        return version.major == 2 || (version.major == 1 && version.minor >= 66)
    }
}

/// A refused batch never changed the library. Callers must refresh policy or obtain approval.
public enum PhotoSyncWrite: Sendable {
    case applied(JSONValue)
    case boardChanged(revision: Int)
    case confirmationRequired(count: Int)
}

extension HMCClient {
    /// Fetch current policy only on HMCs that offer the board. A supported HMC's
    /// request failure is surfaced, so callers cannot act on an older policy.
    public func syncBoard() async throws(HMError) -> JSONValue? {
        guard try await home().supportsSyncBoard else { return nil }
        return try await readSyncBoard()
    }

    public func readSyncBoard() async throws(HMError) -> JSONValue {
        try HTTP.decode(JSONValue.self, await HTTP.authorized(URLRequest(url: api("sync-board")), auth: self, http: http))
    }

    /// The patch carries only the edited fields. The server supplies the current board on conflict.
    public func saveSyncBoard(revision: Int, changes: [String: JSONValue]) async throws(HMError) -> SyncBoardSave {
        var request = try photoSyncRequest(api("sync-board"), method: "PUT", fields: changes)
        request.setValue("\"\(revision)\"", forHTTPHeaderField: "If-Match")
        let (status, data) = try await HTTP.authorizedWithStatus(request, auth: self, http: http, additionalStatus: 412)
        let reply = try HTTP.decode([String: JSONValue].self, data)
        if status != 412 { return .saved(.object(reply)) }
        guard let current = reply["current"], case .object = current else {
            throw .decoding("Missing current sync board")
        }
        return .conflict(current: current)
    }

    public func reportPhotoSync(device: String, name: String, lastRun: JSONValue? = nil) async throws(HMError) -> JSONValue {
        guard !device.isEmpty, device.utf8.count <= 64,
              device.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil,
              device != ".", device != ".." else { throw .http(400, "Invalid sync device identifier") }
        var fields: [String: JSONValue] = ["name": .string(name)]
        fields["last_run"] = lastRun
        let request = try photoSyncRequest(api("sync-board/devices/\(device)"), method: "PUT", fields: fields)
        return try HTTP.decode(JSONValue.self, await HTTP.authorized(request, auth: self, http: http))
    }
}

extension AppClient {
    public func photoProof(_ items: [JSONValue], using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try await photoSyncPost("proof", fields: ["items": .array(items)], using: declaration)
    }

    public func binPhotos(_ items: [JSONValue], device: String, revision: Int, key: String, confirmed: Bool = false,
                          using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoSyncWrite {
        try await photoSyncWrite("bin", fields: ["items": .array(items), "device": .string(device), "confirmed": .bool(confirmed)],
                                 revision: revision, key: key, using: declaration)
    }

    public func binnedPhotos(after: Int? = nil, limit: Int? = nil, using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try await photoSyncPage(JSONValue.self, "bin", after: after, limit: limit, using: declaration)
    }

    public func restoreBinnedPhotos(_ uris: [String], key: String, using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try await photoSyncPost("bin/restore", fields: ["uris": .array(uris.map(JSONValue.string))], key: key, using: declaration)
    }

    public func photoDeletes(after: Int? = nil, limit: Int? = nil, using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        try await photoSyncPage(JSONValue.self, "deletes", after: after, limit: limit, using: declaration)
    }

    public func writePhotoAlbums(_ operations: [JSONValue], device: String, revision: Int, key: String,
                                 using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoSyncWrite {
        try await photoSyncWrite("albums", fields: ["ops": .array(operations), "device": .string(device)],
                                 revision: revision, key: key, using: declaration)
    }

    func boardPhotoDeletes(after: Int, using declaration: PhotoSyncDeclaration) async throws(HMError) -> BoardPhotoDeletePage {
        try await photoSyncPage(BoardPhotoDeletePage.self, "deletes", after: after, limit: 100, using: declaration)
    }

    private func photoSyncPage<Result: Decodable>(_ type: Result.Type, _ route: String, after: Int?, limit: Int?,
                                                   using declaration: PhotoSyncDeclaration) async throws(HMError) -> Result {
        guard let auth else { throw .unauthenticated("Photo sync requires an account") }
        let url = try photoSyncURL(route, using: declaration)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            throw .contract(["Invalid photo sync URL"])
        }
        let query = [after.map { URLQueryItem(name: "after", value: String($0)) },
                     limit.map { URLQueryItem(name: "limit", value: String($0)) }].compactMap { $0 }
        if !query.isEmpty { components.queryItems = query }
        guard let endpoint = components.url else { throw .contract(["Invalid photo sync URL"]) }
        let request = URLRequest(url: endpoint)
        return try HTTP.decode(type, await HTTP.authorized(request, auth: auth, http: http))
    }

    func photoSyncPost(_ route: String, fields: [String: JSONValue], key: String? = nil,
                               using declaration: PhotoSyncDeclaration) async throws(HMError) -> JSONValue {
        guard let auth else { throw .unauthenticated("Photo sync requires an account") }
        var request = try photoSyncRequest(photoSyncURL(route, using: declaration), method: "POST", fields: fields)
        if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
        return try HTTP.decode(JSONValue.self, await HTTP.authorized(request, auth: auth, http: http))
    }

    private func photoSyncWrite(_ route: String, fields: [String: JSONValue], revision: Int, key: String,
                                using declaration: PhotoSyncDeclaration) async throws(HMError) -> PhotoSyncWrite {
        guard let auth else { throw .unauthenticated("Photo sync requires an account") }
        var request = try photoSyncRequest(photoSyncURL(route, using: declaration), method: "POST", fields: fields)
        request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        request.setValue(String(revision), forHTTPHeaderField: "X-HM-Board")
        let (status, data) = try await HTTP.authorizedWithStatus(request, auth: auth, http: http, additionalStatus: 409)
        let reply = try HTTP.decode([String: JSONValue].self, data)
        if status != 409 { return .applied(.object(reply)) }
        if let current = reply["revision"]?.int { return .boardChanged(revision: current) }
        if route == "bin", reply["error"]?.string == "burst", let count = reply["count"]?.int {
            return .confirmationRequired(count: count)
        }
        throw HTTP.error(status, data)
    }

    func photoSyncURL(_ route: String, using declaration: PhotoSyncDeclaration) throws(HMError) -> URL {
        guard FileResource.relative(declaration.path) else { throw .contract(["Invalid photo sync path"]) }
        return base.appendingPathComponent(declaration.path).appendingPathComponent(route)
    }
}

private func photoSyncRequest(_ url: URL, method: String, fields: [String: JSONValue]) throws(HMError) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    do { request.httpBody = try encoder.encode(fields) }
    catch { throw .transport("Could not encode photo sync request") }
    return request
}
