import HMSDK
import ImageIO
import PhotosUI
import SwiftUI

/// Make a meme, as HMeme's web has it: a picture, then the words. Over the whole screen with its
/// own stack, so going back to choose another picture keeps the words, and no swipe loses them.
struct MemeMaker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appAccent) private var accent
    let model: AppViewsModel
    let saved: () -> Void
    private enum Source { case search, saved, color }
    @State private var source = Source.search
    @State private var words = ""
    @State private var found: [MemeBackground] = []
    @State private var looking = true
    @State private var error: String?
    /// The background being fetched.
    @State private var fetching: String?
    @State private var photo: PhotosPickerItem?
    @State private var linking = false
    @State private var link = ""
    @State private var picture: UIImage?
    @State private var lines = MemeLine.start
    @State private var editing = false
    @State private var leaving = false

    /// The plain backgrounds the app offers, drawn here.
    private static let plain: [(name: String, rgb: UInt32)] = [
        (translated("White"), 0xffffff), (translated("Black"), 0x000000), (translated("Grey"), 0x9aa0a6), (translated("Red"), 0xc0392b), (translated("Orange"), 0xe67e22), (translated("Yellow"), 0xf1c40f),
        (translated("Green"), 0x27ae60), (translated("Blue"), 0x2980b9), (translated("Purple"), 0x8e44ad), (translated("Pink"), 0xe84393), (translated("Brown"), 0x7f5539), (translated("Navy"), 0x1b2a49)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    sources
                    searchField
                    if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger).frame(maxWidth: .infinity, alignment: .leading) }
                    grid
                }
                .padding(14)
            }
            .background(Theme.bg)
            .scrollDismissesKeyboard(.immediately)
            .disabled(fetching != nil)
            .overlay { if fetching != nil { WorkProgress(translated("Getting the picture")) } }
            .paperHeaderTitle(translated("Make a meme"))
            .toolbar {
                PaperHeaderItem(placement: .topBarLeading) {
                    Button("Cancel") { if lines.allSatisfy(\.isEmpty) { dismiss() } else { leaving = true } }
                        .confirmationDialog("Discard this meme?", isPresented: $leaving, titleVisibility: .visible) {
                            Button("Discard", role: .destructive) { dismiss() }
                        }
                }
            }
            .navigationDestination(isPresented: $editing) {
                if let picture {
                    MemeWords(model: model, picture: picture, lines: $lines) { saved(); dismiss() }
                }
            }
        }
        .task(id: "\(source)|\(words)") { await look() }
        .onChange(of: photo) { _, item in if let item { Task { await take(item) } } }
        .alert("Picture from a link", isPresented: $linking) {
            TextField("https://", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Get picture") { let link = link.trimmingCharacters(in: .whitespacesAndNewlines); Task { await fetch(link) } }
        } message: { Text("The address of a picture on the internet.") }
    }

    // MARK: the picture

    private var sources: some View {
        HStack(spacing: 8) {
            PhotosPicker(selection: $photo, matching: .images) { SourceTile(title: "Photos", symbol: "photo.on.rectangle", on: false) }
                .accessibilityIdentifier("meme-photos")
            Button { source = source == .saved ? .search : .saved } label: { SourceTile(title: "Saved", symbol: "bookmark", on: source == .saved) }
                .accessibilityAddTraits(source == .saved ? .isSelected : []).accessibilityIdentifier("meme-saved")
            Button { linking = true } label: { SourceTile(title: "Link", symbol: "link", on: false) }
                .accessibilityIdentifier("meme-link")
            Button { source = source == .color ? .search : .color } label: { SourceTile(title: "Color", symbol: "paintpalette", on: source == .color) }
                .accessibilityAddTraits(source == .color ? .isSelected : []).accessibilityIdentifier("meme-color")
        }
        .buttonStyle(.plain)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField("Search templates", text: Binding(get: { words }, set: { words = $0; if !$0.isEmpty { source = .search } }))
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                .accessibilityIdentifier("meme-search")
            if !words.isEmpty {
                Button { words = "" } label: { Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44) }
                    .buttonStyle(.plain).padding(.trailing, -12).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16).frame(height: 48)
        .background(Theme.raised, in: Capsule())
        .overlay { Capsule().stroke(Theme.border, lineWidth: 0.5) }
    }

    @ViewBuilder private var grid: some View {
        if source == .color {
            columns {
                ForEach(Self.plain, id: \.name) { c in
                    Button { write(on: Self.plainPicture(c.rgb)) } label: { cell { Color(Theme.rgb(c.rgb)) } }
                        .accessibilityLabel(c.name)
                        .accessibilityIdentifier("meme-color-" + c.name.lowercased())
                }
            }
        } else if looking {
            WorkProgress().padding(.top, 40)
        } else if error != nil, found.isEmpty {
            Button("Retry") { Task { await look() } }.buttonStyle(AccentButtonStyle())
        } else if found.isEmpty {
            ContentUnavailableView(source == .saved ? "No saved templates" : "No match", systemImage: "face.smiling")
        } else {
            columns {
                ForEach(found) { b in
                    Button { Task { await choose(b) } } label: {
                        cell { MemeThumb(client: model.client, background: b) }
                            .overlay(alignment: .bottomLeading) {
                                if let credit = b.credit {
                                    Text(credit).font(.system(size: 10)).lineLimit(1).foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 3)
                                        .background(.black.opacity(0.6), in: Capsule()).padding(4)
                                }
                            }
                    }
                    .accessibilityLabel([b.name, b.credit].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityIdentifier("meme-background")
                }
            }
        }
    }

    private func columns<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6, content: content).buttonStyle(.plain)
    }

    private func cell<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        Theme.raised.aspectRatio(1, contentMode: .fit).overlay(content: content)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 0.5) }
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }

    private func look() async {
        guard source != .color else { error = nil; return }
        // A search asks other sites too, so not for every letter.
        if !words.isEmpty, source == .search { try? await Task.sleep(for: .milliseconds(500)) }
        guard !Task.isCancelled else { return }
        (looking, error, found) = (true, nil, [])
        do throws(HMError) {
            let answer = source == .saved ? try await model.client.memeTemplates() : try await model.client.memeBackgrounds(words)
            guard !Task.isCancelled else { return }
            // The colors have a tile of their own.
            found = answer.filter { $0.kind != .colour }
        } catch {
            guard !Task.isCancelled else { return }
            fail(error)
        }
        looking = false
    }

    private func choose(_ b: MemeBackground) async {
        guard b.file == nil else {
            await open(b.id) { () async throws(HMError) in try await model.client.data(b.file!) }
            return
        }
        if let url = b.url { await fetch(url) }
    }

    private func fetch(_ link: String) async {
        guard !link.isEmpty else { return }
        await open(link) { () async throws(HMError) in try await model.client.memePicture(link: link) }
    }

    private func take(_ item: PhotosPickerItem) async {
        photo = nil
        await open("photo") { () async throws(HMError) in
            guard let data = try? await item.loadTransferable(type: Data.self) else { throw .decoding("no photo") }
            return data
        }
    }

    private func open(_ id: String, _ read: () async throws(HMError) -> Data) async {
        guard fetching == nil else { return }
        (fetching, error) = (id, nil)
        defer { fetching = nil }
        do throws(HMError) {
            let data = try await read()
            guard let image = await Task.detached(operation: { Self.decoded(data) }).value else { throw .decoding("not a picture") }
            write(on: image)
        } catch { fail(error) }
    }

    private func fail(_ e: HMError) {
        switch e {
        case .unauthenticated: model.expired()
        case .decoding: error = translated("That picture cannot be read.")
        default: error = SignInView.message(e)
        }
    }

    private func write(on image: UIImage) { picture = image; editing = true }

    /// No larger than the finished meme needs, upright.
    nonisolated private static func decoded(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private static func plainPicture(_ rgb: UInt32) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: 800, height: 800), format: format).image {
            Theme.rgb(rgb).setFill(); $0.fill(CGRect(x: 0, y: 0, width: 800, height: 800))
        }
    }
}

