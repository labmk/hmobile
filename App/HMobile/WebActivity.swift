import HMSDK
import WebKit

/// Observe successful standard web writes without reading bodies or credentials.
/// Signals refetch HMC's snapshot; they never increment a count locally.
enum WebActivity {
    static let handler = "hmActivity"
    @MainActor static func install(in content: WKUserContentController, origin: URL,
                                   activity: ClientActivity, includeScript: Bool = true) {
        content.removeScriptMessageHandler(forName: handler, contentWorld: .page)
        content.add(Bridge(origin: origin, activity: activity), contentWorld: .page, name: handler)
        if includeScript {
            content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
    }
    static func mutation(_ method: String?) -> Bool { ["POST", "PUT", "PATCH", "DELETE"].contains(method?.uppercased() ?? "GET") }
    static func sameOrigin(_ target: URL, _ origin: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        return target.scheme?.lowercased() == origin.scheme?.lowercased() && target.host()?.lowercased() == origin.host()?.lowercased() && port(target) == port(origin)
    }
    private final class Bridge: NSObject, WKScriptMessageHandler {
        let origin: URL
        let activity: ClientActivity
        init(origin: URL, activity: ClientActivity) { self.origin = origin; self.activity = activity }
        @MainActor func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            let source = message.frameInfo.securityOrigin
            let expected = origin.port ?? (origin.scheme?.lowercased() == "https" ? 443 : 80)
            let actual = source.port == 0 ? (source.protocol.lowercased() == "https" ? 443 : 80) : source.port
            guard message.frameInfo.isMainFrame, source.protocol.lowercased() == origin.scheme?.lowercased(),
                  source.host.lowercased() == origin.host()?.lowercased(), actual == expected,
                  message.body as? Int == 1 else { return }
            Task { await activity.noteSuccessfulWrite() }
        }
    }
    static let script = """
    (() => {
      if (window.__hmActivityInstalled || !window.webkit?.messageHandlers?.\(handler)) return;
      window.__hmActivityInstalled = true;
      const tell = () => { try { window.webkit.messageHandlers.\(handler).postMessage(1); } catch (_) {} };
      const own = (url, method) => {
        try { return ['POST','PUT','PATCH','DELETE'].includes(String(method || 'GET').toUpperCase()) && new URL(url, location.href).origin === location.origin; }
        catch (_) { return false; }
      };
      if (typeof window.fetch === 'function') {
        const fetch = window.fetch;
        window.fetch = function(input, options) {
          const answer = fetch.apply(this, arguments);
          const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input instanceof Request ? input.url : null;
          const method = options?.method || (input instanceof Request ? input.method : 'GET');
          return answer.then(response => { if (url && response.ok && own(url, method) && own(response.url || url, method)) tell(); return response; });
        };
      }
      const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send, requests = new WeakMap();
      XMLHttpRequest.prototype.open = function(method, url) {
        requests.delete(this);
        const result = open.apply(this, arguments);
        requests.set(this, {method, url}); return result;
      };
      XMLHttpRequest.prototype.send = function() {
        const request = requests.get(this), xhr = this;
        const finish = () => { if (request && xhr.status >= 200 && xhr.status < 300 && own(request.url, request.method) && own(xhr.responseURL || request.url, request.method)) tell(); };
        this.addEventListener('loadend', finish, {once: true});
        try { return send.apply(this, arguments); }
        catch (error) { this.removeEventListener('loadend', finish); throw error; }
      };
    })();
    """
}
