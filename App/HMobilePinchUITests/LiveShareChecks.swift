import AVFoundation
import HMSDK
import Photos
import UIKit
import UniformTypeIdentifiers
import XCTest

final class LiveShareChecks: XCTestCase {
    @MainActor private func fixture(_ ext: String) throws -> URL {
        let bundle = Bundle(for: Self.self)
        if let file = bundle.url(forResource: "Invented", withExtension: ext) { return file }
        let files = FileManager.default.enumerator(at: bundle.bundleURL, includingPropertiesForKeys: nil)!
        return try XCTUnwrap(files.compactMap { $0 as? URL }.first { $0.lastPathComponent == "Invented." + ext })
    }
    @MainActor private func live(_ files: [URL]) async throws -> PHLivePhoto {
        let result: PHLivePhoto? = await withCheckedContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: files, placeholderImage: nil, targetSize: .zero, contentMode: .aspectFit) { value, info in
                if info[PHLivePhotoInfoIsDegradedKey] as? Bool == true { return }
                continuation.resume(returning: value)
            }
        }
        return try XCTUnwrap(result)
    }
    @MainActor private func provider() async throws -> NSItemProvider {
        let photo = try await live([fixture("jpg"), fixture("mov")])
        return NSItemProvider(item: photo, typeIdentifier: PHLivePhoto.readableTypeIdentifiersForItemProvider[0])
    }
    @MainActor func testLiveProviderPreservesPairAndBackgroundHandoff() async throws {
        let selection = try await ShareResources.load(provider())
        defer { ShareResources.cleanup(selection) }
        XCTAssertTrue(selection.live); XCTAssertEqual(selection.files.count, 2)
        for file in selection.files {
            let source = try fixture(file.mime.hasPrefix("image/") ? "jpg" : "mov")
            XCTAssertEqual(try Data(contentsOf: file.url), try Data(contentsOf: source))
        }
        let reconstructed = try await live(selection.files.map(\.url))
        XCTAssertEqual(reconstructed.size, CGSize(width: 128, height: 128))
        let movie = try XCTUnwrap(selection.files.first { $0.mime.hasPrefix("video/") })
        let asset = AVURLAsset(url: movie.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output); XCTAssertTrue(reader.startReading()); XCTAssertNotNil(output.copyNextSampleBuffer()); reader.cancelReading()

        let client = HMCClient(origin: URL(string: "http://127.0.0.1:" + ProcessInfo.processInfo.environment["HM_SHARE_PORT"]!)!, store: MemoryCredentialStore())
        try await client.login(user: "alice", passphrase: "alice-pass")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-share-inbox-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShareInbox(directory: directory), transport = DeferredShareTransport()
        let events = transport.events
        let monitor = Task { () -> [Int] in
            var statuses: [Int] = []
            for await event in events {
                inbox.record(event)
                if case let .finished(_, status, _, _, _) = event { statuses.append(status ?? -1) }
                if statuses.count == 2 { break }
            }
            return statuses
        }
        let deadline = Task { try? await Task.sleep(for: .seconds(20)); if !Task.isCancelled { monitor.cancel() } }
        defer { deadline.cancel(); monitor.cancel() }
        var entries: [UploadQueue.Entry] = []
        let result = await ShareResources.handoff(selection) { file in
            entries.append(try await inbox.send(file: file.url, filename: file.name, mime: file.mime, client: client, transport: transport, targets: ProcessInfo.processInfo.environment["HM_SHARE_DIRECTED"] == "1" ? .apps([IngestTarget(app: "demo")]) : .auto))
        }
        XCTAssertTrue(result.complete); XCTAssertEqual(result.sent, 2)
        // The extension may delete its temporary copies immediately after ShareInbox stages them.
        ShareResources.cleanup(selection)
        XCTAssertTrue(selection.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) })
        let held = await transport.unstarted(); XCTAssertEqual(held.count, 2)
        transport.resume()
        let statuses = await monitor.value; deadline.cancel()
        XCTAssertEqual(statuses.count, 2); XCTAssertTrue(statuses.allSatisfy { (200..<300).contains($0) })
        for entry in entries { XCTAssertEqual(try UploadQueue.sha256(directory.appendingPathComponent("files/" + entry.id)), entry.sha256) }
        try await client.logout()
    }
    @MainActor func testBrokenLiveProviderDoesNotFallBackToStill() async throws {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: PHLivePhoto.readableTypeIdentifiersForItemProvider[0], visibility: .all) { completion in completion(Data([0, 1, 2]), nil); return nil }
        let still = try fixture("jpg")
        provider.registerFileRepresentation(forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all) { completion in completion(still, false, nil); return nil }
        do { _ = try await ShareResources.load(provider); XCTFail("A broken Live Photo must not become a still-only success") }
        catch ShareResources.Failure.unreadableLive { }
    }
    @MainActor func testPartialHandoffIsNotComplete() async throws {
        let selection = try await ShareResources.load(provider()); defer { ShareResources.cleanup(selection) }
        var sent = 0
        let result = await ShareResources.handoff(selection) { _ in
            if sent == 1 { throw ShareResources.Failure.unreadable }
            sent += 1
        }
        XCTAssertEqual(result.sent, 1); XCTAssertEqual(result.expected, 2)
        XCTAssertFalse(result.complete); XCTAssertNotNil(result.error)
    }
    @MainActor func testOrdinaryFilesAndActualActivationRule() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ordinary-share-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 128, height: 128)).pdfData { context in
            context.beginPage(); ("Invented fixture" as NSString).draw(at: CGPoint(x: 8, y: 8), withAttributes: nil)
        }
        let pdfURL = root.appendingPathComponent("Invented.pdf"); try pdf.write(to: pdfURL)
        let imageURL = root.appendingPathComponent("Invented.jpg")
        try FileManager.default.copyItem(at: fixture("jpg"), to: imageURL)
        for (url, type) in [(imageURL, UTType.jpeg), (pdfURL, UTType.pdf)] {
            let provider = NSItemProvider(); provider.suggestedName = "../Safe." + url.pathExtension
            provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in completion(url, false, nil); return nil }
            let original = try Data(contentsOf: url)
            let selection = try await ShareResources.load(provider); defer { ShareResources.cleanup(selection) }
            try FileManager.default.removeItem(at: url)
            XCTAssertFalse(selection.live); XCTAssertEqual(selection.files.count, 1)
            XCTAssertEqual(try Data(contentsOf: selection.files[0].url), original)
            XCTAssertFalse(selection.files[0].name.contains("/"))
        }
        let rule = String(data: Data(base64Encoded: ProcessInfo.processInfo.environment["HM_SHARE_RULE_B64"]!)!, encoding: .utf8)!
        let predicate = NSPredicate(format: rule)
        func accepted(_ provider: NSItemProvider) -> Bool {
            let item = NSExtensionItem(); item.attachments = [provider]
            return predicate.evaluate(with: ["extensionItems": [item]])
        }
        let liveProvider = try await provider()
        XCTAssertTrue(accepted(liveProvider))
        for type in [UTType.jpeg, UTType.pdf] { XCTAssertTrue(accepted(NSItemProvider(item: Data() as NSData, typeIdentifier: type.identifier))) }
        let text = "Invented schedule · Zürich\r\n\t09:15 — Train 🚆\n"
        let object = NSItemProvider(item: text as NSString, typeIdentifier: UTType.utf8PlainText.identifier)
        let encoded = NSItemProvider()
        let utf16 = try XCTUnwrap(text.data(using: .utf16))
        encoded.registerDataRepresentation(forTypeIdentifier: UTType.utf16ExternalPlainText.identifier, visibility: .all) { completion in
            completion(utf16, nil)
            return nil
        }
        let generic = NSItemProvider()
        let utf8 = Data(text.utf8)
        generic.registerDataRepresentation(forTypeIdentifier: UTType.text.identifier, visibility: .all) { completion in
            completion(utf8, nil)
            return nil
        }
        for provider in [object, encoded, generic] {
            XCTAssertTrue(accepted(provider))
            let selection: ShareResources.Selection
            do { selection = try await ShareResources.load(provider) }
            catch { XCTFail("Could not load \(provider.registeredTypeIdentifiers): \(error)"); continue }
            defer { ShareResources.cleanup(selection) }
            XCTAssertFalse(selection.live)
            XCTAssertEqual(selection.files.count, 1)
            let file = try XCTUnwrap(selection.files.first)
            XCTAssertEqual(file.name, "Shared text.txt")
            XCTAssertEqual(file.mime, "text/plain")
            XCTAssertEqual(try Data(contentsOf: file.url), utf8)
        }
        let link = NSItemProvider(object: URL(string: "https://example.test")! as NSURL)
        XCTAssertFalse(accepted(link))
        do { _ = try await ShareResources.load(link); XCTFail("A link without a text representation must not be staged") }
        catch ShareResources.Failure.unsupported { }
    }
}

/// Hold requests until the extension's source files are gone, then use a real URLSession.
private final class DeferredShareTransport: UploadTransport, @unchecked Sendable {
    private struct Pending { let request: URLRequest; let body: URL; let key: String }
    private let real = URLSessionTransport(identifier: nil)
    private let lock = NSLock()
    private var pending: [Pending] = []
    var events: AsyncStream<UploadEvent> { real.events }
    func start(_ request: URLRequest, body: URL, key: String) {
        lock.withLock { pending.append(Pending(request: request, body: body, key: key)) }
    }
    func unstarted() async -> Set<String> { lock.withLock { Set(pending.map(\.key)) } }
    func inFlight() async -> Set<String> {
        let held = lock.withLock { Set(pending.map(\.key)) }
        return held.union(await real.inFlight())
    }
    func resume() {
        let held = lock.withLock { let held = pending; pending.removeAll(); return held }
        for task in held { real.start(task.request, body: task.body, key: task.key) }
    }
}
