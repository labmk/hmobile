import Foundation
import Testing
@testable import HMSDK

@Suite struct ForegroundTransferProgress {
    final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [TransferProgress] = []
        func record(_ progress: TransferProgress) { lock.withLock { events.append(progress) } }
        var values: [TransferProgress] { lock.withLock { events } }
    }

    @Test func unknownAndClampedFractions() {
        #expect(TransferProgress(sent: 8, total: 0).fraction == nil)
        #expect(TransferProgress(sent: -1, total: 10).fraction == 0)
        #expect(TransferProgress(sent: 11, total: 10).fraction == 1)
        #expect(TransferProgress(sent: 4, total: 10).fraction == 0.4)
    }

    /// Real loopback upload callbacks, not a direct delegate invocation or synthetic timer.
    @Test func actualBytesAndReceipt() async throws {
        let mock = try await MockHMC.start()
        let client = try await RoutingAgainstMockHMC.signedIn(mock)
        let file = try RoutingAgainstMockHMC.file(String(repeating: "invented progress fixture\n", count: 20000))
        defer { try? FileManager.default.removeItem(at: file) }
        let capture = Capture()
        let receipts = try await client.ingest(file: file, filename: "progress.txt", mime: "text/plain", targets: .auto,
                                               progress: { capture.record($0) })
        #expect(receipts.first?.result == .delivered)
        let events = capture.values
        #expect(events.first?.sent == 0)
        #expect(events.contains { $0.sent > 0 && $0.total > 0 })
        #expect(events.last?.fraction == 1)
        #expect(events.last!.total > (try Data(contentsOf: file)).count)
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.sent <= $1.sent })
    }

    /// A transferred body is not success: the server's refusal must still reach the caller.
    @Test func transferredBytesDoNotHideRefusal() async throws {
        let mock = try await MockHMC.start()
        let client = try await RoutingAgainstMockHMC.signedIn(mock)
        let file = try RoutingAgainstMockHMC.file("invented refused fixture")
        defer { try? FileManager.default.removeItem(at: file) }
        let capture = Capture()
        await #expect(throws: HMError.http(400, "no app takes application/pdf")) {
            try await client.ingest(file: file, filename: "refused.pdf", mime: "application/pdf", targets: .auto,
                                    progress: { capture.record($0) })
        }
        // A refusal may arrive before a complete-body callback, or abort the body.
        // The successful-upload case separately qualifies real terminal byte progress.
        #expect(capture.values.first?.sent == 0)
        #expect(capture.values.allSatisfy { $0.fraction.map { (0...1).contains($0) } ?? true })
    }
}
