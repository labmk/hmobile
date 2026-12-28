import AVKit
import HMSDK
import Photos
import SwiftUI

struct FailedAssetSelection: Identifiable {
    let asset: PHAsset
    let filename: String
    var id: String { asset.localIdentifier }
}

struct FailedUploadsReview<Actions: View>: View {
    @Environment(Uploads.self) private var uploads
    @Environment(PhotoSync.self) private var photos
    @Environment(\.openURL) private var openURL
    @State private var assets: [PHAsset] = []
    @State private var albumExists = false
    @ViewBuilder let actions: (UploadQueue.Entry) -> Actions

    var body: some View {
        List {
            if photos.status != .authorized {
                ContentUnavailableView("Photos access required", systemImage: "photo")
            } else if assets.isEmpty {
                ContentUnavailableView(albumExists ? "No failed photos in the album" : "Album unavailable",
                                       systemImage: "photo.on.rectangle")
            } else {
                let failures = uploads.snapshot?.entries.filter { $0.state == .failed && $0.dismissed != true } ?? []
                let entries = Dictionary(grouping: failures, by: FailedUploadsAlbum.assetID)
                ForEach(assets, id: \.localIdentifier) { (asset: PHAsset) in
                    let matches = entries[asset.localIdentifier] ?? []
                    let name = matches.first?.filename ?? translated("Original")
                    VStack(alignment: .leading) {
                        NavigationLink {
                            FailedAssetPreview(asset: asset).paperPageTitle(name)
                        } label: {
                            HStack {
                                FailedAssetImage(asset: asset, thumbnail: true)
                                    .frame(width: 56, height: 56)
                                    .background(.quaternary)
                                    .clipShape(.rect(cornerRadius: 6))
                                Text(name).lineLimit(2)
                            }
                        }
                        ForEach(matches) { entry in
                            HStack {
                                VStack(alignment: .leading) {
                                    if matches.count > 1 { Text(entry.filename).font(.subheadline) }
                                    Text(entry.detail.isEmpty ? translated("Upload failed") : entry.detail)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                actions(entry)
                            }
                        }
                    }
                }
            }
            if photos.status == .authorized, albumExists {
                Section {
                    Button("Open Photos", systemImage: "arrow.up.forward.app") {
                        if let url = URL(string: "photos-redirect://") { openURL(url) }
                    }
                } footer: {
                    Text("In Photos, open Failed HMC uploads. Removing an item from the album dismisses its upload failure.")
                }
            }
        }
        .paperHeaderTitle(FailedUploadsAlbum.title)
        .task(id: uploads.failedAlbumRevision) { loadAlbum() }
        .onChange(of: photos.status) { loadAlbum() }
    }

    private func loadAlbum() {
        assets = []
        guard photos.status == .authorized, let id = uploads.failedAlbumID,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
            albumExists = false
            return
        }
        albumExists = true
        let results = PHAsset.fetchAssets(in: album, options: nil)
        assets = (0..<results.count).map { results.object(at: $0) }
    }
}

struct FailedAssetPreview: View {
    let asset: PHAsset
    @State private var player: AVPlayer?
    @State private var request: PHImageRequestID?
    @State private var unavailable = false

    var body: some View {
        Group {
            if asset.mediaType != .video {
                FailedAssetImage(asset: asset, thumbnail: false)
            } else if let player {
                VideoPlayer(player: player)
            } else if unavailable {
                ContentUnavailableView("Video unavailable", systemImage: "video.slash")
            } else {
                WorkProgress()
            }
        }
        .onAppear {
            guard asset.mediaType == .video else { return }
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            request = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, info in
                guard info?[PHImageCancelledKey] as? Bool != true else { return }
                let loaded = item.map { AVPlayer(playerItem: $0) }
                Task { @MainActor in
                    player = loaded
                    unavailable = loaded == nil
                }
            }
        }
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
            player?.pause()
        }
    }
}

private struct FailedAssetImage: View {
    let asset: PHAsset
    let thumbnail: Bool
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: thumbnail ? .fill : .fit)
                    .accessibilityLabel(thumbnail ? "Thumbnail" : "Original photo")
            } else if thumbnail {
                Image(systemName: asset.mediaType == .video ? "video" : "photo").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else if unavailable {
                ContentUnavailableView("Photo unavailable", systemImage: "photo")
            } else {
                WorkProgress()
            }
        }
        .onAppear {
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let pixels: CGFloat = thumbnail ? 168 : 2048
            request = PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: pixels, height: pixels),
                contentMode: thumbnail ? .aspectFill : .aspectFit, options: options
            ) { result, info in
                guard info?[PHImageCancelledKey] as? Bool != true,
                      info?[PHImageResultIsDegradedKey] as? Bool != true else { return }
                Task { @MainActor in
                    image = result
                    unavailable = result == nil
                }
            }
        }
        .onDisappear {
            if let request { PHImageManager.default().cancelImageRequest(request) }
        }
    }
}
