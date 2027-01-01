import Foundation
import os
import Testing
@testable import HMSDK

struct RefreshExpiryTests {
    @Test func expiryCancelsRefreshAndReleasesFileLock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let lock = FileLock(directory.appendingPathComponent("refresh.lock"))
        let contender = FileLock(lock.url)
        let store = MemoryCredentialStore()
        store.setRefreshToken("invented-refresh-token")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingRefresh.self]
        let transport = URLSession(configuration: configuration)
        defer { transport.invalidateAndCancel() }

        let callback = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(initialState: nil)
        let client = HMCClient(origin: URL(string: "https://invented.invalid")!, store: store, session: transport,
                               refreshLock: lock, performRefreshActivity: { work in
            callback.withLock { $0 = work }
            DispatchQueue.global().async { work(false) }
        })

        // Use the ordinary authenticated path, including HMCClient's coalesced renewal.
        let refresh = Task { try await client.accessToken() }
        defer { refresh.cancel() }
        try await waitFor { PendingRefresh.status.withLock { $0.started } }
        let held = try contender.tryAcquire()
        if let held { contender.release(held) }
        try #require(held == nil)

        let expire = try #require(callback.withLock { $0 })
        expire(true)
        // Another process can take the lock before the expired request has returned to its caller.
        let nextHolder = try contender.tryAcquire()
        let fd = try #require(nextHolder)
        contender.release(fd)
        await #expect(throws: HMError.transport("session refresh background time expired")) { try await refresh.value }
        try await waitFor { PendingRefresh.status.withLock { $0.cancelled } }
        #expect(store.refreshToken() == "invented-refresh-token")
    }

    @Test func deniedActivityNeverTakesFileLock() async {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let client = HMCClient(origin: URL(string: "https://invented.invalid")!, store: MemoryCredentialStore(),
                               refreshLock: FileLock(path), performRefreshActivity: { $0(true) })
        await #expect(throws: HMError.transport("session refresh background time expired")) { try await client.refresh() }
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<100 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(condition())
    }

    private final class PendingRefresh: URLProtocol, @unchecked Sendable {
        static let status = OSAllocatedUnfairLock(initialState: (started: false, cancelled: false))

        override class func canInit(with request: URLRequest) -> Bool {
            request.httpMethod == "POST" && request.url?.path == "/_hmc/api/refresh"
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { Self.status.withLock { $0.started = true } }
        override func stopLoading() { Self.status.withLock { $0.cancelled = true } }
    }
}
