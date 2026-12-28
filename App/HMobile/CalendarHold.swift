import SwiftUI
import UIKit

/// The sideways swipe of Month and Year, beside their list's own vertical pan.
struct CalendarScrollGestures: UIViewRepresentable {
    struct Paging {
        let changed: (CGFloat, CGFloat) -> Void
        let finished: (Int?, CGFloat) -> Void
    }

    let step: (Int) -> Void
    var paging: Paging?

    func makeUIView(context: Context) -> Tracker { Tracker() }
    func updateUIView(_ view: Tracker, context: Context) {
        view.step = step
        view.paging = paging
        view.install()
    }
    static func dismantleUIView(_ view: Tracker, coordinator: ()) { view.uninstall() }

    final class Tracker: UIView, UIGestureRecognizerDelegate {
        var step: ((Int) -> Void)?
        var paging: Paging?
        private weak var scroll: UIScrollView?
        private lazy var swipe: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(receiveSwipe))
            gesture.maximumNumberOfTouches = 1
            gesture.delegate = self
            return gesture
        }()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false; isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToSuperview() { super.didMoveToSuperview(); install() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { uninstall() }
            else { install(); DispatchQueue.main.async { [weak self] in self?.install() } }
        }
        func install() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let found = view as? UIScrollView {
                    if found !== scroll {
                        uninstall()
                        scroll = found
                        found.addGestureRecognizer(swipe)
                    }
                    return
                }
                ancestor = view.superview
            }
        }
        func uninstall() {
            scroll?.removeGestureRecognizer(swipe)
            scroll = nil
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // Leave leading-edge navigation to the system.
            guard let window, gestureRecognizer === swipe else { return true }
            return touch.location(in: window).x > 24
        }
        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === swipe {
                let velocity = swipe.velocity(in: self)
                return abs(velocity.x) > 1.5 * abs(velocity.y)
            }
            return false
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other === scroll?.panGestureRecognizer
        }
        @objc private func receiveSwipe(_ gesture: UIPanGestureRecognizer) {
            guard let scroll else { return }
            let movement = gesture.translation(in: window)
            let width = scroll.bounds.width
            let direction = movement.x < 0 ? 1 : -1
            let completed = abs(movement.x) >= 55 && abs(movement.x) > 1.5 * abs(movement.y)
            switch gesture.state {
            case .began:
                paging?.changed(movement.x, width)
            case .changed:
                paging?.changed(movement.x, width)
            case .ended:
                if let paging { paging.finished(completed ? direction : nil, width) }
                else if completed { step?(direction) }
            case .cancelled, .failed:
                paging?.finished(nil, width)
            default: break
            }
        }
    }
}
