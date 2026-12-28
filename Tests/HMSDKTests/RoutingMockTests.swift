import Foundation
import Testing
@testable import HMSDK

/// The routing client API (spec §4, contract 1.9) against the pinned `mock-hmc`: the same calls
/// RoutingTests checks against canned answers, here against the reference behaviour. The mock's
/// only target is the demo app (text/plain and image/*), so "auto" sends there and a PDF has none.
@Suite(.serialized) struct RoutingAgainstMockHMC {
    static func file(_ text: String, ext: String = "txt") throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("hm-route-\(UUID().uuidString).\(ext)")
        try Data(text.utf8).write(to: u)
        return u
    }

    static func signedIn(_ m: MockHMC, _ user: String = "alice") async throws -> HMCClient {
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        try await c.login(user: user, passphrase: "\(user)-pass")
        return c
    }

    /// Spool, read the choice HMC offers, send to it, list, undo; a second undo is 409.
    @Test func spoolSendReceiptsUndo() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.signedIn(m)
        let token = "spool-\(UUID().uuidString.prefix(8))"
        let s = try await c.ingest(file: try Self.file(token), filename: "a.txt", mime: "text/plain")
        #expect(s.preselected.isEmpty && s.targets.map(\.app) == ["demo"])

        let sent = try await c.send(spool: s.spool, targets: .apps([IngestTarget(app: "demo")]))
        #expect(sent.count == 1 && sent[0].result == .delivered && sent[0].via == "upload")
        #expect(sent[0].sha256 == s.sha256 && sent[0].uri?.hasPrefix("hm://demo/note/") == true)
        await #expect(throws: HMError.http(404, "no such upload")) {
            try await c.send(spool: s.spool, targets: .auto)
        }

        let listed = try await c.receipts()
        #expect(listed.first == sent[0])
        #expect(try await c.receipts(app: "demo", via: "upload").contains(sent[0]))
        #expect(try await c.receipts(via: "bot").isEmpty)

        #expect(try await c.undo(receipt: sent[0].id) == "undone")
        #expect(try await c.receipts().first?.result == .undone)
        await #expect(throws: HMError.http(409, "nothing to undo (undone)")) { try await c.undo(receipt: sent[0].id) }
    }

    /// One request with "auto": HMC picks the target, the client names none. Same bytes again
    /// come back `duplicate`, carrying the existing item's uri.
    @Test func autoAndDuplicate() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.signedIn(m)
        let f = try Self.file("auto-\(UUID().uuidString)")
        let first = try await c.ingest(file: f, filename: "n.txt", mime: "text/plain", targets: .auto)
        #expect(first.count == 1 && first[0].app == "demo" && first[0].result == .delivered)
        let again = try await c.ingest(file: f, filename: "n.txt", mime: "text/plain", targets: .auto)
        #expect(again[0].result == .duplicate && again[0].uri == first[0].uri)
        await #expect(throws: HMError.http(409, "nothing to undo (duplicate)")) { try await c.undo(receipt: again[0].id) }
    }

    /// No app takes a PDF in the mock: "auto" is a 400, never a silent drop.
    @Test func autoWithNoTakerIs400() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.signedIn(m)
        await #expect(throws: HMError.http(400, "no app takes application/pdf")) {
            try await c.ingest(file: try Self.file("%PDF-1.4", ext: "pdf"), filename: "x.pdf", mime: "application/pdf", targets: .auto)
        }
    }

    /// A discarded spool is gone; another person's spool and receipts are a 404, not a 403.
    @Test func discardAndOwnership() async throws {
        let m = try await MockHMC.start()
        let alice = try await Self.signedIn(m)
        let bob = try await Self.signedIn(m, "bob")
        let s = try await alice.ingest(file: try Self.file("mine"), filename: "m.txt", mime: "text/plain")
        await #expect(throws: HMError.http(404, "no such upload")) { try await bob.send(spool: s.spool, targets: .auto) }
        try await alice.discard(spool: s.spool)
        await #expect(throws: HMError.http(404, "no such upload")) { try await alice.send(spool: s.spool, targets: .auto) }

        let r = try await alice.ingest(file: try Self.file("alice-\(UUID().uuidString)"), filename: "a.txt", mime: "text/plain", targets: .auto)
        #expect(try await bob.receipts().contains { $0.id == r[0].id } == false)
        await #expect(throws: HMError.http(404, "no such receipt")) { try await bob.undo(receipt: r[0].id) }
    }

    /// Search finds what was just uploaded, grouped by app; resolve gives the web view's url.
    @Test func searchThenResolve() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.signedIn(m)
        let token = "zq\(UUID().uuidString.prefix(8).lowercased())"
        let r = try await c.ingest(file: try Self.file("note \(token)"), filename: "s.txt", mime: "text/plain", targets: .auto)

        let a = try await c.search(token)
        #expect(a.q == token && a.apps.map(\.app) == ["demo"] && a.apps[0].answered && !a.apps[0].partial)
        #expect(a.apps[0].rows.map(\.from.uri) == [r[0].uri!])
        await #expect(throws: HMError.http(400, "empty q")) { try await c.search(" ") }

        let res = try await c.resolve(uri: r[0].uri!)
        #expect(res.app == "demo" && res.url.hasPrefix("/demo/notes/") && res.label == "note \(token)")
    }

    /// The background path: the prepared request and body file, uploaded the way a background
    /// URLSession task would (from the file), read back by `ingestAnswer`.
    @Test func backgroundIngestFromFile() async throws {
        let m = try await MockHMC.start()
        let c = try await Self.signedIn(m)
        let (req, body) = try await c.backgroundIngest(file: try Self.file("bg-\(UUID().uuidString)"), filename: "bg.txt", mime: "text/plain")
        let (data, resp) = try await HTTP.nativeSession().upload(for: req, fromFile: body)
        let got = try HMCClient.ingestAnswer(status: (resp as! HTTPURLResponse).statusCode, body: data)
        #expect(got.count == 1 && got[0].result == .delivered && got[0].filename == "bg.txt")
    }

    @Test func routingNeedsSignIn() async throws {
        let m = try await MockHMC.start()
        let c = HMCClient(origin: m.origin, store: MemoryCredentialStore())
        await #expect(throws: HMError.unauthenticated("not signed in")) { try await c.receipts() }
    }
}
