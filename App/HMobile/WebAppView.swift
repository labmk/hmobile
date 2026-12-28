import HMSDK
import SwiftUI
import WebKit

/// The `hm_access` cookie a mounted app reads (spec §3, §4): `Path=/` on HMC's host, one token
/// for every app. The native client holds the only refresh token (body-carried, rotating), so the
/// web view never gets `hm_refresh`: a second refresh family would race the first. Instead the
/// cookie is re-set from the native session before it expires, for as long as a web view is open.
enum WebCookie {
    static let name = "hm_access"

    @MainActor
    static func set(_ grant: AccessGrant, for origin: URL) async {
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name, .value: grant.token, .domain: origin.host() ?? "", .path: "/",
            .expires: grant.expires, .sameSitePolicy: HTTPCookieStringPolicy.sameSiteLax,
            HTTPCookiePropertyKey("HttpOnly"): "TRUE",
        ]
        // Secure on https only: the mock HMC on the LAN is plain http and would never see it.
        if origin.scheme == "https" { props[.secure] = "TRUE" }
        guard let cookie = HTTPCookie(properties: props) else { return }
        await WKWebsiteDataStore.default().httpCookieStore.setCookie(cookie)
    }

    @MainActor
    static func clear(for origin: URL) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in await store.allCookies() where c.name == name && c.domain == origin.host() {
            await store.deleteCookie(c)
        }
    }
}

/// The phone's text size as a percentage of the standard one, for HMC's pages. At twice the size
/// their widest words still fit a phone's width, so it goes no further.
enum WebText {
    static func percent(_ size: DynamicTypeSize) -> Int {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let points = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        return min(200, max(80, Int((points / 17 * 100).rounded())))
    }
    static func script(_ percent: Int) -> String {
        // A sheet of its own, since HMC's frame sets 100 % on itself; as an object, which a page's
        // content policy does not stop.
        """
        (function () {
          var s = window.__hmText || (window.__hmText = new CSSStyleSheet());
          s.replaceSync(':root, body, .app-frame { -webkit-text-size-adjust: \(percent)% !important; }');
          if (!document.adoptedStyleSheets.includes(s)) document.adoptedStyleSheets = document.adoptedStyleSheets.concat([s]);
        })();
        """
    }
}

/// HMC's sign-in form (`/_hmc/login?next=…`), where a page of ours lands when its cookie is gone.
/// The app is signed in all the while, so the form is never an answer here.
enum SignInForm {
    static func isForm(_ url: URL?) -> Bool { url?.path(percentEncoded: false) == "/_hmc/login" }
    /// The page the form would lead back to; only a path on this origin.
    static func next(_ url: URL, origin: URL) -> URL? {
        guard let next = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first(where: { $0.name == "next" })?.value,
              next.hasPrefix("/"), !next.hasPrefix("//"),
              let back = URL(string: next, relativeTo: origin)?.absoluteURL,
              WebActivity.sameOrigin(back, origin), !isForm(back) else { return nil }
        return back
    }
}

struct MountedWebPage: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let url: URL
    var reuseWebView = true
    @State private var bars = WebBars(hides: true)
    @State private var words = ""
    @FocusState private var typing: Bool

    var body: some View {
        WebAppView(title: title, url: url, backLabel: translated("Back"), onBack: { dismiss() }, reuseWebView: reuseWebView, bars: bars)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let prompt = bars.page?.find { field(prompt) }
            }
            .toolbar {
                // What the page's own bars held; they are hidden under this one.
                if let page = bars.page, !(page.options + page.corner).isEmpty {
                    PaperHeaderItem(placement: .topBarTrailing) {
                        Menu {
                            Section { WebBarRows(bars: bars, menu: "corner", rows: page.corner) }
                            Section { WebBarRows(bars: bars, menu: "options", rows: page.options) }
                        } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                            .menuOrder(.fixed).accessibilityLabel("Page menu")
                    }
                }
            }
    }

    private func field(_ prompt: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(prompt, text: $words).focused($typing)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                .onSubmit { typing = false }
                .accessibilityIdentifier("hm.web.search")
            if !words.isEmpty {
                Button { words = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted).frame(width: 44, height: 44) }
                    .padding(.trailing, -12).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(height: 44)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.bg)
        .onAppear { typing = true }
        .onChange(of: words) { _, w in bars.find(w) }
    }
}

