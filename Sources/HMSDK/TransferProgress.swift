import Foundation

/// Bytes handed to the network, including multipart framing. This is not a delivery receipt.
public struct TransferProgress: Sendable, Equatable {
    public let sent: Int64
    public let total: Int64
    public init(sent: Int64, total: Int64) { self.sent = sent; self.total = total }
    public var fraction: Double? {
        guard total > 0 else { return nil }
        return min(1, max(0, Double(sent) / Double(total)))
    }
}

/// Per-task delegate; the configured session, auth renewal and response validation stay intact.
final class UploadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let progress: @Sendable (TransferProgress) -> Void
    init(_ progress: @escaping @Sendable (TransferProgress) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        progress(TransferProgress(sent: totalBytesSent, total: totalBytesExpectedToSend))
    }
}
