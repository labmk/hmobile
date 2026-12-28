import HMSDK
import SwiftUI
import WebKit

/// SVG is an image resource, not an app web fallback. It has no cookies, scripts,
/// navigation or remote subresources; the authenticated reader supplies all bytes.
struct DeclaredMapImage: View {
    let client: AppClient
    let path: String
    let title: String
    @State private var bytes: Data?
    @State private var image: UIImage?
    @State private var error: String?
    @State private var attempt = 0
    @State private var local: URL?
    @State private var storage = TemporaryOriginal()
    @State private var sharing = false

    var body: some View {
        VStack(spacing: 12) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(title)
            } else if let bytes {
                IsolatedSVG(bytes: bytes, title: title)
                    .accessibilityIdentifier("hm.resource.vector")
            } else if let error {
                ContentUnavailableView("Cannot open map", systemImage: "map", description: Text(error))
                Button("Retry") { attempt += 1 }.frame(minHeight: 44)
            } else { WorkProgress(translated("Opening map")) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .paperPageTitle(title)
        .toolbar {
            if local != nil {
                PaperHeaderItem(placement: .topBarTrailing) {
                    Button { sharing = true } label: { Label("Share or save map", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .sheet(isPresented: $sharing) { if let local { OriginalFileShare(url: local) } }
        .task(id: path + String(attempt)) { await load() }
    }

    private func load() async {
        guard bytes == nil else { return }
        error = nil
        do {
            let data = try await client.get(path)
            try Task.checkCancellation()
            let raster = UIImage(data: data)
            // Image-mode SVG has no active document or external resource capability.
            // Reject unrelated documents instead of presenting an empty web surface.
            guard raster != nil || SVGRoot.accepts(data) else { throw HMError.decoding("This map is not a supported image") }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-map-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            storage.directory = directory
            let url = directory.appendingPathComponent(raster == nil ? "Map.svg" : "Map.png")
            // A raster export is explicitly PNG; SVG exports retain the original bytes.
            guard let saved = raster == nil ? data : raster?.pngData() else { throw CocoaError(.fileWriteUnknown) }
            try saved.write(to: url, options: [.atomic, .completeFileProtection])
            local = url; image = raster; bytes = data
        } catch is CancellationError { }
        catch { storage.clear(); self.error = (error as? HMError).map(SignInView.message) ?? error.localizedDescription }
    }
}

private final class SVGRoot: NSObject, XMLParserDelegate {
    private var accepted = false
    static func accepts(_ data: Data) -> Bool {
        let root = SVGRoot(), parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = root
        return parser.parse() && root.accepted
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if !accepted {
            accepted = name == "svg" && namespaceURI == "http://www.w3.org/2000/svg"
            if !accepted { parser.abortParsing() }
        }
    }
}

private struct IsolatedSVG: UIViewRepresentable {
    let bytes: Data
    let title: String
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false; view.backgroundColor = .clear
        view.navigationDelegate = context.coordinator
        let encoded = bytes.base64EncodedString()
        // Only the generated data-image can load, including when the SVG itself names
        // a script, stylesheet, font or remote image. Never interpolate SVG as HTML.
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <style>html,body{margin:0;background:transparent}img{width:100%;height:auto}</style></head>
        <body><img alt="Map" src="data:image/svg+xml;base64,\(encoded)"></body></html>
        """, baseURL: nil)
        view.accessibilityLabel = title
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) { }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }
}