struct WebAppView: View {
    @Environment(Session.self) private var session
    @Environment(\.goHome) private var goHome
    let title: String
    let url: URL
    var backLabel: String? = nil
    var onBack: (() -> Void)? = nil
    var reuseWebView = true
    /// The page's own bars, for a caller that draws them; without one the page keeps them and needs no header here.
    var bars: WebBars?
    @State private var own = WebBars(hides: false)
    @State private var ready = false
    /// The page shows something: until then it is an empty sheet, which reads as an empty app (hmobile#501).
    @State private var drawn = false
    @State private var error: String?

    var body: some View {
        Group {
            if ready {
                WebView(title: title, url: url, origin: session.origin, activity: session.client.activity,
                        reuseWebView: reuseWebView, bars: bars ?? own, renew: renewCookie, goHome: leave, drawn: { drawn = true })
                    .overlay { if !drawn { WorkProgress().allowsHitTesting(false).accessibilityIdentifier("hm.web.loading") } }
            } else if let error {
                ContentUnavailableView("Cannot open \(title)", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                WorkProgress()
            }
        }
        .paperHeaderTitle(title)
        // A page with the shared bars has the way home in them.
        .toolbar(bars == nil && own.page != nil ? .hidden : .automatic, for: .navigationBar)
        .background(Theme.bg.ignoresSafeArea())
        // The web edge chooses page history or Home at release, without competing native pops.
        .navigationBarBackButtonHidden(true)
        .background { NativeBackSwipe(enabled: false).frame(width: 0, height: 0) }
        .toolbar {
            PaperHeaderItem(placement: .topBarLeading) {
                Button(action: leave) {
                    if let backLabel { Label(backLabel, systemImage: "chevron.backward").labelStyle(.iconOnly) }
                    else { HMCMark(size: 28, tile: false) }
                }.accessibilityLabel(backLabel ?? translated("HMC home"))
            }
        }
        .task { await keepCookieFresh() }
    }

    private func leave() {
        if let onBack { onBack() }
        else { goHome() }
    }

    /// The page was sent to the sign-in form: a new cookie, unless the app's own sign-in has ended.
    private func renewCookie() async -> Bool {
        do throws(HMError) {
            await WebCookie.set(try await session.client.accessGrant(), for: session.origin)
            return true
        } catch {
            if case .unauthenticated = error { session.expired() }
            return false
        }
    }

    /// Sets the cookie before the first load, then re-sets it a minute before each expiry until
    /// the view goes away (the task is cancelled with it).
    private func keepCookieFresh() async {
        while !Task.isCancelled {
            do {
                let grant = try await session.client.accessGrant()
                await WebCookie.set(grant, for: session.origin)
                ready = true
                let wait = max(grant.expires.timeIntervalSinceNow - 60, 15)
                try await Task.sleep(for: .seconds(wait))
            } catch is CancellationError {
                return
            } catch let e as HMError {
                if case .unauthenticated = e { session.expired(); return }
                if !ready { error = SignInView.message(e); return }
                try? await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
        }
    }
}

/// A WKWebView kept to HMC's origin: a link elsewhere opens in Safari, where the cookie is not.
private struct WebView: UIViewRepresentable {
    let title: String
    let url: URL
    let origin: URL
    let activity: ClientActivity
    let reuseWebView: Bool
    let bars: WebBars
    @Environment(\.dynamicTypeSize) private var typeSize
    let renew: () async -> Bool
    let goHome: () -> Void
    let drawn: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(root: url, origin: origin, activity: activity, renew: renew, goHome: goHome) }

    func makeUIView(context: Context) -> WKWebView {
        if reuseWebView, let kept = WebPool.take(url) {
            kept.removeFromSuperview()
            WebActivity.install(in: kept.configuration.userContentController, origin: origin, activity: activity, includeScript: false)
            kept.navigationDelegate = context.coordinator
            context.coordinator.presentation.bind(kept)
            context.coordinator.installBackEdge(kept)
            kept.configuration.userContentController.removeScriptMessageHandler(forName: WebBars.handler, contentWorld: .page)
            bars.view = kept
            bars.install(in: kept.configuration.userContentController, origin: origin)
            kept.evaluateJavaScript(WebBars.script(hides: bars.hides))
            context.coordinator.watchDrawing(kept, drawn)
            return kept
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        // HMC and <hm-bar> draw no bar of their own for this token (HMC#269): the native bar is
        // the only chrome, instead of two headers one above the other. Stays HMobile although the
        // app shows as HMC: HMC matches this token, and a person never sees it.
        config.applicationNameForUserAgent = "HMobile/\(Build.version)"
        weak var shown: WKWebView?
        WebShare.install(in: config.userContentController, origin: origin) { shown }
        WebHaptic.install(in: config.userContentController, origin: origin)
        bars.install(in: config.userContentController, origin: origin)
        WebActivity.install(in: config.userContentController, origin: origin, activity: activity)
        config.userContentController.addUserScript(WebLanguage.script(origin))
        config.userContentController.addUserScript(noZoom)
        config.userContentController.addUserScript(phoneTheme)
        if url.path().hasPrefix("/_hmc/") {
            config.userContentController.addUserScript(titleOnce)
            config.userContentController.addUserScript(WKUserScript(source: WebText.script(WebText.percent(typeSize)),
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if !url.path().hasPrefix("/_hmc/"), let screen = url.fragment() { config.userContentController.addUserScript(opensOn(screen)) }
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.bouncesZoom = false
        shown = view
        bars.view = view
        view.navigationDelegate = context.coordinator
        context.coordinator.presentation.bind(view)
        context.coordinator.installBackEdge(view)
        view.allowsBackForwardNavigationGestures = true
        let cachePolicy: URLRequest.CachePolicy = reuseWebView ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData
        view.load(WebLanguage.asking(URLRequest(url: url, cachePolicy: cachePolicy), origin))
        context.coordinator.watchDrawing(view, drawn)
        if reuseWebView { WebPool.keep(view, for: url) }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) { size(view, context.coordinator) }

    /// HMC's own pages follow the phone's text size, as the native screens beside them do
    /// (HMC#768). An app's page keeps its own: its layout has not been tried at another one.
    private func size(_ view: WKWebView, _ coordinator: Coordinator) {
        guard url.path().hasPrefix("/_hmc/") else { return }
        let percent = WebText.percent(typeSize)
        guard coordinator.textPercent != percent else { return }
        coordinator.textPercent = percent
        view.evaluateJavaScript(WebText.script(percent))
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.presentation.unbind(view)
        coordinator.stopWatching()
    }

    /// No page zoom (it "makes the whole native look go away"; hmkit
    /// design/style.md says the same for the web). WKWebView honours the viewport's limits, unlike
    /// Safari, so the page's pinch reaches its own script instead: hmedia uses it for columns.
    private var noZoom: WKUserScript {
        let js = """
        (function () {
          var m = document.querySelector('meta[name=viewport]');
          if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
          var c = (m.content || 'width=device-width, initial-scale=1').split(',')
            .map(function (s) { return s.trim(); })
            .filter(function (s) { return s && !/^(maximum-scale|minimum-scale|user-scalable)=/.test(s); });
          m.content = c.concat(['minimum-scale=1', 'maximum-scale=1', 'user-scalable=no']).join(', ');
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    /// HMFoto's web starts on its timeline whatever fragment it was opened with, and follows a
    /// fragment set later. So its first own step is replaced with the screen asked for, which
    /// also leaves no timeline behind Back. A page that honours the fragment is not changed.
    private func opensOn(_ screen: String) -> WKUserScript {
        let js = """
        (function () {
          var want = '#' + \(WebView.quoted(screen)), push = history.pushState;
          if (location.hash !== want) return;
          history.pushState = function (state, title, url) {
            history.pushState = push;
            history.replaceState(state, title, url);
            setTimeout(function () { if (location.hash !== want) location.replace(want); }, 0);
          };
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
    private static func quoted(_ s: String) -> String {
        (try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "''"
    }

    /// HMC's page heads itself with the words the header above it already says (hmobile#511): the heading stays
    /// for VoiceOver and is not drawn. A page reached from here, with a heading of its own, keeps it. The account
    /// page heads itself Account, which is the native screen it was opened from.
    /// HMC's pages read themselves again every 30 seconds and put a new heading in, so it is looked at each time.
    private var titleOnce: WKUserScript {
        let words = (try? JSONEncoder().encode([title])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let js = """
        (function () {
          var main = document.querySelector('main'), said = \(words)[0];
          if (!main || !said) return;
          function once() {
            var h = main.querySelector('h1');
            if (!h || (h.textContent.trim().toLowerCase() !== said.trim().toLowerCase() && location.pathname !== '/_hmc/account')) return;
            h.style.cssText = 'position:absolute;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;clip-path:inset(50%);white-space:nowrap';
          }
          once();
          new MutationObserver(once).observe(main, { childList: true });
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }

    /// Keep mounted pages in the device's light or dark appearance.
    private var phoneTheme: WKUserScript {
        let js = """
        (function () {
          var root = document.documentElement, q = window.matchMedia('(prefers-color-scheme: dark)');
          function apply() {
            var want = q.matches ? 'dark' : 'light';
            if (root.getAttribute('data-theme') !== want) root.setAttribute('data-theme', want);
          }
          apply();
          q.addEventListener('change', apply);
          new MutationObserver(apply).observe(root, { attributes: true, attributeFilter: ['data-theme'] });
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// Own only the left edge, leaving WebKit's forward gesture and content interaction intact.
    private final class HistoryEdge: UIScreenEdgePanGestureRecognizer {
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { true }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, UIGestureRecognizerDelegate {
        let origin: URL
        let activity: ClientActivity
        let goHome: () -> Void
        private let renew: () async -> Bool
        /// When the cookie was last renewed for the sign-in form: a server that refuses the new one
        /// too would send the page round for ever.
        private var renewed: Date?
        private var formWrite = false
        /// The text size shown now; the page's own script holds the one it was opened with.
        var textPercent: Int?
        let presentation: WebPresentation
        private weak var webView: WKWebView?
        /// The address this screen was opened for, and the last one it showed.
        private let root: URL
        private var last: URL?
        private var address: NSKeyValueObservation?
        init(root: URL, origin: URL, activity: ClientActivity, renew: @escaping () async -> Bool, goHome: @escaping () -> Void) {
            self.root = root; self.origin = origin; self.activity = activity; self.renew = renew; self.goHome = goHome
            presentation = WebPresentation(origin: origin)
        }
        private var drawing: Task<Void, Never>?
        /// Calls `drawn` once the page has a word or a picture to show. A page that finished loading and
        /// still shows neither after five seconds has none.
        func watchDrawing(_ view: WKWebView, _ drawn: @escaping () -> Void) {
            drawing?.cancel()
            drawing = Task { [weak view] in
                var idle = 0
                while !Task.isCancelled, let view, idle < 40 {
                    if (try? await view.evaluateJavaScript(Self.shows)) as? Bool == true { break }
                    idle = view.isLoading ? 0 : idle + 1
                    try? await Task.sleep(for: .milliseconds(125))
                }
                if !Task.isCancelled { drawn() }
            }
        }
        private static let shows = """
        (function () {
          var b = document.body;
          if (!b) return false;
          if (b.innerText.trim()) return true;
          return Array.from(document.querySelectorAll('img,canvas,svg,video,input,button,iframe')).some(function (e) { var r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; });
        })()
        """

        func installBackEdge(_ view: WKWebView) {
            webView = view
            // A pooled view can outlive its former coordinator. Never leave duplicate Back handlers.
            for gesture in view.gestureRecognizers ?? [] where gesture is HistoryEdge {
                view.removeGestureRecognizer(gesture)
            }
            let edge = HistoryEdge(target: self, action: #selector(back(_:)))
            edge.edges = .left
            edge.maximumNumberOfTouches = 1
            edge.delegate = self
            view.addGestureRecognizer(edge)
            last = view.url
            // A page's script can change the address without a navigation to decide on.
            address = view.observe(\.url, options: [.new]) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = view.url else { return }
                    if self.leadsToLauncher(url) { self.leaveLauncher(view) } else { self.last = url }
                }
            }
        }
        func stopWatching() { address = nil }

        /// The app has its own Home, so HMC's web launcher never shows inside a page: under the
        /// title System it reads as the start screen (hmobile#459). HMC's Audit and Web access
        /// lead Back there (HMC#768).
        private func leadsToLauncher(_ url: URL) -> Bool {
            WebActivity.sameOrigin(url, origin) && WebPool.isLauncher(url) && !WebPool.isLauncher(root)
        }
        /// From a page deeper inside HMC's own pages: up to the one this screen was opened for,
        /// as the person left it. From that one, or from an app: the way out of the screen.
        private func leaveLauncher(_ view: WKWebView) {
            guard root.path().hasPrefix("/_hmc/"), let last, last.path() != root.path() else { return goHome() }
            self.last = root
            if let item = view.backForwardList.backList.last(where: { $0.url.path() == root.path() }) { view.go(to: item) }
            else { view.load(WebLanguage.asking(URLRequest(url: root), origin)) }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let webView, let edge = gestureRecognizer as? UIScreenEdgePanGestureRecognizer else { return false }
            let velocity = edge.velocity(in: webView)
            return velocity.x > abs(velocity.y)
        }
        @objc private func back(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard gesture.state == .ended, let webView else { return }
            let distance = gesture.translation(in: webView).x
            if distance >= webView.bounds.width * 0.3 || gesture.velocity(in: webView).x > 600 {
                if webView.canGoBack { webView.goBack() }
                else { goHome() }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let target = action.request.url else { return .cancel }
            if action.targetFrame?.isMainFrame == true, leadsToLauncher(target) { leaveLauncher(webView); return .cancel }
            if action.targetFrame?.isMainFrame == true, SignInForm.isForm(target), WebActivity.sameOrigin(target, origin),
               renewed.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
                renewed = Date()
                guard await renew() else { return .allow }
                webView.load(WebLanguage.asking(URLRequest(url: SignInForm.next(target, origin: origin) ?? root,
                                                              cachePolicy: .reloadIgnoringLocalCacheData), origin))
                return .cancel
            }
            if action.targetFrame?.isMainFrame ?? true {
                if WebActivity.mutation(action.request.httpMethod), WebActivity.sameOrigin(target, origin) { formWrite = true }
                else if action.navigationType != .other { formWrite = false }
            }
            if ["about", "blob", "data"].contains(target.scheme ?? "") {
                if action.shouldPerformDownload { return presentation.owns(action.sourceFrame) ? .download : .cancel }
                return .allow
            }
            if target.scheme == origin.scheme && target.host() == origin.host() && target.port == origin.port {
                if action.shouldPerformDownload { return .download }
                if let again = WebLanguage.again(action, from: webView.url, origin: origin) { webView.load(again); return .cancel }
                return .allow
            }
            if action.targetFrame?.isMainFrame ?? true {
                await UIApplication.shared.open(target)
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard response.isForMainFrame else { return .allow }
            if formWrite {
                formWrite = false
                if let http = response.response as? HTTPURLResponse, (200..<400).contains(http.statusCode),
                   let url = http.url, WebActivity.sameOrigin(url, origin) { await activity.noteSuccessfulWrite() }
            }
            return response.canShowMIMEType ? .allow : .download
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let textPercent { webView.evaluateJavaScript(WebText.script(textPercent)) }
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { formWrite = false }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { formWrite = false }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            presentation.begin(download)
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            presentation.begin(download)
        }
    }
}
