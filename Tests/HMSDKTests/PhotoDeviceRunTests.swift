import Foundation
import Testing
@testable import HMSDK

struct PhotoDeviceRunTests {
    @Test func aRetryKeepsItsRunAndLaterWorkRemainsForTheNextRun() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("hmfoto-device-deletes.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = HMCClient(origin: URL(string: "http://127.0.0.1")!, store: MemoryCredentialStore())
        let queue = try UploadQueue(directory: directory, client: client, transport: URLSessionTransport(identifier: nil))
        var journal = DeviceDeleteJournal()
        journal.photoRunCounts = .init(uploaded: 4, deleted: 2, freed: 1, freedBytes: 135, failed: 1)
        try journal.save(to: file)
        let firstRun = try await queue.preparePhotoRun(.force)
        let first = try #require(firstRun)
        #expect(first.report["kind"] == "force")
        // HMC takes a whole UTC date and time without fractions and refuses anything else.
        #expect(first.report["finished"]?.string?.wholeMatch(of: /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ/) != nil)
        #expect(first.report["uploaded"] == 4)
        #expect(first.report["deleted"] == 2)
        #expect(first.report["freed"] == 1)
        #expect(first.report["freed_bytes"] == 135)
        #expect(first.report["failed"] == 1)
        try await queue.countManualPhotoCleanup(count: 2, bytes: 420)
        #expect(try await queue.preparePhotoRun(.check, allowEmpty: true) == first)
        try await queue.completePhotoRun(first)
        let secondRun = try await queue.preparePhotoRun(.check, allowEmpty: true)
        let second = try #require(secondRun)
        #expect(second.report["kind"] == "check")
        #expect(second.report["uploaded"] == 0)
        #expect(second.report["freed"] == 2)
        #expect(second.report["freed_bytes"] == 420)
        try await queue.completePhotoRun(second)
        #expect(try await queue.preparePhotoRun(.sync) == nil)
    }
}
