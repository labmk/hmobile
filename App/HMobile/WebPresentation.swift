import HMSDK
import UIKit
import HMSDK
import WebKit

/// Browser UI for mounted pages. The coordinator binds this on every pooled-view take.
/// Pending WebKit replies and temporary downloads must finish when the screen leaves.
@MainActor
final class WebPresentation: NSObject, WKUIDelegate, WKDownloadDelegate, UIPopoverPresentationControllerDelegate {
    let origin: URL
    private weak var view: WKWebView?
    private weak var dialog: UIAlertController?
    private var reply: (@MainActor @Sendable (String?) -> Void)?
    private var active: [ObjectIdentifier: WKDownload] = [:]
    private var files: [ObjectIdentifier: URL] = [:]
    private var completed: [URL] = []
    private var sharing: UIActivityViewController?
    private var sharedURL: URL?
    private var directories = Set<URL>()

    init(origin: URL) { self.origin = origin }
    func bind(_ view: WKWebView) { self.view = view; view.uiDelegate = self }

    func unbind(_ view: WKWebView) {
        guard self.view === view else { return }
        self.view = nil
        if view.uiDelegate === self { view.uiDelegate = nil }
        let pending = reply; reply = nil
        dialog?.dismiss(animated: false); dialog = nil
        pending?(nil)
        sharing?.dismiss(animated: false); sharing = nil; sharedURL = nil
        for download in active.values { download.delegate = nil; download.cancel() { _ in } }
        active.removeAll(); files.removeAll(); completed.removeAll()
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
    }

    func owns(_ frame: WKFrameInfo) -> Bool {
        let s = frame.securityOrigin
        return s.protocol == origin.scheme && s.host == origin.host() && s.port == (origin.port ?? 0)
    }
    private func owns(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == origin.scheme && url.host() == origin.host() && url.port == origin.port
    }
    private var presenter: UIViewController? {
        guard let view, view.window != nil else { return nil }
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        show(message, frame: frame, cancel: false) { _ in completionHandler() }
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        show(message, frame: frame) { completionHandler($0 != nil) }
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        show(prompt, frame: frame, input: defaultText ?? "", completion: completionHandler)
    }
    private func show(_ message: String, frame: WKFrameInfo, cancel: Bool = true,
                      input: String? = nil, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        guard owns(frame), reply == nil, sharing == nil, let presenter,
              !(presenter is UIAlertController) else { completion(nil); return }
        let alert = UIAlertController(title: origin.host(), message: message, preferredStyle: .alert)
        if let input { alert.addTextField { $0.text = input; $0.autocapitalizationType = .none; $0.autocorrectionType = .no } }
        reply = completion
        dialog = alert
        if cancel { alert.addAction(UIAlertAction(title: translated("Cancel"), style: .cancel) { [weak self] _ in self?.answer(nil) }) }
        alert.addAction(UIAlertAction(title: translated("OK"), style: .default) { [weak self, weak alert] _ in
            self?.answer(alert?.textFields?.first?.text ?? "")
        })
        presenter.present(alert, animated: true)
    }
    private func answer(_ value: String?) {
        let pending = reply; reply = nil
        let alert = dialog; dialog = nil
        // Reply after dismissal so sequential JavaScript dialogs can present the next one.
        if let alert {
            alert.dismiss(animated: true) { [weak self] in pending?(value); self?.presentNext() }
        } else { pending?(value); presentNext() }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, owns(action.sourceFrame), owns(action.request.url) { webView.load(action.request) }
        return nil // external windows are handled once by the navigation policy
    }

    func begin(_ download: WKDownload) {
        active[ObjectIdentifier(download)] = download
        download.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        guard view?.window != nil else { completionHandler(nil); return }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("web-download-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { completionHandler(nil); return }
        let name = (suggestedFilename as NSString).lastPathComponent
        let url = directory.appendingPathComponent(name.isEmpty || name == "." || name == ".." ? "download" : name)
        directories.insert(directory)
        files[ObjectIdentifier(download)] = url
        completionHandler(url)
    }
    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, decisionHandler: @escaping @MainActor @Sendable (WKDownload.RedirectPolicy) -> Void) {
        decisionHandler(owns(request.url) ? .allow : .cancel)
    }
    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        active[key] = nil
        if let url = files.removeValue(forKey: key) { completed.append(url) }
        presentNext()
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        active[key] = nil
        if let url = files.removeValue(forKey: key) { remove(url) }
        guard let presenter, !(presenter is UIAlertController), sharing == nil else { return }
        let alert = UIAlertController(title: translated("Download failed"), message: translated("Try downloading the file again."), preferredStyle: .alert)
        dialog = alert
        alert.addAction(UIAlertAction(title: translated("OK"), style: .default) { [weak self, weak alert] _ in
            self?.dialog = nil
            alert?.dismiss(animated: true) { self?.presentNext() }
        })
        presenter.present(alert, animated: true)
    }
    private func presentNext() {
        guard sharing == nil, reply == nil, !completed.isEmpty, let view, let presenter,
              !(presenter is UIAlertController), !presenter.isBeingDismissed else { return }
        let url = completed.removeFirst()
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        sharing = sheet
        sharedURL = url
        sheet.completionWithItemsHandler = { [weak self, weak sheet] _, _, _, _ in
            sheet?.dismiss(animated: true) {
                if let sheet { self?.finishSharing(sheet) }
            }
        }
        presenter.present(sheet, animated: true)
        sheet.presentationController?.delegate = self
        sheet.popoverPresentationController?.delegate = self
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let sheet = presentationController.presentedViewController as? UIActivityViewController { finishSharing(sheet) }
    }
    func popoverPresentationControllerDidDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) {
        if let sheet = popoverPresentationController.presentedViewController as? UIActivityViewController { finishSharing(sheet) }
    }
    private func finishSharing(_ sheet: UIActivityViewController) {
        guard sharing === sheet else { return }
        if let url = sharedURL { remove(url) }
        sharedURL = nil; sharing = nil; presentNext()
    }
    private func remove(_ url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.removeItem(at: directory)
        directories.remove(directory)
    }
}
