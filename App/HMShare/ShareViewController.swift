import HMSDK
import SwiftUI
import UIKit

/// Nothing leaves the extension until the person chooses a destination and presses Send.
final class ShareViewController: UIViewController {
    private static let transport: URLSessionTransport = {
        #if DEBUG && targetEnvironment(simulator)
        // A loopback probe can verify the multipart request independently of Simulator background scheduling.
        if let origin = Shared.origin, origin.host() == "127.0.0.1",
           Shared.defaults.string(forKey: "hmShareProbeOrigin") == origin.absoluteString {
            return URLSessionTransport(identifier: nil)
        }
        #endif
        return URLSessionTransport(identifier: Shared.shareSession, sharedContainer: Shared.appGroup)
    }()
    private let model = ShareModel(transport: ShareViewController.transport, defaults: Shared.defaults,
                                        partsAbove: { Shared.defaults.object(forKey: Shared.partsAboveKey) as? Int })

    override func viewDidLoad() {
        super.viewDidLoad()
        Shared.useLanguage()
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }.environment(\.locale, EuropeanFormat.locale()))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        Task {
            guard Shared.container != nil else { model.stop(translated("HMC's shared storage is missing.")); return }
            guard let origin = Shared.origin, let user = Shared.lastUser, !user.isEmpty else {
                model.stop(translated("Open HMC and sign in first.")); return
            }
            await model.prepare(providers, client: Shared.client(origin),
                                directory: Shared.queueDirectory(origin: origin, user: user), user: user) {
                Shared.origin == origin && Shared.lastUser == user
            }
        }
    }
}
