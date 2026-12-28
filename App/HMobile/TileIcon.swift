import SwiftUI
import UIKit
import WebKit
import CryptoKit

/// A Home tile's picture: PNG or JPEG as UIImage decodes them, SVG drawn once by WebKit and kept
/// as a bitmap (hmobile#249). AsyncImage decodes no SVG, so HMCrunchy's `static/icon.svg` and the
/// catalogue's line drawings (Grafana, Vaultwarden) showed a letter, while HMC's web draws them.
/// Kept on disk by URL, so Home's first frame has the pictures: without that, every start showed
/// letters for the second it takes to ask HMC and to draw the SVGs one after another. Each URL is
/// asked for once per start, behind the picture that is up, since not every icon URL is content-hashed.
@MainActor final class TileIcons {
    static let shared = TileIcons()
    /// Points drawn: the tile's 52 pt at 3x, rounded up.
    static let side: CGFloat = 64
    private var images: [URL: UIImage] = [:]
    private var loading: [URL: Task<UIImage?, Never>] = [:]
    /// Read or found missing in this process: the disk is not asked again.
    private var looked: Set<URL> = []
    private var asked: Set<URL> = []
    private let folder: URL

    init(folder: URL = URL.cachesDirectory.appendingPathComponent("hm-tiles", isDirectory: true)) { self.folder = folder }

    /// In the same frame: a tile is a few kilobytes, and an awaited read would show the letter first.
    func cached(_ url: URL) -> UIImage? {
        if let i = images[url] { return i }
        guard looked.insert(url).inserted, let data = try? Data(contentsOf: file(url, "png")), let i = UIImage(data: data) else { return nil }
        images[url] = i
        return i
    }

    /// The picture as HMC has it now; the kept one when HMC does not answer.
    func image(_ url: URL) async -> UIImage? {
        if asked.contains(url), let i = images[url] { return i }
        if let t = loading[url] { return await t.value }
        let t = Task<UIImage?, Never> {
            let held = cached(url)
            guard let (data, response) = await Self.fetch(url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return held }
            asked.insert(url)
            let mark = Data(SHA256.hash(data: data))
            if let held, (try? Data(contentsOf: file(url, "sum"))) == mark { return held }
            var drawn = UIImage(data: data), bytes = data
            if drawn == nil {
                guard Self.isSVG(data, mime: response.mimeType), let i = await SVGSnapshot.render(data, side: Self.side), let png = i.pngData() else { return held }
                drawn = i; bytes = png
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // The mark goes last: a stop in between draws the picture again, never keeps an old one as new.
            try? FileManager.default.removeItem(at: file(url, "sum"))
            if (try? bytes.write(to: file(url, "png"), options: .atomic)) != nil { try? mark.write(to: file(url, "sum"), options: .atomic) }
            return drawn
        }
        loading[url] = t
        let i = await t.value
        loading[url] = nil
        if let i { images[url] = i }
        return i
    }

    /// A connection lost while the app comes to the front is common, and nothing asks again after it.
    private static func fetch(_ url: URL) async -> (Data, URLResponse)? {
        for wait in [0, 500, 2500] {
            try? await Task.sleep(for: .milliseconds(wait))
            if let answer = try? await URLSession.shared.data(from: url) { return answer }
        }
        return nil
    }

    /// Pictures of tiles that are gone, or of a style no longer chosen. Home calls it once it has the list.
    func keep(only urls: Set<URL>) {
        let names = Set(urls.flatMap { [file($0, "png").lastPathComponent, file($0, "sum").lastPathComponent] })
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !names.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func file(_ url: URL, _ kind: String) -> URL {
        folder.appendingPathComponent(SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined() + "." + kind)
    }

    nonisolated static func isSVG(_ data: Data, mime: String?) -> Bool {
        if mime?.lowercased().hasPrefix("image/svg") == true { return true }
        let head = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
        return head.contains("<svg")
    }
}

/// One offscreen WKWebView at a time draws an SVG inline in a page of its own (no script, no base
/// URL, so nothing is fetched) and prints it to PDF, which is drawn into a bitmap. Two easier
/// routes came back fully transparent on the simulator (2026-11-21): the SVG as a data-URL `<img>`,
/// and `takeSnapshot` of a web view that is not on show, even parked inside the key window.
@MainActor enum SVGSnapshot {
    private static var busy = false

    static func render(_ svg: Data, side: CGFloat) async -> UIImage? {
        while busy { try? await Task.sleep(for: .milliseconds(50)) }
        busy = true
        defer { busy = false }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: side, height: side), configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.isUserInteractionEnabled = false
        // Inline, sized by CSS: an SVG without width and height then fills the square.
        let html = "<!doctype html><html><head><style>html,body{margin:0;padding:0;background:transparent;width:\(Int(side))px;height:\(Int(side))px;overflow:hidden}svg{display:block;width:100%;height:100%}</style></head><body>"
            + Self.element(svg) + "</body></html>"
        let loaded = Loaded()
        web.navigationDelegate = loaded
        web.loadHTMLString(html, baseURL: nil)
        guard await loaded.wait() else { return nil }
        // WebKit's print path, not its screen: it draws without the view being on show.
        let pdf = WKPDFConfiguration()
        pdf.rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let data = try? await web.pdf(configuration: pdf),
              let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { ctx in
            let c = ctx.cgContext
            c.translateBy(x: 0, y: side)
            c.scaleBy(x: side / max(box.width, 1), y: -side / max(box.height, 1))
            c.drawPDFPage(page)
        }
        return image
    }

    /// The `<svg>` element on: an XML declaration or a doctype is not allowed inside a body.
    static func element(_ svg: Data) -> String {
        let text = String(decoding: svg, as: UTF8.self)
        return text.range(of: "<svg").map { String(text[$0.lowerBound...]) } ?? text
    }

    private final class Loaded: NSObject, WKNavigationDelegate {
        private var done: CheckedContinuation<Bool, Never>?
        private var result: Bool?

        func wait() async -> Bool {
            if let result { return result }
            return await withCheckedContinuation { c in
                done = c
                // A load that never ends gives a letter, not a stuck tile.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finish(false) }
            }
        }

        private func finish(_ ok: Bool) {
            if result == nil { result = ok }
            done?.resume(returning: ok)
            done = nil
        }

        func webView(_ webView: WKWebView, didFinish _: WKNavigation!) { finish(true) }
        func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError _: Error) { finish(false) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError _: Error) { finish(false) }
    }
}

/// A tile's image, or its first letter while there is none.
struct TileIconView: View {
    let url: URL?
    let name: String
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image = image ?? url.flatMap(TileIcons.shared.cached) { Image(uiImage: image).resizable().scaledToFill() } else { Monogram(name: name) }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let held = TileIcons.shared.cached(url) { image = held }
            // The old picture stays until the new one is drawn: a change of style shows no letters between.
            let drawn = await TileIcons.shared.image(url)
            if !Task.isCancelled, let drawn { image = drawn }
        }
    }
}
