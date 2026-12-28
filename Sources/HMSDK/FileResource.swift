import Foundation

/// §13 original file, fetched with the app token, never an unauthenticated external link.
public struct FileResource: Sendable, Equatable, Decodable, Identifiable {
    public let path: String
    public let mime: String
    public let name: String
    public let bytes: Int?
    public var id: String { path }
    enum CodingKeys: CodingKey { case path, mime, name, bytes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        mime = try c.decode(String.self, forKey: .mime)
        name = try c.decode(String.self, forKey: .name)
        bytes = try c.decodeIfPresent(Int.self, forKey: .bytes)
        guard Self.relative(path), !mime.isEmpty, !name.isEmpty,
              ![".", ".."].contains(name), !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              bytes.map({ $0 >= 0 }) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: c, debugDescription: "Invalid original file descriptor")
        }
    }
    static func relative(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let components = URLComponents(string: path), components.scheme == nil,
              components.host == nil, components.fragment == nil else { return false }
        // Encoded separators and dot segments must not escape the mounted app base.
        let decoded = components.percentEncodedPath.removingPercentEncoding ?? ""
        return !decoded.hasPrefix("/") && !decoded.contains("\\") && !decoded.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." })
    }
    public static func values(_ value: JSONValue?) -> [FileResource] {
        guard let value else { return [] }
        let values: [JSONValue] = if case .array(let values) = value { values } else { [value] }
        return values.compactMap { value in
            guard let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }
}

extension AppClient {
    /// Original bytes, with the normal one-renewal session rule. The caller owns any saved copy.
    public func file(_ file: FileResource) async throws(HMError) -> Data {
        let data = try await self.data(file.path)
        if let bytes = file.bytes, data.count != bytes { throw .decoding("Original file length differs from its descriptor") }
        return data
    }
}
