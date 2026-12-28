import AppKit
import Foundation
import HMSDK
import PDFKit
import Testing

struct DocumentScanTests {
    @Test func appListDecodesOptionalScanAndIgnoresNewKeys() throws {
        let home = try JSONDecoder().decode(Home.self, from: Data("""
            {"apps":[
              {"app":"notes","version":"1","base_path":"/notes","scan":{"label":"Scan a note","hint":"note","future":true}},
              {"app":"trip","version":"1","base_path":"/trip","scan":{"label":"Scan a ticket"}},
              {"app":"photos","version":"1","base_path":"/photos"}
            ]}
            """.utf8))
        #expect(home.apps.map { $0.scan?.label } == ["Scan a note", "Scan a ticket", nil])
        #expect(home.apps.map { $0.scan?.hint } == ["note", nil, nil])
    }

    @Test func emptyScanLeavesNoPDFAndThreePagesKeepTheirOrder() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let widths: [CGFloat] = [40, 60, 80]
        let images = widths.map { width in
            NSImage(size: CGSize(width: width, height: 100), flipped: false) { rect in
                NSColor.red.setFill()
                NSBezierPath(rect: rect).fill()
                return true
            }
        }
        #expect(try !DocumentPDF.write(pageCount: 0, at: url, pageAt: { images[$0] }))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try DocumentPDF.write(pageCount: images.count, at: url, pageAt: { images[$0] }))
        let pdf = try #require(PDFDocument(url: url))
        #expect(pdf.pageCount == 3)
        #expect((0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.bounds(for: .mediaBox).width } == widths)
    }

    @Test func pinnedAppsScanCase() async throws {
        let url = Repo.root.appendingPathComponent("contract/\(HMContract.pinned)/sdk-cases.json")
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try #require(manifest["cases"] as? [[String: Any]])
        let scan = try #require(cases.first { $0["id"] as? String == "apps.scan" })
        let steps = try #require(scan["steps"] as? [[String: Any]])
        let mock = try await MockHMC.start(testControl: true)
        let client = HMCClient(origin: mock.origin, store: MemoryCredentialStore())
        for step in steps {
            let args = step["args"] as? [String: Any] ?? [:]
            let result = (step["expect"] as? [String: Any])?["result"] as? [String: Any] ?? [:]
            switch step["op"] as? String {
            case "client": continue
            case "login": try await client.login(user: #require(args["user"] as? String), passphrase: #require(args["passphrase"] as? String))
            case "mock":
                var request = URLRequest(url: mock.origin.appendingPathComponent("_mock/control"))
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: args)
                let (_, response) = try await URLSession.shared.data(for: request)
                try #require((response as? HTTPURLResponse)?.statusCode == 204)
            case "apps":
                let expected = try #require((result["apps"] as? [[String: Any]])?.first)
                let app = try #require(try await client.apps().first { $0.app == expected["app"] as? String })
                let scan = expected["scan"] as? [String: String]
                #expect(app.scan?.label == scan?["label"])
                #expect(app.scan?.hint == scan?["hint"])
            case "ingest":
                let files = try #require(manifest["files"] as? [String: [String: String]])
                let name = try #require(args["file"] as? String)
                let file = try #require(files[name])
                let target = try #require((args["targets"] as? [[String: String]])?.first)
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try Data(try #require(file["text"]).utf8).write(to: temporary)
                defer { try? FileManager.default.removeItem(at: temporary) }
                let receipts = try await client.ingest(file: temporary, filename: #require(file["name"]), mime: #require(file["type"]),
                    targets: .apps([IngestTarget(app: try #require(target["app"]), hint: target["hint"])]))
                let expected = try #require((result["receipts"] as? [[String: String]])?.first)
                #expect(receipts.first?.app == expected["app"])
                #expect(expected["result"] == "delivered" && receipts.first?.result == .delivered)
            default: throw MockHMC.Missing(what: "Unknown apps.scan operation")
            }
        }
    }
}
