import Foundation

// App operations Attention offers: update an app, and follow the work to its end. The rest of an
// app's operations are HMC's web pages.
//
// Built from spec §4 "App operations" (contract 1.12, pinned); OpsMockTests runs every call against
// mock-hmc. Admin only (404 for anyone else). A start answers 202 with the operation's id and the
// work goes on in HMC: `follow` polls it to the end. Times here are unix seconds (spec: "as before
// 1.12"), unlike the ISO times elsewhere. 409 is "busy" (another operation runs on that app) and
// surfaces as `HMError.http(409, message)`.
//
// Ops go out as Bearer only, never a cookie (spec "App operations for an admin"): every mounted
// app's script runs on HMC's origin with `hm_access`, so a cookie accepted here would let any app
// update or remove every app. `HTTP.authorized*` sends only Bearer and the native session keeps no
// cookie jar, so this holds here by construction; the mock cannot show a cookie refused.

public enum OpState: Sendable, Equatable, Decodable {
    case running, ok, rolledBack, unhealthy, failed, stopped
    case other(String)

    public init(from d: Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        switch s {
        case "running": self = .running
        case "ok": self = .ok
        case "rolled_back": self = .rolledBack
        case "unhealthy": self = .unhealthy
        case "failed": self = .failed
        case "stopped": self = .stopped
        default: self = .other(s)
        }
    }
}

public struct AppOperation: Sendable, Equatable, Decodable {
    /// HMC's id for it (a number on the wire; a string here, as a path segment).
    public let op: String
    public let app: String
    /// `update`, `restart`, `rollback`, ...: shown as text.
    public let kind: String
    public let who: String?
    public let fromImage: String?
    public let toImage: String?
    public let state: OpState
    public let detail: String?
    /// Unix seconds.
    public let started: Double?
    /// Unix seconds; set once the operation is over, whatever its state.
    public let finished: Double?
    enum CodingKeys: String, CodingKey { case op, app, kind, who, state, detail, started, finished, fromImage = "from_image", toImage = "to_image" }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        op = try c.flexID(forKey: .op)
        app = try c.decode(String.self, forKey: .app)
        kind = try c.decode(String.self, forKey: .kind)
        who = try c.decodeIfPresent(String.self, forKey: .who)
        fromImage = try c.decodeIfPresent(String.self, forKey: .fromImage)
        toImage = try c.decodeIfPresent(String.self, forKey: .toImage)
        state = try c.decode(OpState.self, forKey: .state)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        started = try c.decodeIfPresent(Double.self, forKey: .started)
        finished = try c.decodeIfPresent(Double.self, forKey: .finished)
    }

    public var isFinished: Bool { finished != nil }
}

extension KeyedDecodingContainer {
    /// An id HMC's schema may write as a number or a string.
    func flexID(forKey k: Key) throws -> String {
        if let s = try? decode(String.self, forKey: k) { return s }
        if let n = try? decode(Int.self, forKey: k) { return String(n) }
        return String(try decode(Double.self, forKey: k))
    }

}

extension HMCClient {
    /// `tag` is one of the app's `tagsAvailable`. Returns the operation's id; 409 while the app is busy.
    public func update(_ app: String, tag: String) async throws(HMError) -> String {
        try await start("ops/apps/" + Self.segment(app) + "/update", ["tag": .string(tag)])
    }

    /// Redeploy the offered image with its latest manifest, as declared by Attention's refresh action.
    public func refreshApp(_ app: String, tag: String) async throws(HMError) -> String {
        try await start("ops/apps/" + Self.segment(app) + "/refresh", ["tag": .string(tag)])
    }

    public func operation(_ app: String, _ op: String) async throws(HMError) -> AppOperation {
        try HTTP.decode(AppOperation.self, try await callOK("GET", "ops/apps/" + Self.segment(app) + "/operations/" + Self.segment(op)))
    }

    /// Polls the operation and yields it when it changes, the last time with `finished` set, then ends.
    /// A failed poll ends the stream with that error; cancelling the consumer stops the polling.
    public nonisolated func follow(_ app: String, _ op: String,
                                   every: Duration = .seconds(2)) -> AsyncThrowingStream<AppOperation, Error> {
        AsyncThrowingStream { out in
            let task = Task {
                var last: AppOperation?
                do {
                    while !Task.isCancelled {
                        let o = try await self.operation(app, op)
                        if o != last { out.yield(o); last = o }
                        if o.isFinished { break }
                        try await Task.sleep(for: every)
                    }
                    out.finish()
                } catch {
                    out.finish(throwing: error)
                }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: internals

    /// A 202 `{op}`.
    private func start(_ path: String, _ body: [String: JSONValue]? = nil) async throws(HMError) -> String {
        struct R: Decodable {
            let op: String
            enum CodingKeys: String, CodingKey { case op }
            init(from d: Decoder) throws { op = try d.container(keyedBy: CodingKeys.self).flexID(forKey: .op) }
        }
        return try HTTP.decode(R.self, try await callOK("POST", path, body)).op
    }
}