private struct SourceTile: View {
    @Environment(\.appAccent) private var accent
    let title: LocalizedStringKey
    let symbol: String
    let on: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20))
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        }
        .frame(maxWidth: .infinity).frame(height: 68)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(on ? accent : Theme.border, lineWidth: on ? 2 : 0.5) }
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// A saved template is read from this app with its token; the rest are other sites' thumbnails,
/// asked for as the web page does, with nothing of ours attached.
private struct MemeThumb: View {
    let client: AppClient
    let background: MemeBackground
    @State private var image: UIImage?

    var body: some View {
        if let file = background.file {
            ZStack { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .task { image = await ImageStore.load(client, file, pixels: 400) }
        } else {
            AsyncImage(url: (background.thumb ?? background.url).flatMap(URL.init(string:))) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else if phase.error != nil { Text(background.name).font(.caption).multilineTextAlignment(.center).padding(6) }
            }
        }
    }
}

/// The words on the picture: dragged where they go, pinched and turned with two fingers, or by
/// the sliders.
private struct MemeWords: View {
    @Environment(\.appAccent) private var accent
    let model: AppViewsModel
    let picture: UIImage
    @Binding var lines: [MemeLine]
    let done: () -> Void
    @State private var chosen = 0
    @State private var boxed = false
    @FocusState private var typing: UUID?
    /// The line as it was when a finger came down.
    @State private var held: MemeLine?
    @State private var pinched: MemeLine?
    @State private var saving = false
    @State private var duplicate = false
    @State private var error: String?

