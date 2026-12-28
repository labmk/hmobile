#if DEBUG
import HMSDK
import SwiftUI
import UniformTypeIdentifiers

/// Isolated invented input for the actual production chooser. Never enabled in Release.
struct DirectedShareProbeView: View {
    let client: HMCClient
    let user: String
    @State private var model = ShareModel(transport: URLSessionTransport(identifier: nil), defaults: Shared.defaults)
    @State private var closed = false
    private var shareText: Bool { ProcessInfo.processInfo.arguments.contains("-hmShareText") }
    var body: some View {
        Group {
            if shareText {
                ShareLink(item: "Invented schedule · Zürich\n09:15 — Train 🚆\n17:00 — Arrival\n") {
                    Text("Share invented schedule")
                }
            } else if closed { Text("Share closed").accessibilityIdentifier("share.closed") }
            else { ShareView(model: model) { closed = true } }
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("-hmShareReset") {
                for account in ["alice", "bob"] { Shared.defaults.removeObject(forKey: "share.destination." + account) }
            }
            if shareText {
                #if targetEnvironment(simulator)
                let origin = client.origin
                if origin.host() == "127.0.0.1" {
                    Shared.defaults.set(origin.absoluteString, forKey: "hmShareProbeOrigin")
                }
                #endif
                return
            }
            let arguments = ProcessInfo.processInfo.arguments
            let wallet = arguments.contains("-hmShareWallet")
            let name = wallet ? "Invented-boarding-pass.pkpass" : "Invented-share.pdf"
            let identifier = wallet ? ShareResources.passTypeIdentifier : UTType.pdf.identifier
            let contents = wallet ? "Invented Wallet pass fixture" : "%PDF-1.4\nInvented directed share fixture\n%%EOF\n"
            var providers = [provider(name, identifier: identifier, contents: Data(contents.utf8))]
            if arguments.contains("-hmShareWalletMixed") {
                providers.append(provider("Invented-photo.png", identifier: UTType.png.identifier,
                                          contents: Data("Invented image fixture".utf8)))
            }
            await model.prepare(providers, client: client,
                                directory: URL.temporaryDirectory.appendingPathComponent("invented-directed-" + UUID().uuidString),
                                user: user, current: { true })
        }
    }

    private func provider(_ name: String, identifier: String, contents: Data) -> NSItemProvider {
        let file = URL.temporaryDirectory.appendingPathComponent(name)
        try? contents.write(to: file)
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: identifier, fileOptions: [], visibility: .all) { completion in
            completion(file, false, nil)
            return nil
        }
        return provider
    }

}
#endif
