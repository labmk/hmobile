import HMSDK
import SwiftUI

/// Advanced mode: takes the last photo uploads back out of HMC and forgets them, so album sync
/// sends them again (to push an album again after background uploads
/// went wrong). Count first, then undo, behind a confirmation: it removes items from the apps.
struct TakeBackView: View {
    static let route = "hm:takeback"
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @State private var count = 500
    @State private var items: [(source: String, filename: String, remote: String?)] = []
    @State private var preview: UploadQueue.TakeBack?
    @State private var result: UploadQueue.TakeBack?
    @State private var working = false
    @State private var error: String?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                Stepper("Last \(count) photos", value: $count, in: 50...5000, step: 50)
                    .onChange(of: count) { preview = nil; result = nil }
                Button("Check") { Task { await check() } }
                    .disabled(working || !photos.enabled || uploads.queue == nil)
            } footer: {
                Text("The newest photos and videos of the chosen albums that were already sent. Their copies are removed from the apps on HMC, then album sync sends them again.")
            }
            if let p = preview {
                Section("Found") {
                    LabeledContent("Photos", value: "\(items.count)")
                    LabeledContent("On HMC", value: "\(p.matched)")
                    LabeledContent("Receipts to undo", value: "\(p.undone)")
                    if p.busy > 0 { LabeledContent("Still uploading, skipped", value: "\(p.busy)") }
                    Button("Undo and send again", role: .destructive) { confirm = true }
                        .disabled(working || items.isEmpty)
                }
            }
            if let r = result {
                Section("Done") {
                    LabeledContent("Undone", value: "\(r.undone)")
                    LabeledContent("Sending again", value: "\(r.forgotten)")
                    if r.failed > 0 { LabeledContent("Refused by the app, kept", value: "\(r.failed)") }
                }
            }
            if working { Section { WorkProgress() } }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .paperPageTitle(translated("Take back uploads"))
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .confirmationDialog("Remove \(preview?.matched ?? 0) photos from HMC and send \(items.count) again?",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Undo and send again", role: .destructive) { Task { await run() } }
        }
    }

    private func check() async {
        guard let q = uploads.queue else { return }
        working = true; error = nil; result = nil
        defer { working = false }
        items = await photos.recent(count)
        do { preview = try await q.takeBack(items, dryRun: true) } catch { self.error = "\(error)" }
    }

    private func run() async {
        guard let q = uploads.queue else { return }
        working = true; error = nil
        defer { working = false }
        do {
            result = try await q.takeBack(items)
            preview = nil
            photos.again()
        } catch { self.error = "\(error)" }
    }
}
