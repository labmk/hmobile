import HMSDK
import SwiftUI
import VisionKit

struct DocumentScanView: View {
    let request: ScanActions.Request
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingName: Bool
    @State private var showingCamera = false
    @State private var nameKind = translated("Scan")
    @State private var pages: Pages?
    @State private var destination: String?
    @State private var filename = ""
    @State private var receipt: Receipt?
    @State private var firstReceiptAt: ContinuousClock.Instant?
    @State private var undone = false
    @State private var error: String?
    @State private var transfer = TransferStatus()

    private struct Pages {
        let count: Int
        let imageAt: (Int) -> UIImage
    }

    private var selectedApp: AppEntry? { request.apps.first { $0.app == destination } }

    private var pdfFilename: String? {
        let trim = CharacterSet.whitespacesAndNewlines
        var stem = filename.trimmingCharacters(in: trim)
        while stem.lowercased().hasSuffix(".pdf") {
            stem = String(stem.dropLast(4)).trimmingCharacters(in: trim)
        }
        guard !stem.isEmpty, !stem.contains(where: { $0 == "/" || $0 == "\\" }),
              stem.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return stem + ".pdf"
    }

    var body: some View {
        NavigationStack {
            List {
                if transfer.active {
                    TransferProgressBar(status: transfer)
                }
                if let receipt {
                    receiptRows(receipt)
                } else if let pages {
                    review(pages)
                }
                if let error { Text(error).foregroundStyle(Theme.danger) }
                #if DEBUG
                if probe, pages == nil, receipt == nil, error == nil {
                    Button("Use invented pages") { captured(Pages(count: 3, imageAt: Self.inventedPage)) }
                    Button("Use empty scan") { captured(Pages(count: 0, imageAt: Self.inventedPage)) }
                }
                #endif
            }
            .paperHeaderTitle(pages != nil && receipt == nil ? translated("Review Scan") : translated("Scan"))
            .toolbar {
                PaperHeaderItem(placement: .cancellationAction) {
                    Button(receipt != nil || (pages == nil && error != nil) ? "Done" : "Cancel") { dismiss() }
                        .disabled(transfer.active)
                }
            }
        }
        .interactiveDismissDisabled(transfer.active)
        .fullScreenCover(isPresented: $showingCamera) {
            DocumentCamera { scan, failure in
                showingCamera = false
                if let scan {
                    captured(Pages(count: scan.pageCount, imageAt: scan.imageOfPage(at:)))
                } else if let failure {
                    error = failure
                } else {
                    dismiss()
                }
            }
            .ignoresSafeArea()
        }
        .task {
            #if DEBUG
            if probe { return }
            #endif
            if VNDocumentCameraViewController.isSupported { showingCamera = true }
            else { error = translated("Document scanning is unavailable on this device.") }
        }
        .task(id: receipt?.id) { await followPendingReceipt() }
    }

