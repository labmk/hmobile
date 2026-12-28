import Foundation
import Testing
@testable import HMSDK

/// The routing client API against a real HMC as `hmobile-test` (HMC#207). Opt-in: runs only when
/// `HMC_LIVE_PASS` is set, so `scripts/test` stays homesrv-free. HMFoto and HMBI are shared
/// archives (every signed-in user sees every item), so the operator's terms are: upload only a
/// file made of a fresh random token, search only for that token, undo every receipt it made.
///
///   HMC_LIVE_PASS=... [HMC_LIVE_ORIGIN=https://hmc.example.com] [HMC_LIVE_USER=hmobile-test] \
///     scripts/test --filter LiveHMC
private let liveEnv = ProcessInfo.processInfo.environment

@Suite(.serialized, .enabled(if: liveEnv["HMC_LIVE_PASS"] != nil)) struct LiveHMC {
    static let env = liveEnv
    static let pass = env["HMC_LIVE_PASS"]
    static let origin = URL(string: env["HMC_LIVE_ORIGIN"] ?? "https://hmc.example.com")!
    static let user = env["HMC_LIVE_USER"] ?? "hmobile-test"

    /// A one-page PDF whose only text is `token`: unique bytes every run, so never `duplicate`.
    static func pdf(_ token: String) throws -> URL {
        let text = "BT /F1 12 Tf 72 720 Td (\(token)) Tj ET"
        let objs = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
            "<< /Length \(text.utf8.count) >>\nstream\n\(text)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        ]
        var out = "%PDF-1.4\n", offsets: [Int] = []
        for (i, o) in objs.enumerated() {
            offsets.append(out.utf8.count)
            out += "\(i + 1) 0 obj\n\(o)\nendobj\n"
        }
        let xref = out.utf8.count
        out += "xref\n0 \(objs.count + 1)\n0000000000 65535 f \n"
        out += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        out += "trailer\n<< /Size \(objs.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(token).pdf")
        try Data(out.utf8).write(to: u)
        return u
    }

    /// The account sees the apps HMC#207 granted that still exist.
    @Test func granted() async throws {
        let c = HMCClient(origin: Self.origin, store: MemoryCredentialStore())
        try await c.login(user: Self.user, passphrase: Self.pass!)
        defer { Task { try? await c.logout() } }
        let apps = Set(try await c.apps().map(\.app))
        #expect(apps.isSuperset(of: ["hmfoto", "hmbi"]), "\(apps.sorted())")
    }

    /// ingest "auto" → receipts → search finds the item by its token → undo every receipt.
    @Test func autoSearchUndo() async throws {
        let c = HMCClient(origin: Self.origin, store: MemoryCredentialStore())
        try await c.login(user: Self.user, passphrase: Self.pass!)
        let token = "hmlive" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        let f = try Self.pdf(token)
        defer { try? FileManager.default.removeItem(at: f) }

        let sent = try await c.ingest(file: f, filename: "\(token).pdf", mime: "application/pdf", targets: .auto)
        var made = sent.map(\.id)
        do {
            #expect(!sent.isEmpty && sent.allSatisfy { $0.result == .delivered }, "\(sent)")
            let uris = Set(sent.compactMap(\.uri))
            #expect(!uris.isEmpty)

            // Indexing is the app's and not instant: ask for up to half a minute.
            var found: SearchApp?
            for _ in 0..<10 {
                let a = try await c.search(token)
                found = a.apps.first { $0.rows.contains { uris.contains($0.from.uri) } }
                if found != nil { break }
                try await Task.sleep(for: .seconds(3))
            }
            #expect(found != nil, "no app returned \(uris.sorted()) for its token")

            // Automatic copies (classify) are receipts of their own, made after the delivery.
            made += try await c.receipts().filter { $0.parent.map(made.contains) == true }.map(\.id)
        } catch {
            for id in made { _ = try? await c.undo(receipt: id) }
            try? await c.logout()
            throw error
        }
        for id in made.reversed() { #expect(try await c.undo(receipt: id) == "undone") }
        let after = try await c.receipts().filter { made.contains($0.id) }
        #expect(after.allSatisfy { $0.result == .undone }, "\(after)")
        try await c.logout()
    }
}
