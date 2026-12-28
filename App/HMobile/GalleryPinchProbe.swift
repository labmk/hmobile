import SwiftUI
import UIKit

// Opt-in Debug instrumentation for #105. The passive recognizer cannot recognize, prevent,
// or be prevented by another recognizer. The production gesture implementation is untouched.
#if DEBUG
@MainActor final class GalleryHeldProbe: ObservableObject {
    static let shared = GalleryHeldProbe()
    @Published var id: String?
}

@MainActor final class GalleryPinchProbe: ObservableObject {
    static let shared = GalleryPinchProbe()
    static let callbackInstrumentationAvailable = true
    @Published private(set) var json = "{}"
    private var fields: [String: Any] = ["columns": 0, "rawSerial": 0, "peakTouches": 0,
        "callbacks": 0, "begins": 0, "settles": 0, "phase": "idle", "anchorObserved": false]
    private var rawSerial = 0
    private var peak = 0
    private var measurement = 0
    weak var scrollView: UIScrollView?
    let enabled = ProcessInfo.processInfo.arguments.contains("-hmPinchProbe")
    private var wantedKey: String { Self.galleryKey }

    nonisolated static var galleryKey: String {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-hmPinchProbe"), let i = args.firstIndex(of: "-hmPinchGalleryKey"), i + 1 < args.count {
            return args[i + 1]
        }
        return "grid.hmfoto.photograph"
    }

    nonisolated static func initialColumns(key: String, range: ClosedRange<Int>) -> Int? {
        let args = ProcessInfo.processInfo.arguments
        guard key == galleryKey, args.contains("-hmPinchProbe"),
              let i = args.firstIndex(of: "-hmPinchInitialColumns"), i + 1 < args.count,
              let value = Int(args[i + 1]), range.contains(value) else { return nil }
        return value
    }

    func matches(_ key: String) -> Bool { enabled && key == wantedKey }
    func publish() {
        fields["callbackInstrumentation"] = Self.callbackInstrumentationAvailable
        if let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let value = String(data: data, encoding: .utf8) { json = value }
    }
    func columns(_ value: Int) { fields["columns"] = value; publish() }
    func allowed(_ range: ClosedRange<Int>) {
        fields["minimumColumns"] = range.lowerBound; fields["maximumColumns"] = range.upperBound
        publish()
    }
    func viewportFrame(_ rect: CGRect) {
        guard rect.width > 0, rect.height > 0 else { return }
        let values = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        guard fields["viewportFrame"] as? [Double] != values else { return }
        fields["viewportFrame"] = values; publish()
    }
    func recordScrollGeometry() {
        guard let scrollView, scrollView.window != nil else { return }
        let inset = scrollView.adjustedContentInset
        let minimum = -inset.top
        guard fields["scrollGeometrySource"] as? String != "swiftui" else { return }
        fields["scrollGeometrySource"] = "uikit"
        fields["scrollOffsetY"] = Double(scrollView.contentOffset.y)
        fields["scrollMinimumY"] = Double(minimum)
        fields["scrollMaximumY"] = Double(max(minimum, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom))
        fields["scrollViewportHeight"] = Double(scrollView.bounds.height - inset.top - inset.bottom)
    }
    func swiftUIScrollGeometry(_ values: [Double]) {
        guard values.count == 6 else { return }
        fields["scrollGeometrySource"] = "swiftui"
        fields["scrollOffsetY"] = values[0]
        fields["scrollMinimumY"] = -values[1]
        fields["scrollMaximumY"] = max(-values[1], values[4] - values[3] + values[2])
        // ScrollGeometry.containerSize already excludes content insets; visibleRect includes them.
        fields["scrollViewportHeight"] = values[3]
        fields["scrollContainerHeight"] = values[3]
        fields["scrollVisibleRectHeight"] = values[5]
        fields["scrollInsetTop"] = values[1]; fields["scrollInsetBottom"] = values[2]
        publish()
    }
    func leadingBoundary(_ value: Bool) { fields["anchorLeadingBoundary"] = value; publish() }
    func resolved(key: String, crops: Bool, range: ClosedRange<Int>, start: Int,
                  declared: Bool, tile: String?, counts: [Int]?) {
        guard matches(key) else { return }
        fields["style"] = ["crops": crops, "minimumColumns": range.lowerBound,
                           "maximumColumns": range.upperBound, "start": start, "declared": declared,
                           "declaredTile": tile as Any? ?? NSNull(), "declaredColumns": counts as Any? ?? NSNull()]
        fields["savedColumns"] = UserDefaults.standard.object(forKey: key) as? Int as Any? ?? NSNull()
        publish()
    }
    func touchStart() {
        rawSerial += 1; peak = 0
        measurement += 1
        fields["phase"] = "idle"; fields["anchorObserved"] = false
        for key in ["offsetX", "offsetY", "fingerX", "fingerY", "tileContainsFinger", "viewportHeight"] {
            fields.removeValue(forKey: key)
        }
        fields["rawSerial"] = rawSerial
        fields["peakTouches"] = 0
        fields["rawStartTouchesInsideViewport"] = 0
        fields["rawMinimumScale"] = 1.0; fields["rawMaximumScale"] = 1.0
        publish()
    }
    func touches(_ count: Int, types: [Int]) {
        guard count > peak else { return }
        peak = count; fields["peakTouches"] = peak; fields["touchTypes"] = types.sorted()
        publish()
        NSLog("HM_PINCH rawSerial=%ld peakTouches=%ld", rawSerial, peak)
    }
    func centroid(_ point: CGPoint, scale: CGFloat) {
        fields["rawCentroidX"] = Double(point.x); fields["rawCentroidY"] = Double(point.y)
        fields["rawMinimumScale"] = min(fields["rawMinimumScale"] as? Double ?? 1, Double(scale))
        fields["rawMaximumScale"] = max(fields["rawMaximumScale"] as? Double ?? 1, Double(scale))
        publish()
    }
    func startGeometry(_ points: [CGPoint], bounds: CGRect) {
        fields["rawStartTouchesInsideViewport"] = points.filter { bounds.contains($0) }.count
        fields["rawStartPoints"] = points.map { [Double($0.x), Double($0.y)] }
        fields["rawViewportWidth"] = Double(bounds.width)
        fields["rawViewportHeight"] = Double(bounds.height)
        publish()
    }
    func changed(_ scale: CGFloat) {
        fields["callbacks"] = (fields["callbacks"] as? Int ?? 0) + 1
        fields["lastScale"] = Double(scale)
        publish()
    }
    func began() {
        fields["begins"] = (fields["begins"] as? Int ?? 0) + 1
        fields["phase"] = "changing"; publish()
    }
    func captureOffer(_ point: CGPoint, bounds: CGRect, accepted: Bool) {
        var values = fields["captureOffers"] as? [[Double]] ?? []
        values.append([Double(point.x), Double(point.y), Double(bounds.width), Double(bounds.height), accepted ? 1 : 0])
        fields["captureOffers"] = Array(values.suffix(8))
        publish()
    }
    func recognizer(_ state: Int, scale: CGFloat, touches: Int) {
        fields["recognizerState"] = state
        fields["recognizerTouches"] = touches
        fields["recognizerScale"] = Double(scale)
        publish()
    }
    func settle(key: String, target: Int, id: String, frames: TileFrames, within: CGPoint,
                finger: CGPoint, viewport: CGSize,
                presentation: @escaping @MainActor (CGRect) -> CGRect = { $0 }) {
        guard matches(key) else { return }
        GalleryHeldProbe.shared.id = id
        if let rect = frames.frames[id] {
            fields["layoutFrameBefore"] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        }
        fields["anchorWithinX"] = Double(within.x); fields["anchorWithinY"] = Double(within.y)
        measurement += 1; let token = measurement
        fields["settles"] = (fields["settles"] as? Int ?? 0) + 1
        fields["targetColumns"] = target; fields["phase"] = "settling"
        fields["anchorObserved"] = false; publish()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard token == measurement else { return }
            recordScrollGeometry()
            if let base = frames.frames[id], base.width > 0, base.height > 0 {
                let r = presentation(base)
                fields["layoutFrameAfter"] = [Double(base.minX), Double(base.minY), Double(base.width), Double(base.height)]
                fields["presentedFrameAfter"] = [Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)]
                let dx = r.minX + within.x * r.width - finger.x
                let dy = r.minY + within.y * r.height - finger.y
                fields["anchorObserved"] = true
                fields["offsetX"] = Double(dx); fields["offsetY"] = Double(dy)
                fields["fingerX"] = Double(finger.x); fields["fingerY"] = Double(finger.y)
                fields["tileContainsFinger"] = r.contains(finger)
                fields["viewportHeight"] = Double(viewport.height)
                NSLog("HM_PINCH settled target=%ld offsetX=%.2f offsetY=%.2f contains=%d", target, Double(dx), Double(dy), r.contains(finger) ? 1 : 0)
            }
            fields["phase"] = "settled"; publish()
        }
    }
}

