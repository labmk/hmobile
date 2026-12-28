import HMSDK
import SwiftUI
import UIKit

/// A photo to pinch, double-tap and pan (M3 parity, E). SwiftUI gestures cannot zoom and pan
/// together reliably on iOS 17, so this is a `UIScrollView`, which does both natively. At 1x a
/// drag down closes: the image follows the finger and `onDrag` reports 0...1 so the owner can fade
/// its background.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    var onDrag: (CGFloat) -> Void = { _ in }
    var onClose: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.minimumZoomScale = 1
        v.maximumZoomScale = 5
        v.showsHorizontalScrollIndicator = false
        v.showsVerticalScrollIndicator = false
        v.contentInsetAdjustmentBehavior = .never
        v.backgroundColor = .clear
        v.delegate = context.coordinator
        v.imageView.image = image
        let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTap))
        double.numberOfTapsRequired = 2
        v.addGestureRecognizer(double)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.drag))
        pan.delegate = context.coordinator
        v.addGestureRecognizer(pan)
        return v
    }

    func updateUIView(_ v: ZoomScrollView, context: Context) {
        context.coordinator.parent = self
        if v.imageView.image !== image {
            v.zoomScale = 1
            v.imageView.image = image
        }
    }

    @MainActor final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomableImage
        init(_ parent: ZoomableImage) { self.parent = parent }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { (scrollView as? ZoomScrollView)?.imageView }

        /// 1x and 2.5x: a second tap zooms to the spot, or back out.
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            guard let v = g.view as? ZoomScrollView else { return }
            if v.zoomScale > 1.01 {
                v.setZoomScale(1, animated: true)
            } else {
                let scale: CGFloat = 2.5
                let p = g.location(in: v.imageView)
                let size = CGSize(width: v.bounds.width / scale, height: v.bounds.height / scale)
                v.zoom(to: CGRect(origin: CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2), size: size),
                       animated: true)
            }
        }

        @objc func drag(_ g: UIPanGestureRecognizer) {
            guard let v = g.view as? ZoomScrollView else { return }
            let t = g.translation(in: v)
            switch g.state {
            case .changed:
                v.imageView.transform = CGAffineTransform(translationX: t.x, y: max(t.y, 0))
                parent.onDrag(min(max(t.y, 0) / 300, 1))
            case .ended, .cancelled, .failed:
                if t.y > 120 || g.velocity(in: v).y > 900 {
                    parent.onClose()
                } else {
                    UIView.animate(withDuration: 0.2) { v.imageView.transform = .identity }
                    parent.onDrag(0)
                }
            default: break
            }
        }

        /// Only a downward, mostly vertical drag at 1x is the close gesture; zoomed, the scroll
        /// view's own pan moves the image.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let v = pan.view as? UIScrollView else { return true }
            let vel = pan.velocity(in: v)
            return v.zoomScale <= 1.01 && vel.y > 0 && abs(vel.y) > abs(vel.x)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

/// The scroll view holds the image at the size of its bounds (aspect-fit by the image view), so
/// zooming scales the whole frame and a rotation re-fits it.
final class ZoomScrollView: UIScrollView {
    let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Only at rest: while zoomed the scroll view owns the image view's frame.
        if zoomScale == 1, imageView.transform == .identity, imageView.frame.size != bounds.size {
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }
}

/// An image over the whole screen: the viewer a tap on a detail's picture opens.
struct ImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    let client: AppClient
    let rel: String
    var footer: AnyView?
    @State private var image: UIImage?
    @State private var fade: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let image {
                    if footer == nil {
                        ZoomableImage(image: image, onDrag: { fade = $0 }, onClose: { dismiss() }).ignoresSafeArea()
                    } else {
                        ZoomableImage(image: image, onDrag: { fade = $0 }, onClose: { dismiss() })
                    }
                } else {
                    WorkProgress().tint(.white)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let footer { footer.frame(maxWidth: .infinity) }
        }
        .background(Color.black.opacity(1 - fade * 0.7).ignoresSafeArea())
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(.black.opacity(0.5), in: Circle())
            }
            .padding()
            .opacity(1 - fade)
            .accessibilityLabel("Close")
        }
        // The cover is transparent so the fade of a drag down shows the screen behind it.
        .presentationBackground(.clear)
        .task { image = await ImageStore.load(client, rel) }
    }
}
