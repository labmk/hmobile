import Foundation
import Testing
@testable import HMSDK

private final class NoCarriedNetwork: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var requests = 0
    static var count: Int { lock.withLock { requests } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.withLock { Self.requests += 1 }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct CarriedReaderTests {
    private static func seed() async throws -> (MockHMC, URL, AppClient, AppContract.Sync, ViewsDocument) {
        let mock = try await MockHMC.start(testControl: true)
        let (_, app, sync) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root()
        let contract = try await app.get(".well-known/hm-app.json")
        let parsed = try AppContract.parse(contract, fetchedFrom: app.base)
        let data = try await app.get(#require(parsed.views))
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        _ = try await store.synchronize(using: app, declaration: sync, metadata: CarriedMetadata(contract: contract, views: data), pageSize: 2)
        return (mock, root, app, sync, try JSONDecoder().decode(ViewsDocument.self, from: data))
    }
    private static func offline(_ mock: MockHMC, root: URL) throws -> (AppClient, CarriedReader) {
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let reader = try CarriedReader(store: store, canSend: { false })
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [NoCarriedNetwork.self]
        let app = AppClient(base: mock.origin.appendingPathComponent("demo/"), auth: StaticToken("invented-offline"), session: URLSession(configuration: configuration)).carrying(reader)
        return (app, reader)
    }
    private actor RevisionReply {
        struct Call: Sendable { let id: String; let rev: Int?; let form: [String: JSONValue] }
        var calls: [Call] = []
        let current: Item
        let loseAnswer: Bool
        init(current: Item, loseAnswer: Bool) { self.current = current; self.loseAnswer = loseAnswer }
        func send(_ op: CarriedOperation, rev: Int?, form: [String: JSONValue]) throws(HMError) -> SyncWrite {
            calls.append(Call(id: op.id, rev: rev, form: form))
            if calls.count == 1 {
                return SyncWrite(status: 412, rev: 20, uri: nil, item: nil, current: current, tombstone: nil, message: "Invented unrelated revision")
            }
            if loseAnswer && calls.count == 2 { throw .transport("Invented accepted replacement answer lost") }
            return SyncWrite(status: 200, rev: 21, uri: "hm://demo/note/1", item: Item(id: "1", values: form), current: nil, tombstone: nil, message: nil)
        }
        func values() -> [Call] { calls }
    }
    @Test func anotherAppsNewsLeavesAListAlone() {
        var revisions = CarriedRevisions()
        revisions.moved("hmfoto")
        let before = revisions["hmfoto"]
        for _ in 0..<70 { revisions.moved("hmnews") }
        #expect(revisions["hmfoto"] == before)
        #expect(revisions["hmnews"] == 70)
        revisions.moved("hmfoto")
        #expect(revisions["hmfoto"] == before + 1)
    }
    @Test func wholeListEqualsItsPages() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        for entity in views.entities {
            guard let whole = try await reader.whole(entity) else { continue }
            var paged: [Item] = [], next: String?
            repeat {
                let page = try await app.items(entity, after: next, limit: 2)
                paged += page.items; next = page.next
            } while next != nil
            #expect(whole.items == paged)
            #expect(whole.next == nil)
        }
    }
    /// hmobile#455: 25,903 photos took 519 pages, each sorting the full copy again.
    @Test func everyPinOfALargeCopyComesInOneRead() async throws {
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let identity = CarriedIdentity(origin: URL(string: "https://invented.example")!, account: "alice", app: "hmfoto")
        let views = try JSONDecoder().decode(ViewsDocument.self, from: Data(#"""
            {"schema":"hm-views/1","entities":[{"kind":"photo","title":{"en":"Photos"},"list":{"path":"p","page":"cursor","filters":[{"key":"favorite"}]},
             "detail":{"path":"p/{id}"},"layouts":["gallery","map"],"fields":[{"key":"caption","type":"text","role":"title","label":{"en":"C"}},
             {"key":"taken","type":"date","role":"date","label":{"en":"T"}},{"key":"favorite","type":"bool","label":{"en":"F"}},{"key":"at","type":"geo","role":"geo","label":{"en":"A"}}]}]}
            """#.utf8))
        let photo = try #require(views.entity("photo"))
        let changes = (1...25_000).map { n -> [String: Any] in
            var item: [String: Any] = ["id": "p\(n)", "caption": "Pattern \(n)", "favorite": n % 100 == 0,
                                       "taken": String(format: "%d-%02d-%02d", 2000 + n / 1000, n % 12 + 1, n % 28 + 1)]
            if n <= 18_000 { item["at"] = ["lat": Double(n % 150) / 10, "lon": Double(n / 150) / 10] }
            return ["uri": "hm://hmfoto/photo/p\(n)", "rev": n, "item": item, "resources": [Any]()]
        }
        let parsed = try JSONDecoder().decode([SyncChange].self, from: JSONSerialization.data(withJSONObject: changes))
        let snapshot = CarriedSnapshot(identity: identity, declaration: AppContract.Sync(url: "api/sync", kinds: ["photo"]), metadata: nil, asOf: 25_000,
                                       scope: "invented", completedAt: Date(), items: Dictionary(uniqueKeysWithValues: parsed.map { ($0.uri, $0) }))
        let empty = try CarriedStore(root: root, identity: identity)
        try CarriedDisk(directory: empty.directory).write(snapshot, "snapshot.json")
        let reader = try CarriedReader(store: try CarriedStore(root: root, identity: identity), canSend: { false })
        _ = try await reader.metadata()
        let clock = ContinuousClock(), start = clock.now
        let pins = try #require(try await reader.whole(photo, placed: true))
        print("25,000 carried photos: \(pins.items.count) pins in one read, \(clock.now - start)")
        #expect(pins.items.count == 18_000)
        #expect(pins.next == nil)
        #expect(pins.items.allSatisfy { Geo($0["at"]) != nil })
        #expect(zip(pins.items, pins.items.dropFirst()).allSatisfy { ($0["taken"]?.string ?? "") >= ($1["taken"]?.string ?? "") })
        #expect(try await reader.whole(photo, filters: ["favorite": "true"], placed: true)?.items.count == 180)
        #expect(try await reader.whole(photo)?.items.count == 25_000)
    }
    /// A date field names the day only. Photos of one day keep the order they were taken in, the
    /// same on every page: the server's order, capture time and then id.
    @Test func photosOfOneDayAreOrderedByCaptureTime() async throws {
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let identity = CarriedIdentity(origin: URL(string: "https://invented.example")!, account: "alice", app: "hmfoto")
        let views = try JSONDecoder().decode(ViewsDocument.self, from: Data(#"""
            {"schema":"hm-views/1","entities":[{"kind":"photo","title":{"en":"Photos"},"list":{"path":"p","page":"cursor","order":true},
             "detail":{"path":"p/{id}"},"layouts":["gallery"],"fields":[{"key":"caption","type":"text","role":"title","label":{"en":"C"}},
             {"key":"taken","type":"date","role":"date","label":{"en":"T"}}]}]}
            """#.utf8))
        let photo = try #require(views.entity("photo"))
        // Uploaded newest first, so the ids run against the clock. The last three share a second,
        // two have no capture time, one was moved to this day and still names its old time.
        func change(_ id: Int, _ at: String?) -> [String: Any] {
            ["uri": "hm://hmfoto/photo/\(id)", "rev": id, "item": ["id": "\(id)", "caption": "Pattern \(id % 7)", "taken": "2026-12-24"],
             "resources": [["path": "t/\(id)", "sha256": String(repeating: "a", count: 64), "bytes": 1, "mime": "image/png",
                            "optional": true, "class": "thumbnails", "at": at ?? NSNull()] as [String: Any]]]
        }
        let timed = (0..<200).map { change(1_100 - $0, String(format: "2026-12-24T%02d:%02d:00Z", 8 + $0 / 60, $0 % 60)) }
        let tied = [98, 99, 100].map { change($0, "2026-12-24T07:00:00Z") }
        let untimed = [change(9, nil), change(10, nil), change(11, "2020-01-01T23:00:00Z")]
        let parsed = try JSONDecoder().decode([SyncChange].self, from: JSONSerialization.data(withJSONObject: timed + tied + untimed))
        let snapshot = CarriedSnapshot(identity: identity, declaration: AppContract.Sync(url: "api/sync", kinds: ["photo"]), metadata: nil, asOf: 1_100,
                                       scope: "invented", completedAt: Date(), items: Dictionary(uniqueKeysWithValues: parsed.map { ($0.uri, $0) }))
        let empty = try CarriedStore(root: root, identity: identity)
        try CarriedDisk(directory: empty.directory).write(snapshot, "snapshot.json")
        let reader = try CarriedReader(store: try CarriedStore(root: root, identity: identity), canSend: { false })
        let newest = (901...1_100).map(String.init) + ["100", "99", "98", "11", "10", "9"]
        for (order, expected) in [(ListDateOrder.newest, newest), (.oldest, newest.reversed())] {
            var paged: [String] = [], next: String?
            repeat {
                let page = try #require(try await reader.items(photo, after: next, q: nil, until: nil, filters: [:], limit: 50, order: order))
                paged += page.items.map(\.id); next = page.next
            } while next != nil
            #expect(paged == expected)
        }
    }
    @Test func coldDateDirectionHasItsOwnCursorAndDoesNotReadNetwork() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let photo = try #require(views.entity("photo")), before = NoCarriedNetwork.count
        let newest = try await app.items(photo, limit: 2)
        #expect(newest.items.map(\.id) == ["p5", "p4"])
        let oldest = try await app.items(photo, limit: 2, order: .oldest)
        #expect(oldest.items.map(\.id) == ["p1", "p2"])
        let second = try await app.items(photo, after: oldest.next, limit: 2, order: .oldest)
        #expect(second.items.map(\.id) == ["p3", "p4"])
        do {
            _ = try await app.items(photo, after: newest.next, order: .oldest)
            Issue.record("A newest cursor must not address an oldest page")
        } catch {}
        #expect(try await app.items(photo, until: "2026-03", order: .oldest).items.map(\.id) == ["p3", "p2", "p1"])
        #expect(NoCarriedNetwork.count == before)
        await reader.lock()
        let (cold, _) = try Self.offline(mock, root: root)
        #expect(try await cold.items(photo, after: oldest.next, limit: 2, order: .oldest).items.map(\.id) == ["p3", "p4"])
        #expect(NoCarriedNetwork.count == before)
    }
    @Test func unchangedEditFieldsRebaseOnceWithNewUUIDAndColdLostAnswerReplay() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        let original = try await app.item(note, "1")
        _ = try await app.perform(edit, "1", ["label": .string("Invented pending label")])
        let first = try #require(try await reader.outbox.operations().first)
        var otherValues = original.values; otherValues["unrelated"] = .string("Invented relationship change")
        let replies = RevisionReply(current: Item(id: "1", values: otherValues), loseAnswer: true)
        let now = Date()
        try await reader.outbox.drain(now: now) { _, op, _, rev, form throws(HMError) in try await replies.send(op, rev: rev, form: form) }
        let after = try await reader.outbox.operations()
        #expect(after.count == 1)
        let retry = try #require(after.first)
        #expect(retry.state == .retry && retry.uncertain && retry.baseRev == 20)
        #expect(retry.id != first.id && retry.form == first.form)
        await reader.lock()
        let (_, cold) = try Self.offline(mock, root: root)
        try await cold.outbox.resetBackoff()
        try await cold.outbox.drain(now: now) { _, op, _, rev, form throws(HMError) in try await replies.send(op, rev: rev, form: form) }
        let calls = await replies.values()
        #expect(calls.count == 3 && calls[0].id != calls[1].id && calls[1].id == calls[2].id)
        #expect(calls[1].rev == 20 && calls[2].rev == 20 && calls.allSatisfy { $0.form == first.form })
        #expect(try await cold.outbox.operations().last?.state == .sent)
    }
    @Test func legacyConflictRebasesAfterColdOpen() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        let original = try await app.item(note, "1")
        _ = try await app.perform(edit, "1", ["label": .string("Invented pending label")])
        let first = try #require(try await reader.outbox.operations().first)
        let file = reader.store.directory.appendingPathComponent("outbox.json")
        var ledger = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var operations = try #require(ledger["operations"] as? [[String: Any]])
        operations[0]["state"] = "conflict"
        operations[0]["answer"] = ["status": 412, "rev": 20,
                                    "current": ["id": "1", "label": "Earlier remote edit"]]
        operations[0]["wire"] = ["target": "1", "rev": first.baseRev ?? 0,
                                  "form": ["label": "Invented pending label"]]
        ledger["operations"] = operations
        try JSONSerialization.data(withJSONObject: ledger).write(to: file)
        let cold = try CarriedOutbox(store: reader.store)
        try await cold.drain(now: Date()) { _, operation, _, rev, form throws(HMError) in
            #expect(operation.id != first.id && rev == 20 && form == first.form)
            return SyncWrite(status: 200, rev: 21, uri: "hm://demo/note/1", item: original,
                             current: nil, tombstone: nil, message: nil)
        }
        #expect(try await cold.operations().first?.state == .sent)
    }

    private actor SequencedRevisionReply {
        var calls = 0
        func send(_ op: CarriedOperation, rev: Int?) -> SyncWrite {
            calls += 1
            if calls == 2 {
                return SyncWrite(status: 412, rev: 20, uri: nil, item: nil, current: Item(id: "1", values: ["label": .string("Invented first draft")]), tombstone: nil, message: "Invented unrelated change after own edit")
            }
            return SyncWrite(status: 200, rev: calls == 1 ? 10 : 21, uri: "hm://demo/note/1", item: nil, current: nil, tombstone: nil, message: nil)
        }
        func count() -> Int { calls }
    }
    @Test func laterEditComparesItsPrecedingPendingValueRatherThanTheOldSnapshot() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        _ = try await app.perform(edit, "1", ["label": .string("Invented first draft")])
        _ = try await app.perform(edit, "1", ["label": .string("Invented second draft")])
        let replies = SequencedRevisionReply()
        try await reader.outbox.drain(now: Date()) { _, op, _, rev, _ throws(HMError) in await replies.send(op, rev: rev) }
        #expect(await replies.count() == 3)
        let operations = try await reader.outbox.operations()
        #expect(operations.map(\.state) == [.sent, .sent])
        #expect(operations.last?.form == ["label": .string("Invented second draft")] && operations.last?.baseRev == 20)
    }
    @Test func repeatedUnrelatedRevisionChurnStopsWithTheDraftRetained() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        let original = try await app.item(note, "1")
        _ = try await app.perform(edit, "1", ["label": .string("Invented pending label")])
        let originalRev = try #require(try await reader.outbox.operations().first?.baseRev)
        try await reader.outbox.drain(now: Date()) { _, _, _, rev, _ throws(HMError) in
            SyncWrite(status: 412, rev: (rev ?? 0) + 1, uri: nil, item: nil, current: original, tombstone: nil, message: "Invented continuing revision churn")
        }
        let held = try await reader.outbox.operations()
        #expect(held.count == 1 && held.first?.baseRev == originalRev + 3)
        #expect(held.first?.state == .failed && held.first?.form["label"] == .string("Invented pending label"))
    }

    @Test func publicNativeReadsColdOpenUnvisitedItemsSearchAndFilesWithNoHTTP() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let before = NoCarriedNetwork.count
        let contract = try await app.contract()
        #expect(try await app.views(at: #require(contract.views)) == views)
        let photo = try #require(views.entity("photo"))
        let first = try await app.items(photo, limit: 2)
        #expect(first.items.count == 2 && first.next != nil)
        let second = try await app.items(photo, after: first.next, limit: 2)
        let third = try await app.items(photo, after: second.next, limit: 2)
        #expect(Set((first.items + second.items + third.items).map(\.id)).count == 5)
        for item in second.items + third.items { #expect(try await app.item(photo, item.id) == item) }
        let title = try #require(photo.field(.title))
        let query = try #require(first.items.first?[title.key]?.string)
        #expect(try await app.items(photo, q: query).items.contains(first.items[0]))
        let snapshot = try #require(try await reader.store.current())
        for resource in snapshot.items.values.flatMap({ $0.resources ?? [] }).filter({ !$0.optional }) {
            #expect(try await app.data(resource.path).count == resource.bytes)
            #expect(try await app.get(resource.path).count == resource.bytes)
        }
        #expect(NoCarriedNetwork.count == before)
        await reader.lock()
        do { _ = try await app.items(photo); Issue.record("A signed-out reader must refuse") } catch {}
        #expect(NoCarriedNetwork.count == before)
    }
    @Test func undeclaredChoiceMembershipFallsBackWithoutInventingAnEmptyCopy() async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note"))
        let missingMembership = try JSONDecoder().decode(ViewEntity.self, from: JSONSerialization.data(withJSONObject: [
            "kind": note.kind, "title": ["en": "Notes"],
            "list": ["path": note.list.path, "filters": [["key": "tree", "path": "api/trees", "of": "tree"]]],
            "detail": ["path": note.detail.path],
            "fields": [["key": "label", "type": "text", "role": "title"]], "layouts": ["list"]
        ]))
        let before = NoCarriedNetwork.count
        #expect(try await reader.items(missingMembership, after: nil, q: nil, until: nil, filters: ["tree": "invented-tree"], limit: 50) == nil)
        #expect(NoCarriedNetwork.count == before)
        do {
            _ = try await app.items(missingMembership, filters: ["tree": "invented-tree"])
            Issue.record("An unsupported offline filter must not fabricate an empty result")
        } catch let error as HMError {
            guard case .transport = error else { throw error }
        }
        #expect(NoCarriedNetwork.count == before + 1)
        let (cold, _) = try Self.offline(mock, root: root)
        #expect(!(try await cold.items(missingMembership)).items.isEmpty)
        #expect(NoCarriedNetwork.count == before + 1)
    }

    @Test func queuedEditSurvivesColdRestartAndConvergesThroughPublicSDK() async throws {
        let (mock, root, remote, sync, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (offline, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note"))
        let edit = try #require(note.actions.first { $0.id == "edit" })
        let before = NoCarriedNetwork.count
        let saved = try #require(try await offline.perform(edit, "1", ["label": .string("Invented durable draft")]))
        #expect(saved["label"] == .string("Invented durable draft"))
        #expect(saved["_hm_pending"] == .string("queued"))
        #expect(try await remote.item(note, "1")["label"] != saved["label"])
        let (cold, coldReader) = try Self.offline(mock, root: root)
        #expect(try await cold.item(note, "1") == saved)
        #expect(NoCarriedNetwork.count == before)
        try await coldReader.outbox.drain(using: remote)
        _ = try await coldReader.store.synchronize(using: remote, declaration: sync)
        let confirmed = try await cold.item(note, "1")
        #expect(confirmed["label"] == saved["label"] && confirmed["_hm_pending"] == nil)
        #expect(try await coldReader.outbox.operations().count == 1)
        #expect(try await coldReader.outbox.operations()[0].state == .sent)
        await reader.lock()
    }
    @Test func launcherIsolationRefusalAndRecoveryPersistAcrossRestart() async throws {
        let mock = try await MockHMC.start(testControl: true)
        let (hmc, _, _) = try await CarriedStoreTests.login(mock)
        let root = try CarriedStoreTests.root(); defer { try? FileManager.default.removeItem(at: root) }
        let home = try await hmc.home()
        let launcher = try CarriedLauncher(root: root, origin: mock.origin, account: "alice")
        try await launcher.save(home)
        let cold = try CarriedLauncher(root: root, origin: mock.origin, account: "alice")
        #expect(try await cold.read() == home)
        let other = try CarriedLauncher(root: root, origin: mock.origin, account: "bob")
        #expect(try await other.read() == nil)
        let differentOrigin = try CarriedLauncher(root: root, origin: URL(string: "http://other.invalid")!, account: "alice")
        #expect(try await differentOrigin.read() == nil)
        try await cold.refuse()
        let refused = try CarriedLauncher(root: root, origin: mock.origin, account: "alice")
        do { _ = try await refused.read(); Issue.record("Refusal must persist") } catch CarriedError.unavailable {} catch { throw error }
        try await refused.save(home)
        #expect(try await refused.read() == home)
        await refused.lock()
        do { _ = try await refused.read(); Issue.record("Signout must lock") } catch CarriedError.locked {} catch { throw error }
    }
    @Test func confirmedOnlineEditRebasesTheLatestDraftAndReadsItBeforePull() async throws {
        let (mock, root, remote, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let reader = try CarriedReader(store: store)
        let client = remote.carrying(reader)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        _ = try await remote.perform(edit, "1", ["label": .string("Invented concurrent edit"), "shared": .bool(true)])
        let direct = try await client.perform(edit, "1", ["label": .string("Invented latest edit")])
        #expect(direct?["label"] == .string("Invented latest edit") && direct?["_hm_pending"] == nil)
        #expect(direct?["shared"] == .bool(true))
        #expect(try await remote.item(note, "1")["label"] == .string("Invented latest edit"))
        #expect(try await client.item(note, "1")["label"] == .string("Invented latest edit"))
        let operations = try await reader.outbox.operations()
        #expect(operations.count == 1 && operations.first?.state == .sent)
    }

    @Test func refusedDirectEditDoesNotChangeTheCarriedRecord() async throws {
        let (mock, root, remote, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try CarriedStore(root: root, identity: CarriedStoreTests.identity(mock))
        let reader = try CarriedReader(store: store)
        let client = remote.carrying(reader)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        let original = try await client.item(note, "1")
        do {
            _ = try await client.perform(edit, "1", ["label": .number(42)])
            Issue.record("The server accepted the invalid field value")
        } catch {
            if case .http(400, _) = error {} else { Issue.record("Unexpected refusal: \(error)") }
        }
        #expect(try await reader.outbox.operations().allSatisfy { $0.state == .discarded })
        #expect(try await client.item(note, "1") == original)
    }

    @Test func publicCreateEditDeleteKeepsLocalIdentityAndRejectsStaleDraftPaging() async throws {
        let (mock, root, remote, sync, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (offline, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), create = try #require(note.actions.first { $0.id == "new" })
        let edit = try #require(note.actions.first { $0.id == "edit" }), delete = try #require(note.actions.first { $0.isDelete })
        let local = try #require(try await offline.create(create, ["label": .string("Invented local create")]))
        #expect(local.id.hasPrefix("local:"))
        let page = try await offline.items(note, limit: 1)
        #expect(page.next != nil)
        _ = try await offline.perform(edit, local.id, ["label": .string("Invented edited create")])
        do { _ = try await offline.items(note, after: page.next, limit: 1); Issue.record("A changed draft invalidates its paging cursor") } catch {}
        let (cold, coldReader) = try Self.offline(mock, root: root)
        #expect(try await cold.item(note, local.id)["label"] == .string("Invented edited create"))
        try await coldReader.outbox.drain(using: remote)
        _ = try await coldReader.store.synchronize(using: remote, declaration: sync)
        let resolved = try await cold.item(note, local.id)
        #expect(!resolved.id.hasPrefix("local:") && resolved["label"] == .string("Invented edited create"))
        _ = try await cold.perform(delete, resolved.id)
        #expect(try await cold.items(note).items.allSatisfy { $0.id != resolved.id })
        try await coldReader.outbox.drain(using: remote)
        _ = try await coldReader.store.synchronize(using: remote, declaration: sync)
        #expect(try await cold.items(note).items.allSatisfy { $0.id != resolved.id })
        #expect(try await coldReader.outbox.operations().allSatisfy { $0.state == .sent })
        await reader.lock()
    }
    @Test func deletedItemConflictKeepsDraftWithoutResurrectingTheRecord() async throws {
        let (mock, root, remote, sync, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (offline, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        let delete = try #require(note.actions.first { $0.isDelete })
        _ = try await offline.perform(edit, "1", ["label": .string("Retained after deletion")])
        _ = try await remote.perform(delete, "1")
        try await reader.outbox.drain(using: remote)
        _ = try await reader.store.synchronize(using: remote, declaration: sync)
        #expect(try await offline.items(note).items.allSatisfy { $0.id != "1" })
        let operation = try #require(try await reader.outbox.operations().first)
        #expect(operation.state == .failed && operation.answer?.status == 410)
        #expect(operation.form["label"] == .string("Retained after deletion"))
        let create = try #require(note.actions.first { $0.id == "new" })
        let replacement = try await reader.outbox.replaceDraft(operation.id, action: create, form: operation.form)
        #expect(replacement.id != operation.id && replacement.localID?.hasPrefix("local:") == true)
        try await reader.outbox.drain(using: remote)
        _ = try await reader.store.synchronize(using: remote, declaration: sync)
        let items = try await offline.items(note).items
        #expect(items.allSatisfy { $0.id != "1" })
        #expect(items.contains { $0["label"] == .string("Retained after deletion") })
    }
    @Test(arguments: ["1", "foreign-parent"]) func acceptedRelatedCommandDoesNotProjectItsResponseIntoTheTargetKind(responseID: String) async throws {
        let (mock, root, _, _, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (app, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note"))
        let original = try await app.item(note, "1")
        let action = try JSONDecoder().decode(ViewAction.self, from: Data(#"{"id":"remedy","label":{"en":"Remedy"},"method":"POST","path":"api/notes/{id}/remedy","form":[]}"#.utf8))
        try await reader.outbox.enqueue(kind: "note", action: action, target: "1")
        let response = Item(id: responseID, values: ["label": .string("This is a different entity")])
        try await reader.outbox.drain(now: Date()) { _, _, _, _, _ throws(HMError) in
            SyncWrite(status: 200, rev: 1_000_000, uri: "hm://demo/trip/" + responseID, item: response, current: nil, tombstone: nil, message: nil)
        }
        #expect(try await reader.outbox.operations().first?.state == .sent)
        let item = try await app.item(note, "1")
        #expect(item["label"] == original["label"])
        #expect(try await app.items(note).items.allSatisfy { $0["label"] != response["label"] })
        let (cold, _) = try Self.offline(mock, root: root)
        #expect(try await cold.item(note, "1")["label"] == original["label"])
    }

    @Test func failedDraftCorrectionRetainsEveryIntendedFieldWithANewOperation() async throws {
        let (mock, root, remote, sync, views) = try await Self.seed()
        defer { try? FileManager.default.removeItem(at: root) }
        let (offline, reader) = try Self.offline(mock, root: root)
        let note = try #require(views.entity("note")), edit = try #require(note.actions.first { $0.id == "edit" })
        _ = try await offline.perform(edit, "1", ["label": .string(""), "shared": .bool(true)])
        try await reader.outbox.drain(using: remote)
        let refused = try #require(try await reader.outbox.operations().first)
        #expect(refused.state == .failed)
        var corrected = refused.form; corrected["label"] = .string("Corrected invented draft")
        let replacement = try await reader.outbox.replaceDraft(refused.id, action: edit, form: corrected)
        #expect(replacement.id != refused.id && replacement.form["shared"] == .bool(true))
        try await reader.outbox.drain(using: remote)
        _ = try await reader.store.synchronize(using: remote, declaration: sync)
        let confirmed = try await offline.item(note, "1")
        #expect(confirmed["label"] == .string("Corrected invented draft") && confirmed["shared"] == .bool(true))
    }
}