private struct GalleryProbeHUD: View {
    @ObservedObject var probe: GalleryPinchProbe
    var body: some View {
        Text(probe.json).font(.system(size: 1)).foregroundStyle(.clear)
            .frame(width: 1, height: 1).clipped()
            .accessibilityLabel(probe.json).accessibilityIdentifier("hm.pinch.probe")
            .accessibilityHidden(false).allowsHitTesting(false)
    }
}

private struct GalleryTouchProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView { ProbeView() }
    func updateUIView(_ view: ProbeView, context: Context) { view.recordViewport() }

    final class ProbeView: UIView {
        private let observer = PassiveTouches()
        private weak var attached: UIWindow?
        override func layoutSubviews() { super.layoutSubviews(); recordViewport() }
        func recordViewport() {
            if let window { GalleryPinchProbe.shared.viewportFrame(convert(bounds, to: window)) }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window !== attached else { return }
            attached?.removeGestureRecognizer(observer)
            attached = window
            observer.viewport = self
            window?.addGestureRecognizer(observer)
        }
    }

    final class PassiveTouches: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private var active = Set<UITouch>()
        private var initialDistance: CGFloat?
        weak var viewport: UIView?
        override init(target: Any?, action: Selector?) {
            super.init(target: target, action: action)
            delegate = self
            cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
        }
        convenience init() { self.init(target: nil, action: nil) }
        override func canPrevent(_ prevented: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if active.isEmpty { GalleryPinchProbe.shared.touchStart() }
            active.formUnion(touches)
            GalleryPinchProbe.shared.touches(active.count, types: Array(Set(active.map { $0.type.rawValue })))
            observeCentroid()
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { observeCentroid() }
        private func observeCentroid() {
            guard active.count == 2, let viewport else { return }
            let points = active.map { $0.location(in: viewport) }
            let distance = hypot(points[0].x - points[1].x, points[0].y - points[1].y)
            if initialDistance == nil {
                initialDistance = distance
                GalleryPinchProbe.shared.startGeometry(points, bounds: viewport.bounds)
            }
            GalleryPinchProbe.shared.centroid(CGPoint(x: points.map(\.x).reduce(0,+) / 2,
                                                     y: points.map(\.y).reduce(0,+) / 2),
                                             scale: distance / max(initialDistance ?? distance, 1))
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            active.subtract(touches)
            if active.isEmpty { state = .failed }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            active.subtract(touches)
            if active.isEmpty { state = .failed }
        }
        override func reset() { super.reset(); active.removeAll(); initialDistance = nil }
    }
}
#endif

