import UIKit
import WebKit

/// `navigator.vibrate` for a mounted app inside the web view (hmobile#28, from hmedia#120). iOS
/// WebKit has no Vibration API, so a page that calls `navigator.vibrate(8)` on a long-press select
/// or on each card a drag adds gets nothing; iOS Photos ticks there. A page script stands in for
/// the call and posts to a handler that plays a light impact, so no app needs to know it runs
/// inside HMobile. The duration and pattern are ignored: a tick is the one thing it can mean here.
enum WebHaptic {
    static let handler = "hmHaptic"

    @MainActor
    static func install(in content: WKUserContentController, origin: URL) {
        content.add(Bridge(origin: origin), contentWorld: .page, name: handler)
        content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// Installs only where WebKit has no `navigator.vibrate`. Returns what the standard returns:
    /// false for a malformed pattern, true otherwise; 0 or an empty pattern is a cancel, no tick.
    static let script = """
    (() => {
      if (typeof navigator.vibrate === "function") return;
      const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handler);
      if (!h) return;
      navigator.vibrate = (p) => {
        const a = Array.isArray(p) ? p.map(Number) : [Number(p)];
        if (a.some((n) => !Number.isFinite(n) || n < 0)) return false;
        if (a.some((n, i) => i % 2 === 0 && n > 0)) h.postMessage(1);
        return true;
      };
    })();
    """

    private final class Bridge: NSObject, WKScriptMessageHandler {
        let origin: URL
        let generator = UIImpactFeedbackGenerator(style: .light)

        init(origin: URL) { self.origin = origin }

        @MainActor
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // Only HMC's own pages, as for WebShare.
            let o = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, o.protocol == origin.scheme, o.host == origin.host(),
                  o.port == (origin.port ?? 0) else { return }
            generator.impactOccurred()
            // Keeps the Taptic Engine warm for the next card of a drag.
            generator.prepare()
        }
    }
}
