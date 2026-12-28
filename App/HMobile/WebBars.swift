import HMSDK
import SwiftUI
import WebKit

/// The shared bars of a web page (hmkit ui/bars.py), as the page itself drew them. A page that has them needs no
/// native bar above it; inside a native section it is the other way round: the page's own are hidden, and what they
/// held (the line under the name, the options, the corner's menu) is drawn by the native ones. So a section that
/// stays a web page is one version of that screen and loses nothing.
@Observable @MainActor final class WebBars {
    struct Row: Identifiable, Equatable {
        let id: Int, text: String, on: Bool, rule: Bool
    }
    struct Page: Equatable {
        var context = "", back = false, dot = false, options: [Row] = [], corner: [Row] = [], label = ""
        /// The page is a search: its field's prompt, drawn by the native page in its place (hmobile#515).
        var find: String?
    }
    private(set) var page: Page?
    /// Hides the page's own bars, for a page inside native ones.
    @ObservationIgnored let hides: Bool
    @ObservationIgnored let state = FloatingState()
    @ObservationIgnored weak var view: WKWebView?
    init(hides: Bool) { self.hides = hides }

    func press(_ menu: String, _ row: Int) { view?.evaluateJavaScript("window.hmNative && hmNative.press('\(menu)', \(row))") }
    func find(_ words: String) {
        guard let quoted = (try? JSONEncoder().encode(words)).flatMap({ String(data: $0, encoding: .utf8) }) else { return }
        view?.evaluateJavaScript("window.hmNative && hmNative.find(\(quoted))")
    }
    func back() { view?.evaluateJavaScript("window.hmNative && hmNative.back()") }

    fileprivate func take(_ body: [String: Any]) {
        if let y = body["y"] as? Double { state.moved(y, date: nil); return }
        guard body["bars"] as? Bool == true else { page = nil; return }
        func rows(_ key: String) -> [Row] {
            (body[key] as? [[String: Any]] ?? []).enumerated().map { i, r in
                Row(id: i, text: r["text"] as? String ?? "", on: r["on"] as? Bool ?? false, rule: r["rule"] as? Bool ?? false)
            }
        }
        let next = Page(context: body["context"] as? String ?? "", back: body["back"] as? Bool ?? false, dot: body["dot"] as? Bool ?? false,
                        options: rows("options"), corner: rows("corner"), label: body["label"] as? String ?? "", find: body["find"] as? String)
        if next != page { page = next }
    }

    static let handler = "hmBarsPage"
    func install(in content: WKUserContentController, origin: URL) {
        content.add(Bridge(bars: self, origin: origin), contentWorld: .page, name: Self.handler)
        content.addUserScript(WKUserScript(source: Self.script(hides: hides), injectionTime: .atDocumentEnd, forMainFrameOnly: true))
    }

    /// Reads the page's bars and says so again when they change. A press is the page's own link or button.
    static func script(hides: Bool) -> String {
        """
        (function () {
          var post = function (m) { window.webkit.messageHandlers.\(handler).postMessage(m); };
          var start = function () {
          var top = document.querySelector('header.top'), row = top && top.querySelector('.toprow');
          if (!row) return false;
          var menus = { options: function () { return row.querySelector('details.hdr-menu:not(.acct):not(.corner)'); },
                        corner: function () { return row.querySelector('.corner'); } };
          var items = function (name) {
            var m = menus[name](); if (!m) return [];
            return m.matches('details') ? [].slice.call(m.querySelectorAll('[role^=menuitem]')).filter(function (e) { return !e.hidden; }) : [m];
          };
          var find = row.querySelector('form.find[data-open] [type=search]');
          var read = function () {
            var line = function (name) { return items(name).map(function (e) {
              var b = e.previousElementSibling;
              return { text: (e.textContent.trim() || e.getAttribute('aria-label') || ''), on: e.getAttribute('aria-checked') === 'true', rule: !!b && b.tagName === 'HR' }; }); };
            var back = row.querySelector('.back'), c = document.getElementById('context'), h = row.querySelector('.name h1'), k = menus.corner(), o = menus.options();
            post({ bars: true, back: !!back, context: back && h ? h.textContent.trim() : c ? c.textContent.trim() : '',
                   dot: !!(o && o.querySelector('.dot')), options: line('options'), corner: line('corner'),
                   find: find ? (find.getAttribute('aria-label') || find.placeholder || '') : null,
                   label: k ? ((k.querySelector('summary') || k).getAttribute('aria-label') || '') : '' });
          };
          window.hmNative = {
            press: function (name, i) { var e = items(name)[i]; if (e) e.click(); },
            // As typed there: the page's own script asks and swaps the results in.
            find: function (q) { if (!find) return; find.value = q; if (!q) { find.form.submit(); } else { find.dispatchEvent(new Event('input', { bubbles: true })); } },
            back: function () { var e = row.querySelector('.back'); if (e) e.click(); }
          };
          if (\(hides)) {
            // Set on the element: the apps' content policy refuses a style sheet of ours.
            top.style.setProperty('display', 'none', 'important');
            var last = -1;
            addEventListener('scroll', function () { var y = Math.round(scrollY / 16) * 16; if (y !== last) { last = y; post({ y: y }); } }, { passive: true });
          }
          read();
          new MutationObserver(read).observe(top, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ['aria-checked', 'hidden'] });
          addEventListener('pageshow', function (e) { if (e.persisted) read(); });
          return true;
          };
          if (start()) return;
          post({ bars: false });
          // A page that its script draws (HMTree) has its header a moment later.
          var late = new MutationObserver(function () { if (start()) late.disconnect(); });
          late.observe(document.documentElement, { subtree: true, childList: true });
          setTimeout(function () { late.disconnect(); }, 15000);
        })();
        """
    }