struct GalleryProbeScrollContent: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if GalleryPinchProbe.shared.enabled {
            content.background { ProbeScrollLocator().allowsHitTesting(false).accessibilityHidden(true) }
        } else { content }
        #else
        content
        #endif
    }
}

#if DEBUG
private struct ProbeScrollLocator: UIViewRepresentable {
    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) { view.locate() }
    final class Marker: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); locate() }
        func locate() {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { GalleryPinchProbe.shared.scrollView = scroll; return }
                ancestor = view.superview
            }
        }
    }
}
#endif

struct GalleryProbeResolvedStyle: ViewModifier {
    let key: String
    let crops: Bool
    let range: ClosedRange<Int>
    let start: Int
    let declared: Bool
    let tile: String?
    let counts: [Int]?
    func body(content: Content) -> some View {
        #if DEBUG
        content.onAppear {
            GalleryPinchProbe.shared.resolved(key: key, crops: crops, range: range, start: start,
                                             declared: declared, tile: tile, counts: counts)
        }
        #else
        content
        #endif
    }
}

struct GalleryProbeViewer: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
        if GalleryPinchProbe.shared.enabled {
            content.accessibilityIdentifier("hm.pinch.viewer")
                .overlay(alignment: .bottomLeading) { GalleryProbeHUD(probe: .shared) }
        }
        else { content }
        #else
        content
        #endif
    }
}

struct GalleryProbeOverlay: ViewModifier {
    let key: String
    let columns: Int
    let range: ClosedRange<Int>
    func body(content: Content) -> some View {
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) {
            content
                .background { GalleryTouchProbe().allowsHitTesting(false) }
                .overlay(alignment: .bottomLeading) { GalleryProbeHUD(probe: .shared) }
                .onAppear {
                    GalleryPinchProbe.shared.allowed(range)
                    GalleryPinchProbe.shared.columns(columns)
                }
                .onChange(of: columns) { GalleryPinchProbe.shared.columns(columns) }
        } else { content }
        #else
        content
        #endif
    }
}

struct GalleryProbeViewport: ViewModifier {
    let key: String
    func body(content: Content) -> some View {
        #if DEBUG
        if GalleryPinchProbe.shared.matches(key) {
            if #available(iOS 18.0, *) {
                content.accessibilityIdentifier("hm.gallery.viewport")
                    .onScrollGeometryChange(for: [Double].self) { geometry in
                        [Double(geometry.contentOffset.y), Double(geometry.contentInsets.top), Double(geometry.contentInsets.bottom),
                         Double(geometry.containerSize.height), Double(geometry.contentSize.height), Double(geometry.visibleRect.height)]
                    } action: { _, values in GalleryPinchProbe.shared.swiftUIScrollGeometry(values) }
            } else { content.accessibilityIdentifier("hm.gallery.viewport") }
        }
        else { content }
        #else
        content
        #endif
    }
}

struct GalleryProbeTile: ViewModifier {
    let id: String
    #if DEBUG
    @ObservedObject private var held = GalleryHeldProbe.shared
    #endif
    func body(content: Content) -> some View {
        #if DEBUG
        if GalleryPinchProbe.shared.enabled {
            content.accessibilityIdentifier("hm.gallery.item.\(id)")
                .accessibilityValue(held.id == id ? "hm.pinch.held" : "")
        } else { content }
        #else
        content
        #endif
    }
}
