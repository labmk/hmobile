import Foundation
import Testing
@testable import HMSDK

/// hmobile#210: invented origins on one host never share a queue; a legacy host-only queue is
/// adopted only by the HMC the device was last signed in to.
@Suite struct QueueOwnerTests {
    let root: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("queue-owner-" + UUID().uuidString).appendingPathComponent("Uploads")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func url(_ s: String) -> URL { URL(string: s)! }
    func put(_ name: String, in dir: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent(name))
    }
    func read(_ name: String, in dir: URL) -> String? { try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8) }

    @Test func namesCarrySchemeAndPortButKeepTheLiveName() {
        #expect(QueueOwner.name(url("https://hmc.example.test")) == "hmc.example.test")
        #expect(QueueOwner.name(url("https://HMC.example.test:443/")) == "hmc.example.test")
        #expect(QueueOwner.name(url("https://hmc.example.test:8443")) == "https-hmc.example.test-8443")
        #expect(QueueOwner.name(url("http://127.0.0.1:8790")) == "http-127.0.0.1-8790")
        #expect(QueueOwner.name(url("http://127.0.0.1")) == "http-127.0.0.1")
        #expect(QueueOwner.canonical(url("HTTP://127.0.0.1:80/")) == "http://127.0.0.1")
        #expect(QueueOwner.canonical(url("http://127.0.0.1:8790")) == "http://127.0.0.1:8790")
    }

    @Test func sameHostDifferentPortSchemeOrUserNeverShare() throws {
        let origins = ["http://127.0.0.1:8790", "http://127.0.0.1:8791", "https://127.0.0.1"].map(url)
        var seen = Set<String>()
        for origin in origins {
            for user in ["alice", "bob"] {
                let dir = try QueueOwner.claim(root: root, origin: origin, user: user, lastOrigin: nil)
                #expect(seen.insert(dir.path).inserted)
                try put("ledger.json", in: dir, QueueOwner.canonical(origin) + "/" + user)
                #expect(QueueOwner.stamp(dir) == QueueOwner.canonical(origin))
            }
        }
        // Cold restart: each claim returns the same directory with its own ledger.
        for origin in origins {
            for user in ["alice", "bob"] {
                let dir = try QueueOwner.claim(root: root, origin: origin, user: user, lastOrigin: origins[1])
                #expect(read("ledger.json", in: dir) == QueueOwner.canonical(origin) + "/" + user)
            }
        }
    }

    @Test func liveQueueIsAdoptedInPlaceWithItsFiles() throws {
        let live = url("https://hmc.example.test")
        let legacy = root.appendingPathComponent("hmc.example.test/alice")
        try put("ledger.json", in: legacy, "settled and pending")
        try put("sources.json", in: legacy, "sources")
        try put("staged", in: legacy.appendingPathComponent("files"), "bytes")
        try put("uploads-paused", in: legacy, "")
        let dir = try QueueOwner.claim(root: root, origin: live, user: "alice", lastOrigin: live)
        #expect(dir.standardizedFileURL.path == legacy.standardizedFileURL.path)
        #expect(read("ledger.json", in: dir) == "settled and pending")
        #expect(read("sources.json", in: dir) == "sources")
        #expect(read("staged", in: dir.appendingPathComponent("files")) == "bytes")
        #expect(read("uploads-paused", in: dir) == "")
        #expect(QueueOwner.stamp(dir) == "https://hmc.example.test")
    }

    @Test func legacyQueueMovesToTheLastSignedInOriginOnly() throws {
        let mock = url("http://127.0.0.1:8790"), other = url("http://127.0.0.1:8791")
        let legacy = root.appendingPathComponent("127.0.0.1/alice")
        try put("ledger.json", in: legacy, "mock queue")
        // Another origin on the host never takes it, whatever it claims.
        let otherDir = try QueueOwner.claim(root: root, origin: other, user: "alice", lastOrigin: mock)
        #expect(read("ledger.json", in: otherDir) == nil)
        #expect(read("ledger.json", in: legacy) == "mock queue")
        // The origin the device was signed in to takes it, files intact.
        let dir = try QueueOwner.claim(root: root, origin: mock, user: "alice", lastOrigin: mock)
        #expect(dir.lastPathComponent == "alice" && dir.deletingLastPathComponent().lastPathComponent == "http-127.0.0.1-8790")
        #expect(read("ledger.json", in: dir) == "mock queue")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func ambiguousLegacyAtTheLiveNameIsSetAsideNotAdopted() throws {
        let live = url("https://hmc.example.test")
        let legacy = root.appendingPathComponent("hmc.example.test/alice")
        try put("ledger.json", in: legacy, "written by another origin")
        let dir = try QueueOwner.claim(root: root, origin: live, user: "alice", lastOrigin: url("http://hmc.example.test:8080"))
        #expect(dir.standardizedFileURL.path == legacy.standardizedFileURL.path)
        #expect(read("ledger.json", in: dir) == nil, "Never adopt a queue whose owner is unproven")
        #expect(QueueOwner.stamp(dir) == "https://hmc.example.test")
        let aside = root.appendingPathComponent("hmc.example.test.legacy-1/alice")
        #expect(read("ledger.json", in: aside) == "written by another origin", "Set aside untouched")
    }

    @Test func aDirectoryStampedForAnotherOriginIsNeverUsed() throws {
        let live = url("https://hmc.example.test")
        let dir = root.appendingPathComponent("hmc.example.test/alice")
        try put("ledger.json", in: dir, "foreign")
        try put("owner", in: dir, "https://elsewhere.example.test\n")
        let claimed = try QueueOwner.claim(root: root, origin: live, user: "alice", lastOrigin: live)
        #expect(read("ledger.json", in: claimed) == nil)
        #expect(read("ledger.json", in: root.appendingPathComponent("hmc.example.test.legacy-1/alice")) == "foreign")
    }
}