    private final class Bridge: NSObject, WKScriptMessageHandler {
        weak var bars: WebBars?
        let origin: URL
        init(bars: WebBars, origin: URL) { (self.bars, self.origin) = (bars, origin) }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            let from = message.frameInfo.securityOrigin
            guard message.frameInfo.isMainFrame, from.host == origin.host(), from.protocol == origin.scheme,
                  let body = message.body as? [String: Any] else { return }
            bars?.take(body)
        }
    }
}

/// A menu's rows as the page has them, with its lines between.
struct WebBarRows: View {
    let bars: WebBars
    let menu: String
    let rows: [WebBars.Row]
    var body: some View {
        ForEach(rows) { row in
            if row.rule { Divider() }
            if row.on {
                Button { bars.press(menu, row.id) } label: { Label(row.text, systemImage: "checkmark") }
            } else {
                Button(row.text) { bars.press(menu, row.id) }
            }
        }
    }
}

/// One section of an app that is the web's own page, under the app's native bars.
struct WebSection: View {
    let host: FloatingHost
    let url: URL
    let title: String
    var search: (() -> Void)?
    var left: (() -> Void)?
    @State private var bars = WebBars(hides: true)
    @Environment(\.commonTools) private var common

    var body: some View {
        let page = bars.page
        WebAppView(title: host.title, url: url, reuseWebView: false, bars: bars)
            .background(Theme.bg.ignoresSafeArea())
            .modifier(FloatingBars(host: host, state: bars.state, subtitle: page.map { $0.context.isEmpty ? title : $0.context } ?? title,
                                   overPictures: false, ruled: true, searchElsewhere: search,
                                   strip: host.strip, corner: Self.corner(bars, host, common), hasOptions: page?.options.isEmpty == false,
                                   filtered: page?.dot == true, back: page?.back == true ? { bars.back() } : nil) {
                if let page { WebBarRows(bars: bars, menu: "options", rows: page.options) }
            })
            .onDisappear { left?() }
    }

    /// The page's one action as its own button; else a menu with its actions, or the app's.
    static func corner(_ bars: WebBars, _ host: FloatingHost, _ common: @escaping @MainActor () -> AnyView) -> AnyView {
        let page = bars.page
        guard let page, page.corner.count == 1 else {
            return AnyView(Menu {
                // The page's own actions stand for the app's; what every app has follows.
                if let page, !page.corner.isEmpty { Section { WebBarRows(bars: bars, menu: "corner", rows: page.corner) }; common() } else { host.tools() }
            } label: { FloatingIcon(label: "Tools", symbol: "wrench.and.screwdriver", size: 50) }
                .menuOrder(.fixed).tint(.primary).accessibilityIdentifier("photo-tools"))
        }
        return AnyView(Button { bars.press("corner", 0) } label: { FloatingIcon(label: LocalizedStringKey(page.label), symbol: "plus", size: 50) }
            .accessibilityIdentifier("photo-create"))
    }
}

extension EnvironmentValues {
    /// Ask AI, the web and the help, which every app's tools end with.
    @Entry var commonTools: @MainActor () -> AnyView = { AnyView(EmptyView()) }
}

/// The app's tools over Search, for a section with nothing of its own to put there.
struct ToolsCorner: View {
    let host: FloatingHost
    var body: some View {
        Menu { host.tools() } label: { FloatingIcon(label: "Tools", symbol: "wrench.and.screwdriver", size: 50) }
            .menuOrder(.fixed).tint(.primary).accessibilityIdentifier("photo-tools")
    }
}

/// What the sections are about, under the header (hmkit design/maui.md, P10). One is nothing to switch between.
struct SubjectStrip: View {
    struct Subject: Identifiable, Equatable { let id: String, title: String; var count = 0 }
    let subjects: [Subject]
    let current: String?
    let label: LocalizedStringKey
    let pick: (String) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(subjects) { s in
                        let on = s.id == current
                        Button { pick(s.id) } label: {
                            HStack(spacing: 6) {
                                Text(s.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                if s.count > 0 { Text(s.count, format: .number).font(.caption.weight(.semibold)).monospacedDigit() }
                            }
                            .foregroundStyle(on ? Theme.accentText : Theme.muted)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .background(on ? Theme.raised : .clear)
                            .overlay(alignment: .bottom) { if on { Rectangle().fill(Theme.accentText).frame(height: 3) } }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).id(s.id)
                        .accessibilityLabel(s.title).accessibilityValue(s.count > 0 ? Text("\(s.count) new") : Text(""))
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("hm.subject." + s.id)
                    }
                }
            }
            .onAppear { if let current { proxy.scrollTo(current) } }
            .onChange(of: current) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
        }
        .frame(height: 44)
        .accessibilityElement(children: .contain).accessibilityLabel(Text(label))
        .accessibilityIdentifier("hm.subjects")
    }
}
