import CryptoKit
import Foundation
import Darwin

public enum CarriedError: Error, LocalizedError, Sendable, Equatable {
    case locked, unavailable, storage(String), integrity(String), protocolViolation(String)
    public var errorDescription: String? {
        switch self {
        case .locked: translated("Sign in to open this carried copy.")
        case .unavailable: translated("This copy is locked until access is verified.")
        case .storage(let message), .integrity(let message), .protocolViolation(let message): message
        }
    }
}

/// Owned storage only. Write, synchronize, then rename; never replace the usable manifest early.
struct CarriedDisk {
    let directory: URL
    var completeProtection = false
    func makeDirectory(_ url: URL) throws {
        #if os(iOS)
        let attributes: [FileAttributeKey: Any]? = completeProtection ? [.protectionKey: FileProtectionType.complete] : nil
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
        #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #endif
    }

    func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return try decoder.decode(type, from: Data(contentsOf: url)) }
        catch { throw CarriedError.storage("Cannot read carried state: \(name)") }
    }
    func write<T: Encodable>(_ value: T, _ name: String) throws {
        do {
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]
            try Self.atomic(try encoder.encode(value), to: directory.appendingPathComponent(name), completeProtection: completeProtection)
        } catch let error as CarriedError { throw error }
        catch { throw CarriedError.storage("Cannot save carried state: \(name)") }
    }
    static func atomic(_ data: Data, to destination: URL, completeProtection: Bool = false) throws {
        let source = destination.deletingLastPathComponent().appendingPathComponent(".incoming-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: source) }
            #if os(iOS)
            try data.write(to: source, options: completeProtection ? .completeFileProtection : [])
            #else
            try data.write(to: source)
            #endif
            try finish(source, to: destination, completeProtection: completeProtection)
        } catch let error as CarriedError { throw error }
        catch { throw CarriedError.storage("Cannot write carried data") }
    }
    static func finish(_ source: URL, to destination: URL, completeProtection: Bool = false) throws {
        do {
            let file = try FileHandle(forWritingTo: source); defer { try? file.close() }; try file.synchronize()
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: completeProtection ? FileProtectionType.complete : .completeUntilFirstUserAuthentication], ofItemAtPath: source.path)
            #endif
            guard Darwin.rename(source.path, destination.path) == 0 else { throw CarriedError.storage("Cannot commit carried data") }
            let descriptor = Darwin.open(destination.deletingLastPathComponent().path, O_RDONLY)
            if descriptor >= 0 { _ = Darwin.fsync(descriptor); _ = Darwin.close(descriptor) }
        } catch let error as CarriedError { throw error }
        catch { throw CarriedError.storage("Cannot synchronize carried data") }
    }
    static func hash(_ url: URL) throws -> (String, Int) {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var hash = SHA256(), count = 0
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty { hash.update(data: data); count += data.count }
        return (hash.finalize().map { String(format: "%02x", $0) }.joined(), count)
    }
}

extension AppClient {
    /// Whole-body deadline for a resource of `bytes`: the request's own minute, or long enough
    /// at 32 KB/s (a weak cellular or VPN path), whichever is longer. Inactivity still fails fast.
    static func downloadBound(_ bytes: Int) -> TimeInterval { max(60, Double(bytes) / 32_000) }

    /// Stream into an owned object file; verify its declared type, length and hash before commit.
    public func syncResource(_ resource: SyncResource, to destination: URL, completeProtection: Bool = false) async throws {
        // Default service class: `.background` let iOS throttle a sync the person waits for on Home.
        var request = URLRequest(url: resolve(resource.path, against: base))
        var token = try await auth?.accessToken()
        for attempt in 0..<2 {
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            request.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            let (temporary, response) = try await http.bounded(request, total: Self.downloadBound(resource.bytes)) { [request] in try await http.session.download(for: request) }
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse else { throw HMError.transport("Missing resource response") }
            if response.statusCode == 401, attempt == 0, let auth, let refused = token { token = try await auth.renew(after: refused); continue }
            guard (200..<300).contains(response.statusCode) else {
                let file = try? FileHandle(forReadingFrom: temporary)
                defer { try? file?.close() }
                let body = (try? file?.read(upToCount: 64 * 1024)) ?? Data()
                throw HTTP.error(response.statusCode, body)
            }
            try Task.checkCancellation()
            let (hash, bytes) = try CarriedDisk.hash(temporary)
            guard hash == resource.sha256, bytes == resource.bytes,
                  response.mimeType?.lowercased() == resource.mime.lowercased() else { throw CarriedError.integrity("Downloaded resource differs from its manifest") }
            let disk = CarriedDisk(directory: destination.deletingLastPathComponent(), completeProtection: completeProtection)
            try disk.makeDirectory(disk.directory)
            let incoming = destination.deletingLastPathComponent().appendingPathComponent(".incoming-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: incoming) }
            try FileManager.default.copyItem(at: temporary, to: incoming)
            try Task.checkCancellation()
            try CarriedDisk.finish(incoming, to: destination, completeProtection: completeProtection)
            return
        }
        throw HMError.unauthenticated("Resource refused after renewal")
    }
}
