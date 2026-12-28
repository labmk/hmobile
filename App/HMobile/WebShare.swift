import UIKit
import WebKit

/// `navigator.share({files})` for a mounted app inside the web view (docs/architecture.md,
/// hmedia#131). An app calls the standard Web Share API and hides the button where
/// `navigator.canShare({files})` is false. Where WebKit already shares files this does nothing;
/// where it does not, a page script stands in for both calls and hands the files to the iOS
/// share sheet through a script message, so no app needs to know it runs inside HMobile.
enum WebShare {
    static let handler = "hmShare"
    /// The bridge refuses more than this in one share: the files cross as base64 in one message.
    static let maxBytes = 200 * 1024 * 1024

    @MainActor
    static func install(in content: WKUserContentController, origin: URL, presenter: @escaping @MainActor () -> UIView?) {
        content.addScriptMessageHandler(Bridge(origin: origin, presenter: presenter), contentWorld: .page, name: handler)
        content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// Installs the stand-in only when WebKit's own file share is missing, so the native one
    /// (with its user-activation rule) wins wherever it exists.
    static let script = """
    (() => {
      const probe = new File(["x"], "x.txt", {type: "text/plain"});
      try { if (navigator.canShare && navigator.canShare({files: [probe]})) return; } catch (e) {}
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handler);
      if (!h) return;
      const b64 = (buf) => {
        const a = new Uint8Array(buf); let s = "";
        for (let i = 0; i < a.length; i += 0x8000) s += String.fromCharCode.apply(null, a.subarray(i, i + 0x8000));
        return btoa(s);
      };
      const ok = (d) => !!d && (Array.isArray(d.files) && d.files.length
        ? d.files.every((f) => f instanceof File) : !!(d.url || d.text || d.title));
      navigator.canShare = ok;
      navigator.share = async (d) => {
        if (!ok(d)) throw new TypeError("Nothing to share");
        const files = await Promise.all((d.files || []).map(async (f) =>
          ({name: f.name, type: f.type, data: b64(await f.arrayBuffer())})));
        const r = await h.postMessage({title: d.title || null, text: d.text || null,
          url: d.url ? String(new URL(d.url, location.href)) : null, files});
        if (r === "cancelled") throw new DOMException("Share canceled", "AbortError");
      };
    })();
    """

    private final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
        let origin: URL
        let presenter: @MainActor () -> UIView?

        init(origin: URL, presenter: @escaping @MainActor () -> UIView?) {
            self.origin = origin
            self.presenter = presenter
        }

        @MainActor
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            // Only HMC's own pages: the navigation policy keeps the main frame there, this keeps
            // a page that slipped past it from opening a share sheet.
            let o = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, o.protocol == origin.scheme, o.host == origin.host(),
                  o.port == (origin.port ?? 0) else { return (nil, "NotAllowedError") }
            guard let body = message.body as? [String: Any] else { return (nil, "TypeError") }
            guard let view = presenter(), let top = Self.top(view.window?.rootViewController) else {
                return (nil, "InvalidStateError")
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            var items: [Any] = []
            do {
                items = try Self.files(body["files"], into: dir)
            } catch {
                return (nil, "DataError")
            }
            if let t = body["text"] as? String { items.append(t) }
            if let u = (body["url"] as? String).flatMap(URL.init(string:)) { items.append(u) }
            guard !items.isEmpty else { return (nil, "TypeError") }

            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            if let title = body["title"] as? String { sheet.title = title }
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            let completed = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
                sheet.completionWithItemsHandler = { _, completed, _, _ in done.resume(returning: completed) }
                top.present(sheet, animated: true)
            }
            return (completed ? "shared" : "cancelled", nil)
        }

        /// Writes each file under its own name (last path component only) into `dir`.
        private static func files(_ raw: Any?, into dir: URL) throws -> [URL] {
            guard let list = raw as? [[String: Any]], !list.isEmpty else { return [] }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var total = 0
            return try list.enumerated().map { i, f in
                guard let b64 = f["data"] as? String, let data = Data(base64Encoded: b64) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                total += data.count
                guard total <= maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                let name = ((f["name"] as? String) ?? "").split(separator: "/").last.map(String.init) ?? ""
                // A folder per file, so two files with one name both reach the sheet.
                let sub = dir.appendingPathComponent("\(i)")
                try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                let url = sub.appendingPathComponent(name.isEmpty || name == ".." ? "file" : name)
                try data.write(to: url)
                return url
            }
        }

        @MainActor
        private static func top(_ vc: UIViewController?) -> UIViewController? {
            var vc = vc
            while let next = vc?.presentedViewController { vc = next }
            return vc
        }
    }
}
