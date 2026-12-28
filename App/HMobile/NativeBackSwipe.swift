import SwiftUI
import UIKit

/// Keep UIKit's interactive edge transition when a page replaces Back with the HMC mark.
/// A web page disables native pops and routes its edge through page history, then Home.
struct NativeBackSwipe: UIViewControllerRepresentable {
    var enabled = true

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.enabled = enabled
        controller.install()
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var enabled = true
        private weak var installed: UIGestureRecognizer?
        private weak var previous: (any UIGestureRecognizerDelegate)?
        private weak var contentPop: UIGestureRecognizer?
        private weak var previousContent: (any UIGestureRecognizerDelegate)?
        private var contentWasEnabled = true
        private weak var host: UIViewController?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
            // SwiftUI may finish configuring its hidden Back item after this child appears.
            DispatchQueue.main.async { [weak self] in self?.install() }
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restore()
        }

        func install() {
            guard isViewLoaded, view.window != nil, let navigationController,
                  let gesture = navigationController.interactivePopGestureRecognizer else { return }
            var page: UIViewController = self
            while let parent = page.parent, parent !== navigationController { page = parent }
            guard navigationController.topViewController === page else { return }
            if installed !== gesture { restore(); installed = gesture }
            if gesture.delegate !== self {
                // SwiftUI can mount a replacement before dismantling the outgoing bridge.
                if let outgoing = gesture.delegate as? Controller { previous = outgoing.previous }
                else { previous = gesture.delegate }
            }
            host = page
            gesture.delegate = self
            // Web pages route the edge themselves, including at the history boundary.
            gesture.isEnabled = enabled
            if #available(iOS 26, *), let content = navigationController.interactiveContentPopGestureRecognizer {
                contentPop = content
                if content.delegate !== self {
                    if let outgoing = content.delegate as? Controller {
                        previousContent = outgoing.previousContent
                        contentWasEnabled = outgoing.contentWasEnabled
                    } else {
                        previousContent = content.delegate
                        contentWasEnabled = content.isEnabled
                    }
                }
                // These hidden-Back roots add edge Back only. Content pans remain with the app.
                content.delegate = self
                content.isEnabled = enabled ? contentWasEnabled : false
            }
        }

        func restore() {
            if let installed, installed.delegate === self {
                installed.delegate = previous
                installed.isEnabled = true
            }
            if let contentPop, contentPop.delegate === self {
                contentPop.delegate = previousContent
                if !contentPop.isEnabled { contentPop.isEnabled = contentWasEnabled }
            }
            installed = nil; previous = nil; host = nil
            contentPop = nil; previousContent = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === installed, enabled, gestureRecognizer.numberOfTouches <= 1,
                  let navigationController, navigationController.viewControllers.count > 1,
                  navigationController.topViewController === host,
                  navigationController.transitionCoordinator == nil,
                  navigationController.presentedViewController == nil,
                  host?.presentedViewController == nil else { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // A scroll canvas must wait for the screen edge to fail, as it does with visible Back.
            gestureRecognizer === installed && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

private struct PaperPageBack: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationBarBackButtonHidden(true)
            .background { NativeBackSwipe().frame(width: 0, height: 0) }
            .toolbar {
                PaperHeaderItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 20, weight: .medium))
                            .frame(width: PaperHeader.target, height: PaperHeader.target)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Back")
                }
            }
    }
}

extension View {
    func paperPageTitle(_ title: Text) -> some View {
        paperHeaderTitle(title).modifier(PaperPageBack())
    }

    func paperPageTitle(_ title: LocalizedStringKey) -> some View {
        paperPageTitle(Text(title))
    }

    @_disfavoredOverload
    func paperPageTitle<S: StringProtocol>(_ title: S) -> some View {
        paperPageTitle(Text(title))
    }
}
