#if DEBUG && targetEnvironment(simulator)
import HMSDK
import MapKit
import SwiftUI

/// Run only in sign-in-probe's disposable loopback installation. The requests use
/// identical paths and different pixel widths, with Alice's last response held by the mock.
struct WarmCacheProbe: View {
    let session: Session
    let stage: String
    @State private var result = "Checking caches"

    var body: some View {
        Text(result).task {
            do {
                try await check()
                result = "Cache check passed"
            } catch { result = "Cache check failed: \(error)" }
        }
    }

    private struct Failure: Error { let line: Int }
    private func expect(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw Failure(line: line) }
    }
    private func gate(_ name: String) async throws {
        let url = session.origin.appendingPathComponent("__warm/" + name)
        let (_, response) = try await URLSession.shared.data(from: url)
        try expect((response as? HTTPURLResponse)?.statusCode == 200)
    }
    private func check() async throws {
        if stage == "paging-seed" || stage == "paging-reopen" {
            try await paging()
            return
        }
        if stage == "snapshot-storage" {
            try await storage()
            return
        }
        if stage == "section-grouping" {
            try sectionGrouping()
            return
        }
        let entry = AppEntry(app: "demo", version: "1", basePath: "/demo")
        let path = "warm.png", late = "delayed.png"
        let subject = stage == "reopen" ? "bob" : "alice"
        if stage == "seed" {
            for directory in [ListSnapshots.directory, ImageDisk.directory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data([1]).write(to: directory.appendingPathComponent("legacy"))
            }
        }
        if stage == "reopen" || stage == "offline" {
            try await session.client.login(user: subject, passphrase: subject + "-pass")
            try await gate("offline")
            await session.resume()
            try await gate("normal")
        } else {
            try await session.signIn(origin: session.origin.absoluteString, user: subject, passphrase: subject + "-pass")
        }
        let app = session.client.app(entry)
        guard let lease = WarmCache.lease(for: app) else { throw Failure(line: #line) }
        if stage == "reopen" || stage == "offline" {
            let files = FileManager.default
            let lists = try files.contentsOfDirectory(atPath: ListSnapshots.directory.path)
            let images = try files.contentsOfDirectory(atPath: ImageDisk.directory.path)
            try expect(lists.count == 2 && images.count == (subject == "alice" ? 1 : 2))
            try expect(!lists.contains("legacy") && !images.contains("legacy"))
            try expect(await lease.lists.get("rows")?.items.first?.id == subject)
            try expect(await lease.lists.index("pins")?.items.first?.id == subject)
            try expect(await ImageStore.load(app, path)?.cgImage?.width == (subject == "alice" ? 11 : 22))
            return
        }
        func seed(_ target: WarmCache, _ id: String) throws {
            target.lists.put("rows", items: [Item(id: id, values: [:])], next: "next")
            let json = #"{"items":[{"id":"\#(id)","geo":{"lat":1,"lon":2}}]}"#
            target.lists.put("pins", index: try JSONDecoder().decode(MapIndex.self, from: Data(json.utf8)))
            target.regions["camera"] = MKCoordinateRegion()
        }
        try seed(lease, subject)
        try expect(await ImageStore.load(app, path)?.cgImage?.width == 11)
        if stage == "seed" { await lease.lists.drainWrites(); return }
        let read = Task { await ImageStore.load(app, late) }
        try await gate("held")
        switch stage {
        case "logout": await session.signOut()
        case "expired": session.expired()
        case "rejected":
            try await gate("reject")
            await session.resume()
            try await gate("normal")
        default: throw Failure(line: #line)
        }
        try expect(session.state == .signedOut && WarmCache.current == nil)
        try expect(lease.regions.isEmpty && ImageStore.held(app, path) == nil)
        try await session.signIn(origin: session.origin.absoluteString, user: "bob", passphrase: "bob-pass")
        let other = session.client.app(entry)
        guard let fresh = WarmCache.lease(for: other) else { throw Failure(line: #line) }
        try expect(fresh !== lease)
        try expect(await fresh.lists.get("rows") == nil)
        try expect(await fresh.lists.index("pins") == nil)
        try expect(fresh.regions.isEmpty && ImageStore.held(other, path) == nil)
        try expect(await ImageStore.load(other, late)?.cgImage?.width == 22)
        try await gate("release")
        try expect(await read.value == nil)
        try seed(lease, "alice")
        try expect(await lease.lists.get("rows") == nil)
        try expect(await lease.lists.index("pins") == nil)
        try expect(await ImageStore.load(other, path)?.cgImage?.width == 22)
        try seed(fresh, "bob")
        await fresh.lists.drainWrites()
        try expect(ImageStore.held(other, late)?.cgImage?.width == 22)
    }

    private func paging() async throws {
        if stage == "paging-seed" {
            try await session.signIn(origin: session.origin.absoluteString, user: "alice", passphrase: "alice-pass")
        } else {
            // Resume using this installation's remembered identity. DEBUG credentials
            // otherwise live only in memory and disappear at relaunch.
            try await session.client.login(user: "alice", passphrase: "alice-pass")
            await session.resume()
        }
        let app = session.client.app(AppEntry(app: "hmfoto", version: "1", basePath: "/demo"))
        guard let lists = WarmCache.lease(for: app)?.lists else { throw Failure(line: #line) }
        let limit = ListSnapshots.kept
        let first = (0..<limit - 10).map { Item(id: String($0), values: [:]) }
        let last = (limit - 10..<limit + 40).map { Item(id: String($0), values: [:]) }
        let key = "paging-test"
        if stage == "paging-seed" {
            lists.put(key, items: first, next: "opaque-before-cap")
            lists.put(key, items: first + last, next: nil, extending: true)
            try expect(await lists.get(key)?.items.count == limit + 40)
            // Synchronize the serial disk queue before XCTest terminates this process.
            await lists.drainWrites()
            return
        }
        guard let kept = await lists.get(key) else { throw Failure(line: #line) }
        let matching = Array(first.prefix(50))
        try expect(kept.items == first && kept.next == "opaque-before-cap")
        try expect(kept.extending(matching, next: "first-cursor")?.items == first)
        try expect(kept.extending([], next: nil) == nil)
        try expect(kept.extending(Array(matching.prefix(4)), next: nil) == nil)
        try expect(kept.extending(last, next: "first-cursor") == nil)
        let legacy = ListSnapshot(items: Array((first + last).prefix(limit)), next: nil, at: Date())
        try expect(legacy.extending(matching, next: "first-cursor") == nil)
        try expect(Set((kept.items + last).map(\.id)).count == limit + 40)
    }


    private func storage() async throws {
        let namespace = UUID().uuidString
        let key = "ordered"
        let old = Item(id: "old", values: [:])
        let newest = Item(id: "new", values: [:])
        let seed = ListSnapshots(namespace: namespace)
        seed.put(key, items: [old], next: "old-cursor")
        await seed.drainWrites()

        let store = ListSnapshots(namespace: namespace)
        let release = ListSnapshots.holdDiskForProbe()
        let read = Task { await store.get(key) }
        for _ in 0..<100 where store.probeDiskReads == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let didRead = store.probeDiskReads == 1
        store.put(key, items: [old], next: "middle-cursor")
        store.put(key, items: [newest], next: "new-cursor")
        release()
        try expect(didRead)
        try expect(await read.value?.items == [newest])
        for i in 0..<120 {
            store.put("search-\(i)", items: [Item(id: "query-\(i)", values: [:])], next: nil)
        }
        try expect(store.cachedEntryCount <= 24)
        await store.drainWrites()
        let count = try FileManager.default.contentsOfDirectory(atPath: ListSnapshots.directory.path).count
        try expect(count <= 96)

        // Use a separate key so eviction of old searches is independent of the order test.
        store.put(key, items: [old], next: "middle-cursor")
        store.put(key, items: [newest], next: "new-cursor")
        await store.drainWrites()
        let reopened = ListSnapshots(namespace: namespace)
        try expect(await reopened.get(key)?.next == "new-cursor")
    }


    private func sectionGrouping() throws {
        func row(_ id: String, _ date: String?) -> Item {
            Item(id: id, values: date.map { ["taken": .string($0)] } ?? [:])
        }
        let a = "2026-03-01", b = "2026-03-02"
        let items = [row("0", a), row("1", b), row("2", a), row("3", a), row("4", nil)]
        let sections = GallerySections()
        let first = sections.sections(items, key: "taken", by: .day)
        try expect(first.map(\.id) == [a, b, a + "#1", "undated"])
        try expect(first.map(\.rows) == [[0], [1], [2, 3], [4]])
        var edited = items
        edited[1] = row("1", a)
        try expect(sections.sections(edited, key: "taken", by: .day).map(\.rows) == [[0, 1, 2, 3], [4]])
        try expect(sections.sections(items, key: "taken", by: .month).map(\.rows) == [[0, 1, 2, 3], [4]])
        try expect(sections.sections(items, key: "other", by: .day).map(\.id) == ["undated"])
        try expect(sections.sections(items, key: "taken", by: .none).map(\.rows) == [[0, 1, 2, 3, 4]])
        let archive = (0..<2000).map { index in
            row(String(index), String(format: "%04d-01-01", 1000 + index))
        }
        let timer = ContinuousClock.now
        try expect(sections.sections(archive, key: "taken", by: .day).count == 2000)
        print("HM_SECTION_GROUPING 2000 distinct dates: \(timer.duration(to: .now))")
    }

}
#endif
