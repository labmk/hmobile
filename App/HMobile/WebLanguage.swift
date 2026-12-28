import Foundation
import HMSDK
import WebKit

/// A web page in the household's language (hmobile#518). WebKit asks for pages in the phone's, so an
/// English phone in a German household read HMC's own Settings in English under a German header.
/// Three places say it: the request for the page, the requests the page makes, and what its script reads.
@MainActor
enum WebLanguage {
    static let header = "Accept-Language"

    static func code(_ origin: URL) -> String { HouseholdLanguage.offline(origin) }

    static func asking(_ request: URLRequest, _ origin: URL) -> URLRequest {
        var request = request
        request.setValue(code(origin), forHTTPHeaderField: header)
        return request
    }

    /// A link inside a page starts a request without the language, and WebKit offers no way to add it:
    /// such a request is stopped and sent again with it. Never a form being sent (its body is not in the
    /// request), a step through the history (it would become a new page), a download, or a jump
    /// within the page.
    static func again(_ action: WKNavigationAction, from shown: URL?, origin: URL) -> URLRequest? {
        guard action.targetFrame?.isMainFrame == true, !action.shouldPerformDownload,
              ![.backForward, .formSubmitted, .formResubmitted].contains(action.navigationType),
              (action.request.httpMethod ?? "GET") == "GET",
              action.request.value(forHTTPHeaderField: header) != code(origin),
              let target = action.request.url, WebActivity.sameOrigin(target, origin) else { return nil }
        if target.fragment() != nil, action.navigationType != .reload, bare(target) == bare(shown) { return nil }
        return asking(action.request, origin)
    }
    private static func bare(_ url: URL?) -> String? { url?.absoluteString.components(separatedBy: "#").first }

    /// Runs before the page's own script. A request that names a language itself keeps it.
    static func script(_ origin: URL) -> WKUserScript {
        let want = (try? JSONEncoder().encode(code(origin))).flatMap { String(data: $0, encoding: .utf8) } ?? "\"en\""
        let js = """
        (function () {
          var want = \(want), name = 'Accept-Language', list = Object.freeze([want]);
          Object.defineProperty(Navigator.prototype, 'language', { get: function () { return want; }, configurable: true });
          Object.defineProperty(Navigator.prototype, 'languages', { get: function () { return list; }, configurable: true });
          function ours(url) { try { return new URL(url, document.baseURI).origin === location.origin; } catch (e) { return false; } }
          var send = window.fetch;
          window.fetch = function (input, init) {
            var asked = input instanceof Request;
            if (!ours(asked ? input.url : input)) return send.apply(this, arguments);
            var headers;
            try { headers = new Headers((init && init.headers) || (asked ? input.headers : undefined)); }
            catch (e) { return send.apply(this, arguments); }
            if (!headers.has(name)) headers.set(name, want);
            return send.call(this, input, Object.assign({}, init, { headers: headers }));
          };
          var xhr = XMLHttpRequest.prototype, open = xhr.open, set = xhr.setRequestHeader, go = xhr.send, state = new WeakMap();
          xhr.open = function (method, url) { state.set(this, ours(url)); return open.apply(this, arguments); };
          xhr.setRequestHeader = function (key) {
            if (String(key).toLowerCase() === name.toLowerCase()) state.set(this, false);
            return set.apply(this, arguments);
          };
          xhr.send = function () { if (state.get(this)) set.call(this, name, want); return go.apply(this, arguments); };
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }
}
