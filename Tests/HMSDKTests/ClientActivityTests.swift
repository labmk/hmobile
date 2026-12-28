import Foundation
import Testing
@testable import HMSDK

struct ClientActivityTests {
    @Test func onlyAcceptedWritesInvalidateAuthoritativeReads() async throws {
        let activity = ClientActivity(), host = "activity-\(UUID().uuidString).test"
        let log = Stub.register(host) { request in (Int(request.value(forHTTPHeaderField: "X-Status") ?? "200")!, "{}") }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [Stub.self]
        let http = HTTP(session: URLSession(configuration: config), activity: activity)
        for (method, status) in [("GET",200),("POST",201),("PATCH",400),("PUT",502)] {
            var request = URLRequest(url: URL(string: "https://\(host)/")!); request.httpMethod = method
            request.setValue(String(status), forHTTPHeaderField: "X-Status")
            if status == 400 {
                do { _ = try await HTTP.authorizedWithStatus(request, auth: StaticToken("invented"), http: http); Issue.record("Refusal must remain a refusal") } catch HMError.http(400, _) {}
            } else { _ = try await HTTP.authorizedWithStatus(request, auth: StaticToken("invented"), http: http) }
        }
        #expect(await activity.revision == 1)
        #expect(log.requests.count == 4)
    }
    @Test func aRecoveredReadInvalidatesOnceWithoutTurningOrdinaryReadsIntoPolling() async throws {
        let activity = ClientActivity(), recovery = ReadRecovery(delays: [0.02]), count = ReadRecoveryTests.Counter()
        let (original, url, _) = ReadRecoveryTests().setup(recovery) { _ in (count.next() == 1 ? 503 : 200, "{}") }
        var http = original; http.activity = activity
        #expect(try await http.send(URLRequest(url: url)).0 == 200)
        #expect(await activity.revision == 1)
        #expect(try await http.send(URLRequest(url: url)).0 == 200)
        #expect(await activity.revision == 1)
    }
    @Test func mountedAndDurableClientsShareTheirOwningSessionActivity() async throws {
        let mock = try await MockHMC.start(), client = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        _ = try await client.login(user: "alice", passphrase: "alice-pass")
        #expect(await client.activity.revision == 0)
        let entry = try #require(try await client.apps().first)
        #expect(client.app(entry).http.activity === client.activity)
        #expect(client.app(entry).withoutReadRecovery().http.activity === client.activity)
        _ = try await client.acknowledge(key: "health:demo", reason: "Invented validation")
        #expect(await client.activity.revision == 1)
    }
    @Test func aBackgroundReceiptAlsoInvalidatesCounts() async throws {
        let mock = try await MockHMC.start(), client = try await UploadQueueAgainstMockHMC.client(mock)
        let root = UploadQueueAgainstMockHMC.dir(), file = try UploadQueueAgainstMockHMC.files(1, tag: "badge-activity")[0]
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: file) }
        let queue = try UploadQueue(directory: root, client: client, transport: URLSessionTransport(identifier: nil))
        try await queue.enqueue(file: file, filename: "invented.txt", mime: "text/plain")
        await queue.start()
        try await UploadQueueAgainstMockHMC.until(queue) { $0.entries.first?.state == .sent }
        for _ in 0..<100 { if await client.activity.revision > 0 { break }; try await Task.sleep(for: .milliseconds(10)) }
        #expect(await client.activity.revision > 0)
        await queue.shutdown()
    }
}