    private var height: CGFloat { MemeDrawing.height(of: picture.size) }
    private var blank: Bool { lines.allSatisfy(\.isEmpty) }
    private var line: Binding<MemeLine> {
        Binding(get: { lines[min(chosen, lines.count - 1)] }, set: { lines[min(chosen, lines.count - 1)] = $0 })
    }

    var body: some View {
        GeometryReader { page in
            VStack(spacing: 0) {
                stage
                    .frame(maxWidth: .infinity).frame(height: min(page.size.height * 0.52, (page.size.width - 28) * height / MemeDrawing.width))
                    .padding(.horizontal, 14).padding(.top, 6)
                ScrollView { controls.padding(14) }
                    .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(Theme.bg)
        .paperHeaderTitle(translated("Make a meme"))
        .toolbar {
            PaperHeaderItem(placement: .topBarTrailing) {
                Button { Task { await save() } } label: { if saving { WorkProgress() } else { Text("Save") } }
                    .buttonStyle(AccentButtonStyle())
                    .disabled(blank || saving)
                    .accessibilityIdentifier("meme-save")
            }
        }
        // Saving must end on the page it began on.
        .navigationBarBackButtonHidden(saving)
        .alert("This meme is already in HMeme", isPresented: $duplicate) { Button("OK", action: done) }
    }

    private var stage: some View {
        GeometryReader { g in
            let scale = g.size.width / MemeDrawing.width
            ZStack {
                Image(uiImage: picture).resizable()
                Image(uiImage: MemeDrawing.words(lines, height: height)).resizable()
                Canvas { context, _ in
                    if boxed, !line.wrappedValue.isEmpty { outline(line.wrappedValue, scale, in: context) }
                }
            }
            .contentShape(Rectangle())
            .gesture(moving(scale))
            .simultaneousGesture(turning)
        }
        .aspectRatio(MemeDrawing.width / height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement()
        .accessibilityLabel("Meme")
        .accessibilityValue(lines.filter { !$0.isEmpty }.map(\.text).joined(separator: ", "))
        .accessibilityIdentifier("meme-stage")
    }

    private func outline(_ line: MemeLine, _ scale: CGFloat, in context: GraphicsContext) {
        let box = MemeDrawing.box(line)
        var context = context
        context.translateBy(x: line.at.x * MemeDrawing.width * scale, y: line.at.y * height * scale)
        context.rotate(by: .radians(line.turn))
        let rect = CGRect(x: -box.width * scale / 2, y: -box.height * scale / 2, width: box.width * scale, height: box.height * scale)
        context.stroke(Path(roundedRect: rect, cornerRadius: 6), with: .color(accent), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
    }

    private func moving(_ scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if held == nil {
                    typing = nil
                    guard let i = hit(CGPoint(x: v.startLocation.x / scale, y: v.startLocation.y / scale)) else { boxed = false; return }
                    (chosen, boxed, held) = (i, true, lines[i])
                }
                // Two fingers turn and size it; its place holds still meanwhile.
                guard let held, pinched == nil, let i = lines.firstIndex(where: { $0.id == held.id }) else { return }
                lines[i].at = CGPoint(x: min(max(held.at.x + v.translation.width / scale / MemeDrawing.width, 0), 1),
                                      y: min(max(held.at.y + v.translation.height / scale / height, 0), 1))
            }
            .onEnded { _ in held = nil }
    }

    /// The nearest line whose box, a finger's width wider, holds the point.
    private func hit(_ p: CGPoint) -> Int? {
        lines.indices.filter { !lines[$0].isEmpty }.compactMap { i -> (Int, CGFloat)? in
            let line = lines[i], box = MemeDrawing.box(line)
            let dx = p.x - line.at.x * MemeDrawing.width, dy = p.y - line.at.y * height
            let x = dx * cos(line.turn) + dy * sin(line.turn), y = dy * cos(line.turn) - dx * sin(line.turn)
            guard abs(x) < box.width / 2 + 24, abs(y) < box.height / 2 + 24 else { return nil }
            return (i, hypot(dx, dy))
        }.min { $0.1 < $1.1 }?.0
    }

    private var turning: some Gesture {
        SimultaneousGesture(MagnifyGesture(), RotateGesture())
            .onChanged { v in
                if pinched == nil { pinched = line.wrappedValue; boxed = true }
                guard let pinched else { return }
                if let m = v.first?.magnification {
                    line.wrappedValue.size = min(max(pinched.size * m, MemeLine.sizes.lowerBound), MemeLine.sizes.upperBound)
                }
                if let r = v.second?.rotation { line.wrappedValue.turn = MemeLine.snapped(pinched.turn + r.radians) }
            }
            .onEnded { _ in pinched = nil; held = nil }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger).frame(maxWidth: .infinity, alignment: .leading) }
            ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in field(i, l) }
            row("Size") {
                Slider(value: line.size, in: MemeLine.sizes) { Text("Text size") } onEditingChanged: { if $0 { boxed = true } }
                    .accessibilityIdentifier("meme-size")
            }
            row("Turn") {
                Slider(value: Binding(get: { line.wrappedValue.turn * 180 / .pi }, set: { line.wrappedValue.turn = MemeLine.snapped($0 * .pi / 180) }),
                       in: -180...180) { Text("Turn") } onEditingChanged: { if $0 { boxed = true } }
                    .accessibilityValue("\(Int((line.wrappedValue.turn * 180 / .pi).rounded()))°")
                    .accessibilityIdentifier("meme-turn")
            }
            row("Color") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(MemeLine.colors.indices, id: \.self) { swatch($0) } }
                }
            }
            if lines.count < MemeLine.most {
                Button {
                    lines.append(MemeLine()); chosen = lines.count - 1; typing = lines.last?.id
                } label: { wide("Add another line", "plus") }
                    .accessibilityIdentifier("meme-add-line")
            }
            ShareLink(item: SharedMeme(picture: picture, lines: lines), preview: SharePreview("Meme", image: Image(uiImage: picture))) {
                wide("Share without saving", "square.and.arrow.up")
            }
            .disabled(blank).opacity(blank ? 0.5 : 1)
            .accessibilityIdentifier("meme-share")
        }
        .buttonStyle(.plain).tint(accent)
        .disabled(saving)
        .onChange(of: typing) { _, id in
            if let i = lines.firstIndex(where: { $0.id == id }) { (chosen, boxed) = (i, true) }
        }
    }

    private func field(_ i: Int, _ l: MemeLine) -> some View {
        HStack(spacing: 10) {
            TextField("Line \(i + 1)", text: Binding(
                // Read at the time, not as drawn: letters typed between two redraws were lost.
                get: { lines.first { $0.id == l.id }?.text ?? "" },
                set: { text in if let i = lines.firstIndex(where: { $0.id == l.id }) { lines[i].text = text } }))
                .focused($typing, equals: l.id).submitLabel(.done)
                .accessibilityIdentifier("meme-line-\(i + 1)")
            if lines.count > 1 {
                Button {
                    typing = nil
                    lines.remove(at: i)
                    chosen = min(chosen, lines.count - 1)
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44) }
                    .padding(.trailing, -10)
                    .accessibilityLabel("Remove line \(i + 1)")
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 48)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(i == chosen ? accent : Theme.border, lineWidth: i == chosen ? 1.5 : 0.5) }
    }

    private func row<C: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).frame(minWidth: 44, alignment: .leading).accessibilityHidden(true)
            content()
        }
        .frame(minHeight: 44)
    }

    private func swatch(_ i: Int) -> some View {
        let on = line.wrappedValue.color == i
        return Button { line.wrappedValue.color = i; boxed = true } label: {
            Circle().fill(Color(Theme.rgb(MemeLine.colors[i].rgb))).frame(width: 32, height: 32)
                .overlay { Circle().stroke(Theme.border, lineWidth: 1) }
                .padding(3).overlay { if on { Circle().stroke(accent, lineWidth: 3) } }
                .frame(width: 44, height: 44).contentShape(Circle())
        }
        .accessibilityLabel(MemeLine.colors[i].name).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func wide(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 16, weight: .semibold))
            .frame(maxWidth: .infinity).frame(height: 48)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.border, lineWidth: 0.5) }
            .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    private func save() async {
        guard !saving else { return }
        typing = nil
        (saving, error) = (true, nil)
        defer { saving = false }
        let (picture, lines) = (picture, lines)
        let png = await Task.detached { MemeDrawing.png(picture, lines) }.value
        do throws(HMError) {
            let made = try await model.client.saveMeme(png, words: lines.filter { !$0.isEmpty }.map(\.text).joined(separator: "\n"))
            if made.duplicate { duplicate = true } else { done() }
        } catch .unauthenticated { model.expired() }
        catch { self.error = SignInView.message(error) }
    }
}
