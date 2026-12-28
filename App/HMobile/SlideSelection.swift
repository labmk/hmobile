import SwiftUI
import UIKit

/// A one-finger range gesture above the existing scrolling and two-finger pinch.
struct SlideSelection: UIViewRepresentable {
    enum Surface { case gallery, list }
    let surface: Surface
    let frames: TileFrames
    let order: [String]
    let selection: Binding<Set<String>>

    func makeUIView(context: Context) -> Marker { Marker() }

    func updateUIView(_ view: Marker, context: Context) {
        view.config = self
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) { view.detach() }

    final class Marker: UIView {
        var config: SlideSelection?
        private weak var attached: UIWindow?
        private lazy var gesture = SlideGesture(marker: self)

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== attached else { return }
            detach()
            attached = window
            window?.addGestureRecognizer(gesture)
        }

        func detach() {
            gesture.finish()
            attached?.removeGestureRecognizer(gesture)
            attached = nil
        }

        func item(at point: CGPoint, starting: Bool) -> String? {
            guard let config, bounds.contains(point) else { return nil }
            // List cells lay out inside the collection view, under the bars. Use
            // window coordinates to compare those frames with the visible overlay.
            let position = config.surface == .list ? convert(point, to: window) : point
            return config.frames.frames.first { _, frame in
                let visible = config.frames.display(frame)
                if starting && config.surface == .list {
                    // The entire row remains tap-selectable. Only its leading check circle starts a slide.
                    return CGRect(x: visible.minX, y: visible.minY,
                                  width: min(visible.width, 44), height: visible.height).contains(position)
                }
                return visible.contains(position)
            }?.key
        }
    }

    private final class SlideGesture: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var marker: Marker?
        private weak var scroll: UIScrollView?
        private weak var pausedPan: UIPanGestureRecognizer?
        private var finger: UITouch?
        private var origin = CGPoint.zero
        private var anchor: String?
        private var previousEnd: String?
        private var before: Set<String> = []
        private var selecting = true
        private var displayLink: CADisplayLink?
        private let feedback = UISelectionFeedbackGenerator()

        init(marker: Marker) {
            self.marker = marker
            super.init(target: nil, action: nil)
            delegate = self
            cancelsTouchesInView = true
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if finger != nil { return true }
            marker?.config?.frames.newSelectionTouch()
            guard let marker, marker.item(at: touch.location(in: marker), starting: true) != nil else { return false }
            var view = touch.view
            while let current = view {
                if let found = current as? UIScrollView {
                    scroll = found
                    return true
                }
                view = current.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }

        override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIScreenEdgePanGestureRecognizer)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard finger == nil, touches.count == 1, let touch = touches.first, let marker,
                  let id = marker.item(at: touch.location(in: marker), starting: true) else {
                end(cancelled: true)
                return
            }
            finger = touch
            origin = touch.location(in: marker)
            anchor = id
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let finger, touches.contains(finger), let marker, let config = marker.config,
                  let anchor else { return }
            let point = finger.location(in: marker)
            if state == .possible {
                let x = abs(point.x - origin.x), y = abs(point.y - origin.y)
                guard max(x, y) >= 9 else { return }
                let startsAcross = x > y
                guard startsAcross == (config.surface == .gallery) else { state = .failed; return }
                before = config.selection.wrappedValue
                selecting = !before.contains(anchor)
                feedback.prepare()
                config.frames.beginSlide()
                state = .began
                if let scroll {
                    scroll.setContentOffset(scroll.contentOffset, animated: false)
                    let pan = scroll.panGestureRecognizer
                    if pan.isEnabled {
                        // A vertical gallery swipe can already be scrolling. Suspend the pan
                        // only after the direction of this input has claimed a selection slide.
                        pausedPan = pan
                        pan.isEnabled = false
                    }
                }
                apply(anchor)
                let link = CADisplayLink(target: self, selector: #selector(scrollAtEdge))
                displayLink = link
                link.add(to: .main, forMode: .common)
            }
            if state == .began || state == .changed {
                if let id = marker.item(at: point, starting: false) { apply(id) }
                state = .changed
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(cancelled: false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(cancelled: true) }

        private func end(cancelled: Bool) {
            let recognized = state == .began || state == .changed
            finish()
            state = recognized ? (cancelled ? .cancelled : .ended) : .failed
        }

        override func reset() {
            super.reset()
            finish()
        }

        func finish() {
            marker?.config?.frames.endSlide()
            displayLink?.invalidate()
            displayLink = nil
            finger = nil
            anchor = nil
            previousEnd = nil
            before.removeAll()
            pausedPan?.isEnabled = true
            pausedPan = nil
            scroll = nil
        }

        private func apply(_ end: String) {
            guard end != previousEnd, let config = marker?.config, let anchor,
                  let from = config.order.firstIndex(of: anchor), let to = config.order.firstIndex(of: end) else { return }
            previousEnd = end
            let range = config.order[min(from, to)...max(from, to)]
            let updated = selecting ? before.union(range) : before.subtracting(range)
            if updated != config.selection.wrappedValue { config.selection.wrappedValue = updated }
            feedback.selectionChanged()
        }

        @objc private func scrollAtEdge(_ link: CADisplayLink) {
            guard let finger, let marker, let scroll else { return }
            let point = finger.location(in: marker)
            let edge = min(58, marker.bounds.height / 3)
            guard edge > 0 else { return }
            let nearTop = max(0, edge - point.y)
            let nearBottom = max(0, point.y - (marker.bounds.height - edge))
            let speed = max(-1, min(1, (nearBottom - nearTop) / edge)) * 550
            guard speed != 0 else { return }

            let sample = CGPoint(x: point.x, y: min(max(point.y, 1), marker.bounds.height - 1))
            if let id = marker.item(at: sample, starting: false) { apply(id) }
            let inset = scroll.adjustedContentInset
            let top = -inset.top
            let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + inset.bottom)
            var offset = scroll.contentOffset
            let target = min(bottom, max(top, offset.y + speed * (link.targetTimestamp - link.timestamp)))
            guard target != offset.y else { return }
            offset.y = target
            scroll.setContentOffset(offset, animated: false)
        }
    }
}
