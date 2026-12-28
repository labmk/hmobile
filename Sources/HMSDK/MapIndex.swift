import Foundation

// The map index (contract 1.61, hmkit#498, hmobile#270): an entity with the map layout may
// declare `map.path`, answering every item it can place in one answer with an ETag, and 304 to a
// matching If-None-Match. The Places map paged every photo, up to 2000 items, on every visit.

public struct MapIndexPath: Sendable, Equatable, Codable {
    public let path: String
}

/// The index as answered, with its tag, kept by the client and revalidated.
public struct MapIndex: Sendable, Equatable, Codable {
    public struct Entry: Sendable, Equatable, Codable {
        public let id: String
        public let geo: JSONValue
        public let date: String?
        public let thumb: String?
    }
    public var items: [Entry]
    public var etag: String?

    /// As list items with the entity's own keys, so the map draws them as it draws a list page.
    /// Newest first, as the list is: a pin's face and a place's sheet follow this order, and
    /// hmedia answers in upload order ("not sorted by date"). Undated last;
    /// ISO dates and datetimes compare as text.
    public func items(for e: ViewEntity) -> [Item] {
        let g = e.field(.geo)?.key, d = e.field(.date)?.key, t = e.field(.thumb)?.key
        let ordered = items.enumerated().sorted { a, b in
            switch (a.element.date, b.element.date) {
            case let (x?, y?) where x != y: return x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
        return ordered.map { x in
            var v: [String: JSONValue] = [:]
            if let g { v[g] = x.geo }
            if let d, let date = x.date { v[d] = .string(date) }
            if let t, let thumb = x.thumb { v[t] = .string(thumb) }
            return Item(id: x.id, values: v)
        }
    }
}

public enum MapIndexAnswer: Sendable, Equatable {
    case fresh(MapIndex)
    /// 304: the kept index stands.
    case unchanged
}

/// The response a request ended with, for a header the body does not carry.
final class ResponseCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var response: HTTPURLResponse?
    func set(_ r: HTTPURLResponse?) { lock.withLock { response = r } }
    var value: HTTPURLResponse? { lock.withLock { response } }
}

extension AppClient {
    /// `GET <map.path>` with the kept tag. Nil where the entity declares no index or a carried
    /// copy answers (it pages its own list, all local).
    public func mapIndex(_ e: ViewEntity, etag: String?) async throws(HMError) -> MapIndexAnswer? {
        guard let path = e.map?.path, carried == nil else { return nil }
        var r = URLRequest(url: resolve(path, against: base))
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let capture = ResponseCapture()
        var tok = try await auth?.accessToken()
        for attempt in 0..<2 {
            var q = r
            if let tok { q.setValue("Bearer " + tok, forHTTPHeaderField: "Authorization") }
            q.setValue(AppLanguage.code, forHTTPHeaderField: "Accept-Language")
            let (st, body) = try await http.send(q, capture: capture)
            if st == 304 { return .unchanged }
            if (200..<300).contains(st) {
                struct Answer: Decodable { let items: [MapIndex.Entry] }
                let a = try HTTP.decode(Answer.self, body)
                return .fresh(MapIndex(items: a.items, etag: capture.value?.value(forHTTPHeaderField: "ETag")))
            }
            if st == 401, attempt == 0, let auth, let old = tok { tok = try await auth.renew(after: old); continue }
            throw HTTP.error(st, body)
        }
        throw .unauthenticated("refused after renewal")
    }
}
