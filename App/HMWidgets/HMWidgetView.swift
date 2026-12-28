import HMSDK
import SwiftUI
import HMSDK
import WidgetKit

struct HMWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: HMWidgetEntry

    private var compact: Bool {
        family == .systemSmall || family == .accessoryRectangular ||
        family == .accessoryCircular || family == .accessoryInline
    }

    private var widgetURL: URL? {
        if family == .systemSmall, entry.days == nil, !entry.masked {
            return entry.rows.first?.url ?? entry.link
        }
        return entry.link ?? entry.rows.first?.url
    }

    var body: some View {
        Group {
            if family == .accessoryInline {
                Label { summary.lineLimit(1) } icon: { Image(systemName: entry.kind.symbol) }
            } else if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 2) {
                        Image(systemName: entry.masked ? "lock" : entry.kind.symbol).font(.footnote.weight(.semibold))
                        circularValue.font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .padding(3)
                }
                .accessibilityLabel(summary)
            } else if entry.kind == .photo, entry.sample {
                SamplePhoto()
            } else if let photo = entry.image, entry.kind == .photo {
                GeometryReader { proxy in
                    WidgetPhoto(image: photo)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
                .accessibilityLabel(entry.imageLabel ?? translated("Photo"))
            } else if let map = entry.tripMap, !entry.masked {
                tripWithMap(map)
            } else {
                VStack(alignment: .leading, spacing: family == .systemLarge ? 10 : 4) {
                    if family != .accessoryRectangular && entry.kind != .photo {
                        Label(entry.kind.title, systemImage: entry.kind.symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if entry.status != nil || entry.masked || entry.rows.isEmpty {
                        emptyOrCountdown
                    } else {
                        headlinesOrSchedule
                    }
                    if entry.stale && family != .accessoryRectangular {
                        Text("Out of date").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(entry.kind == .photo ? 12 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: entry.kind == .photo ? .center : .leading)
            }
        }
        .widgetURL(widgetURL)
        .redacted(reason: entry.preview ? .placeholder : [])
        .containerBackground(for: .widget) { Color(uiColor: .secondarySystemBackground) }
    }

    private var summary: Text {
        if entry.masked { return Text("Private") }
        if let status = entry.status { return Text(status) }
        if entry.stale { return Text("Out of date") }
        if let days = entry.days { return days == 0 ? Text("Leaves today") : Text("\(days) days to go") }
        if let first = entry.rows.first { return Text(first.text) }
        if let note = entry.note, entry.kind == .trip { return Text(note) }
        return Text(entry.kind.empty)
    }

    private var circularValue: Text {
        if let days = entry.days, !entry.masked { return Text(days == 0 ? "Today" : "\(days)d") }
        if entry.kind == .today, !entry.rows.isEmpty { return Text("\(entry.rows.count)") }
        return summary
    }

    private var emptyOrCountdown: some View {
        VStack(alignment: .leading, spacing: 3) {
            if entry.kind == .photo { Image(systemName: "photo").font(.title2) }
            summary.font(family == .accessoryRectangular ? .caption.weight(.semibold) : .headline)
                .lineLimit(compact ? 2 : 1)
            if let note = entry.note, note != "", !entry.masked, entry.status == nil {
                if entry.kind == .today {
                    Text("Next event: \(note)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if entry.days != nil {
                    Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var headlinesOrSchedule: some View {
        let count = compact ? 1 : family == .systemMedium ? 3 : 5
        return VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 3) {
            ForEach(entry.rows.prefix(count)) { line in
                if !compact, let url = line.url {
                    Link(destination: url) { row(line) }
                } else {
                    row(line)
                }
            }
        }
    }

    private func row(_ line: WidgetLine) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(line.text)
                .font(compact ? .headline : family == .systemLarge ? .subheadline.weight(.semibold) : .caption.weight(.semibold))
                .lineLimit(compact && family != .accessoryRectangular ? 3 : 1)
                .foregroundStyle(.primary)
            if let subtitle = line.subtitle {
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func tripWithMap(_ map: TripMap) -> some View {
        if family == .systemMedium {
            HStack(spacing: 10) {
                tripLabel
                    .frame(maxWidth: .infinity, alignment: .leading)
                map.imageView.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                tripLabel
                map.imageView.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var tripLabel: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Trip", systemImage: "suitcase").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if let leg = entry.rows.first, let url = leg.url {
                Link(destination: url) { row(leg) }
            } else {
                emptyOrCountdown
            }
            if entry.stale { Text("Out of date").font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}

/// The gallery's example photo, drawn: a sun over two hills.
private struct SamplePhoto: View {
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(red: 0.36, green: 0.60, blue: 0.84), Color(red: 0.99, green: 0.83, blue: 0.66)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(red: 1, green: 0.95, blue: 0.80)).frame(width: h * 0.2, height: h * 0.2)
                    .position(x: w * 0.7, y: h * 0.42)
                hill(w, h, from: 0.62, peak: 0.42, to: 0.72).fill(Color(red: 0.35, green: 0.52, blue: 0.50))
                hill(w, h, from: 0.86, peak: 0.80, to: 0.58).fill(Color(red: 0.18, green: 0.34, blue: 0.35))
            }
        }
        .accessibilityLabel("Photo")
    }

    private func hill(_ w: CGFloat, _ h: CGFloat, from: CGFloat, peak: CGFloat, to: CGFloat) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 0, y: h * from))
            p.addQuadCurve(to: CGPoint(x: w, y: h * to), control: CGPoint(x: w * 0.4, y: h * peak))
            p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
        }
    }
}

private struct WidgetPhoto: View {
    let image: UIImage

    var body: some View {
        let content = Image(uiImage: image).resizable()
        if #available(iOS 18.0, *) {
            content.widgetAccentedRenderingMode(.fullColor).scaledToFill()
        } else { content.scaledToFill() }
    }
}