    @ViewBuilder private func review(_ pages: Pages) -> some View {
        Section {
            LabeledContent("Pages", value: String(pages.count))
            Picker("Destination", selection: $destination) {
                if destination == nil { Text("Choose an app").tag(nil as String?) }
                ForEach(request.apps, id: \.app) { app in
                    Text(app.name ?? app.app).tag(Optional(app.app))
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("scan-destination")
            VStack(alignment: .leading, spacing: 4) {
                Text("PDF name").font(.caption).foregroundStyle(.secondary)
                TextField("PDF name", text: $filename)
                    .focused($editingName)
                    .submitLabel(.done)
                    .onSubmit { editingName = false }
                    .accessibilityIdentifier("scan-filename")
            }
            Picker("Name suggestion", selection: $nameKind) {
                ForEach([translated("Scan"), translated("Invoice"), translated("Receipt"), translated("Statement")], id: \.self) { Text($0) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("scan-name-suggestion")
            .onChange(of: nameKind) { _, kind in
                editingName = false
                filename = Self.suggestedName(kind)
            }
        }
        .disabled(transfer.active)
        Button("Add") {
            guard let app = selectedApp, let filename = pdfFilename else { return }
            editingName = false
            Task { await send(pages, filename: filename, to: app) }
        }
        .disabled(transfer.active || selectedApp == nil || pdfFilename == nil)
    }

    @ViewBuilder private func receiptRows(_ receipt: Receipt) -> some View {
        let status = undone ? translated("Undone") : ReceiptsView.word(receipt.result)
        LabeledContent("File", value: receipt.filename)
        LabeledContent("Destination", value: selectedApp?.name ?? receipt.app)
        LabeledContent("Status", value: status)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Status")
            .accessibilityValue(status)
            .accessibilityIdentifier("scan-receipt-status")
        if receipt.result == .pending {
            WorkProgress(translated("HMC accepted the scan. Waiting for delivery."))
        }
        if !undone, receipt.result == .delivered {
            Button("Undo", role: .destructive) { Task { await undo(receipt) } }
                .disabled(transfer.active)
        }
    }

    private static func suggestedName(_ kind: String) -> String {
        let dateStyle = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
        return "\(kind) \(Date.now.formatted(dateStyle)).pdf"
    }

    private func captured(_ pages: Pages) {
        guard pages.count > 0 else { dismiss(); return }
        self.pages = pages
        destination = request.apps.count == 1 ? request.apps.first?.app : nil
        filename = Self.suggestedName(translated("Scan"))
    }

    private func send(_ pages: Pages, filename: String, to app: AppEntry) async {
        guard !transfer.active, receipt == nil, let scan = app.scan else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        error = nil
        transfer.begin(translated("Preparing PDF"))
        defer { transfer.finish() }
        let started = ContinuousClock.now
        await Task.yield()
        do throws(HMError) {
            guard session.scans.request?.id == request.id else { return }
            guard try DocumentPDF.write(pageCount: pages.count, at: file, pageAt: pages.imageAt) else { return }
            let uploadStarted = ContinuousClock.now
            let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let usesParts = request.limit?.splitAbove.map { (bytes ?? 0) > $0 } ?? false
            Telemetry.trace("scan PDF prepared in \(started.duration(to: uploadStarted)); \(usesParts ? "parts" : "direct") upload")
            let updateProgress = transfer.uploadProgress()
            let receipts = try await request.client.ingest(file: file, filename: filename, mime: "application/pdf",
                targets: .apps([IngestTarget(app: app.app, hint: scan.hint)]),
                limit: request.limit, progress: { progress in
                    updateProgress(progress)
                    if progress.fraction == 1 {
                        Telemetry.trace("scan body sent in \(uploadStarted.duration(to: .now))")
                    }
                })
            guard session.scans.request?.id == request.id else { return }
            guard let result = receipts.first(where: { $0.app == app.app && !$0.isAutomaticCopy }) else {
                Telemetry.trace("scan missing receipt after \(uploadStarted.duration(to: .now))")
                error = translated("HMC returned no receipt for this app.")
                return
            }
            firstReceiptAt = .now
            Telemetry.trace("scan first receipt \(Self.traceResult(result.result)) after \(uploadStarted.duration(to: .now))")
            self.pages = nil
            updateReceipt(result)
        } catch {
            Telemetry.trace("scan failed after \(started.duration(to: .now)): \(Telemetry.operationFailure(error))")
            show(error)
        }
    }

    private static func traceResult(_ result: Receipt.Result) -> String {
        if case .other = result { return "unknown" }
        return ReceiptsView.word(result)
    }

    private func updateReceipt(_ result: Receipt) {
        receipt = result
        if result.result == .refused || result.result == .failed, !result.detail.isEmpty { error = result.detail }
    }

    private func followPendingReceipt() async {
        while let current = receipt, current.result == .pending {
            do {
                try await Task.sleep(for: .seconds(3))
                let latest = try await request.client.receipts(app: current.app, limit: 50)
                guard !Task.isCancelled, session.scans.request?.id == request.id else { return }
                if let updated = latest.first(where: { $0.id == current.id }), updated.result != .pending {
                    if let firstReceiptAt {
                        Telemetry.trace("scan delivery \(Self.traceResult(updated.result)) after pending for \(firstReceiptAt.duration(to: .now))")
                    }
                    updateReceipt(updated)
                }
            } catch let failure as HMError {
                if case .unauthenticated = failure { show(failure); return }
                // The receipt stays pending until HMC can confirm a later state.
            } catch { return }
        }
    }

    private func undo(_ receipt: Receipt) async {
        guard !transfer.active, !undone, session.scans.request?.id == request.id else { return }
        transfer.begin(translated("Taking back scan"))
        defer { transfer.finish() }
        error = nil
        do {
            let result = try await request.client.undo(receipt: receipt.id)
            if result == "undone" { undone = true }
            else { error = translated("HMC did not confirm the undo.") }
        } catch {
            show(error)
        }
    }

    private func show(_ failure: HMError) {
        guard session.scans.request?.id == request.id else { return }
        if case .unauthenticated = failure { session.expired() }
        else { error = SignInView.message(failure) }
    }

    #if DEBUG
    private var probe: Bool {
        ProcessInfo.processInfo.arguments.contains("-hmScanProbe") && request.client.origin.host() == "127.0.0.1"
    }

    private static func inventedPage(_ index: Int) -> UIImage {
        let size = CGSize(width: 100 + 40 * index, height: 160)
        let colors = [UIColor.red, .green, .blue]
        return UIGraphicsImageRenderer(size: size, format: UIGraphicsImageRendererFormat()).image { context in
            colors[index].setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }
    #endif
}

private struct DocumentCamera: UIViewControllerRepresentable {
    let finished: (VNDocumentCameraScan?, String?) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let camera = VNDocumentCameraViewController()
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let finished: (VNDocumentCameraScan?, String?) -> Void

        init(finished: @escaping (VNDocumentCameraScan?, String?) -> Void) { self.finished = finished }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            finished(scan, nil)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            finished(nil, nil)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finished(nil, error.localizedDescription)
        }
    }
}
