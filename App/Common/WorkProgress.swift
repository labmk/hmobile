import HMSDK
import SwiftUI

private struct ProgressReduceMotionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Fixture-only override; the real system Reduce Motion preference always wins.
    var progressReduceMotion: Bool {
        get { self[ProgressReduceMotionKey.self] }
        set { self[ProgressReduceMotionKey.self] = newValue }
    }
}

/// A visible bar for every native wait. Unknown totals move without inventing a percentage.
struct WorkProgress: View {
    private var title: String?
    private var value: Double?
    private var total: Double = 1
    init(_ title: String? = nil) { self.title = title }
    init(value: Double?, total: Double = 1) { self.value = value; self.total = total }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(title).font(.callout).fixedSize(horizontal: false, vertical: true) }
            ProgressView(value: value, total: total)
                .progressViewStyle(BarStyle())
                .accessibilityLabel(title ?? translated("Working"))
                .accessibilityValue(value.map { translated("\(Int(min(1, max(0, $0 / max(total, 1))) * 100)) percent") } ?? translated("In progress"))
                .accessibilityIdentifier("work-progress")
        }
    }

    private struct BarStyle: ProgressViewStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.progressReduceMotion) private var probeReduceMotion
        @State private var moving = false
        func makeBody(configuration: Configuration) -> some View {
            let stationary = reduceMotion || probeReduceMotion
            VStack(alignment: .leading, spacing: 4) {
                configuration.label
                GeometryReader { frame in
                    let fraction = configuration.fractionCompleted.map { min(1, max(0, $0)) }
                    ZStack(alignment: .leading) {
                        Capsule().fill(.secondary.opacity(0.2))
                        Capsule().fill(.tint)
                            .frame(width: frame.size.width * (fraction ?? 0.3))
                            .offset(x: fraction == nil && moving && !stationary ? frame.size.width * 0.7 : 0)
                            .animation(fraction == nil && !stationary ? .easeInOut(duration: 1).repeatForever(autoreverses: true) : nil, value: moving)
                    }
                }
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 6, maxHeight: 6)
                .onAppear { moving = true }
                if let fraction = configuration.fractionCompleted {
                    Text("\(Int(min(1, max(0, fraction)) * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Foreground transfer stages. Late callbacks from a previous attempt cannot revive a finished bar.
@MainActor @Observable final class TransferStatus {
    private(set) var title = ""
    private(set) var fraction: Double?
    private(set) var active = false
    private var generation = UUID()

    func begin(_ title: String) { generation = UUID(); self.title = title; fraction = nil; active = true }
    func finish() { active = false; generation = UUID() }
    func uploadProgress(_ title: String = translated("Uploading"), waiting: String = translated("Waiting for HMC")) -> @Sendable (TransferProgress) -> Void {
        progress(title, waiting: waiting)
    }

    func downloadProgress(_ title: String, waiting: String) -> @Sendable (TransferProgress) -> Void {
        progress(title, waiting: waiting)
    }

    private func progress(_ title: String, waiting: String) -> @Sendable (TransferProgress) -> Void {
        self.title = title
        let token = generation
        return { [weak self] progress in
            Task { @MainActor in
                guard let self, self.active, self.generation == token else { return }
                let fraction = progress.fraction
                self.fraction = fraction == 1 ? nil : fraction
                self.title = fraction == 1 ? waiting : title
            }
        }
    }

}

struct TransferProgressBar: View {
    let status: TransferStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(status.title).font(.callout)
            WorkProgress(value: status.fraction)
        }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Keep a request visible even when its submit button lives in a toolbar or menu.
    func workIndicator(_ active: Bool, _ title: String = translated("Working")) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if active { WorkProgress(title).padding(12).background(.bar) }
        }
    }
}
