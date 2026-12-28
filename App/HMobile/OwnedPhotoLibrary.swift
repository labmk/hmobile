import CoreImage
import Foundation
import ImageIO
import HMSDK
import Photos
import UniformTypeIdentifiers

/// PhotoKit only, shared with the synthetic bridge checks. It never searches album titles.
struct OwnedPhotoLibrary: AlbumPhotoLibrary {
    private final class Reservation: @unchecked Sendable {
        var id: String?
        var journalFailed = false
    }
    func authorized() async -> Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }
    func assetExists(_ id: String) async -> Bool { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject != nil }
    func albumExists(_ id: String) async -> Bool {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else { return false }
        return album.assetCollectionType == .album && album.assetCollectionSubtype == .albumRegular
    }
    func albumContents(_ id: String) async -> LocalAlbumContents? {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular,
              let title = album.localizedTitle else { return nil }
        var assets: [String] = []
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
            assets.append(asset.localIdentifier)
        }
        return LocalAlbumContents(title: title, assets: assets)
    }
    private struct History {
        let token: Data
        var baseline = true
        var added: Set<String> = []
        var changed: Set<String> = []
        var deleted: Set<String> = []
    }

    private static func history(since encoded: Data?, type: PHObjectType) throws -> History {
        let library = PHPhotoLibrary.shared()
        let upper = library.currentChangeToken
        var observation = History(token: try NSKeyedArchiver.archivedData(withRootObject: upper, requiringSecureCoding: true))
        if let encoded, let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: PHPersistentChangeToken.self, from: encoded) {
            do {
                for change in try library.fetchPersistentChanges(since: token) {
                    let details = try change.changeDetails(for: type)
                    observation.added.formUnion(details.insertedLocalIdentifiers)
                    observation.changed.formUnion(details.updatedLocalIdentifiers)
                    observation.deleted.formUnion(details.deletedLocalIdentifiers)
                }
                observation.baseline = false
            } catch {
                // Incomplete or expired history is a new starting point, never a delete.
            }
        }
        return observation
    }

    func deletionHistory(since encoded: Data?) async throws -> PhotoLibraryDeletionChanges {
        try await Task.detached {
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            let history = try Self.history(since: encoded, type: .asset)
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            return PhotoLibraryDeletionChanges(token: history.token, baseline: history.baseline, deleted: history.deleted)
        }.value
    }

    func visibleAssetsForDeleteHistory(_ ids: Set<String>) async throws -> Set<String> {
        try await Task.detached {
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            let options = PHFetchOptions()
            options.includeHiddenAssets = true
            var visible: Set<String> = []
            PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: options).enumerateObjects { asset, _, _ in
                visible.insert(asset.localIdentifier)
            }
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            return visible
        }.value
    }

    func albumHistory(since encoded: Data?) async throws -> AlbumLibraryChanges {
        try await Task.detached {
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            let history = try Self.history(since: encoded, type: .assetCollection)
            let added = history.added, changed = history.changed, deleted = history.deleted, baseline = history.baseline
            let touched = added.union(changed).subtracting(deleted)
            // Change details include folder/smart IDs as well as regular albums.
            // Fetch regular collections by type before querying album-specific selectors.
            let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
            var current: [String: LocalAlbumContents] = [:]
            collections.enumerateObjects { album, _, _ in
                let id = album.localIdentifier
                guard (baseline || touched.contains(id)),
                      album.canPerform(.delete), album.canPerform(.rename), album.canPerform(.addContent),
                      album.canPerform(.removeContent), let title = album.localizedTitle else { return }
                var assets: [String] = []
                PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in assets.append(asset.localIdentifier) }
                current[id] = LocalAlbumContents(title: title, assets: assets)
            }
            guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { throw CarriedError.unavailable }
            return AlbumLibraryChanges(token: history.token, baseline: baseline, inserted: added, deleted: deleted, current: current)
        }.value
    }

    func albumMembers(_ id: String) -> Set<String>? {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular else { return nil }
        var members: Set<String> = []
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
            members.insert(asset.localIdentifier)
        }
        return members
    }
    func resolve(source: String) async -> String? {
        let base = PhotoPart.split(source).base
        let id: String?
        if base.hasPrefix("ios-local:") { id = String(base.dropFirst("ios-local:".count)) }
        else if base.hasPrefix("ios-cloud:") {
            let cloud = PHCloudIdentifier(stringValue: String(base.dropFirst("ios-cloud:".count)))
            if case .success(let local)? = PHPhotoLibrary.shared().localIdentifierMappings(for: [cloud])[cloud] { id = local } else { id = nil }
        } else { id = nil }
        guard let id, await assetExists(id) else { return nil }
        return id
    }
    func create(_ creation: AlbumCreation, reserve: @escaping @Sendable (String) throws -> Void) async throws -> String {
        guard await authorized() else { throw AlbumMutationError.refused(translated("Full Photos access is required")) }
        // PhotoKit may rewrite metadata for a data-based import. Hand over an owned file
        // copy, preserving exact original bytes while keeping the verified retry object.
        var importFile: URL?
        if case .asset(let file, let mime) = creation {
            let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(UTType(mimeType: mime)?.preferredFilenameExtension ?? "dat")
            do { try FileManager.default.copyItem(at: file, to: destination); importFile = destination }
            catch { throw AlbumMutationError.refused(translated("Cannot prepare the Photos original")) }
        }
        defer { if let importFile { try? FileManager.default.removeItem(at: importFile) } }
        let preparedFile = importFile
        guard !Task.isCancelled else { throw AlbumMutationError.refused(translated("Photos creation was paused before submission")) }
        let result = Reservation()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                switch creation {
                case .album(let title):
                    result.id = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).placeholderForCreatedAssetCollection.localIdentifier
                case .asset(_, let mime):
                    let request = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    let type = UTType(mimeType: mime)
                    options.uniformTypeIdentifier = type?.identifier
                    options.shouldMoveFile = true
                    options.originalFilename = "Original." + (type?.preferredFilenameExtension ?? "dat")
                    request.addResource(with: mime.hasPrefix("video/") ? .video : .photo, fileURL: preparedFile!, options: options)
                    result.id = request.placeholderForCreatedAsset?.localIdentifier
                }
                if let id = result.id {
                    do { try reserve(id) } catch { result.journalFailed = true }
                }
            }
        } catch {
            if result.journalFailed { throw AlbumMutationError.uncertain(translated("Photos ownership could not be saved. No duplicate will be created.")) }
            throw AlbumMutationError.refused(error.localizedDescription)
        }
        guard !result.journalFailed, let id = result.id else { throw AlbumMutationError.uncertain(translated("Photos creation has no confirmed ownership record")) }
        return id
    }
    func replaceAlbum(_ id: String, title: String, assets: [String]) async throws {
        guard await authorized(), let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else { throw CarriedError.unavailable }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: assets, options: nil)
        var byID: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        guard assets.allSatisfy({ byID[$0] != nil }) else { throw CarriedError.unavailable }
        let ordered = assets.compactMap { byID[$0] }
        let old = PHAsset.fetchAssets(in: album, options: nil)
        var oldIDs: [String] = []
        old.enumerateObjects { asset, _, _ in oldIDs.append(asset.localIdentifier) }
        if oldIDs == assets && album.localizedTitle == title { return }
        guard album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular,
              album.canPerform(.rename), album.canPerform(.removeContent),
              album.canPerform(.addContent), album.canPerform(.rearrangeContent) else {
            throw AlbumMutationError.refused(translated("Photos does not allow this album to be changed"))
        }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            guard let request = PHAssetCollectionChangeRequest(for: album, assets: old) else { return }
            request.title = title
            request.removeAssets(old)
            if !ordered.isEmpty { request.insertAssets(ordered as NSArray, at: IndexSet(integersIn: 0..<ordered.count)) }
        }
        // Independently read back identity, title and member order. A success callback alone
        // cannot establish that the requested replacement was supported by this library.
        guard let current = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject,
              current.localizedTitle == title else { throw CarriedError.storage("Photos album title was not confirmed") }
        var actual: [String] = []
        PHAsset.fetchAssets(in: current, options: nil).enumerateObjects { asset, _, _ in actual.append(asset.localIdentifier) }
        guard actual == assets else { throw CarriedError.storage("Photos album order was not confirmed") }
    }
    func existingAssets(_ ids: Set<String>) -> Set<String> {
        var existing: Set<String> = []
        PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil).enumerateObjects { asset, _, _ in
            existing.insert(asset.localIdentifier)
        }
        return existing
    }

    /// Photos presents its system confirmation. A refusal throws and the durable request stays pending.
    func deleteAssets(_ ids: Set<String>) async throws -> Set<String> {
        guard await authorized() else { throw AlbumMutationError.refused(translated("Full Photos access is required")) }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: nil)
        if assets.count > 0 {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
        }
        guard await authorized() else { throw AlbumMutationError.refused(translated("Full Photos access is required")) }
        return ids.subtracting(existingAssets(ids))
    }

    func deleteAlbum(_ id: String) async throws {
        guard await authorized() else { throw CarriedError.unavailable }
        let albums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil)
        guard let album = albums.firstObject else { return }
        guard album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular,
              album.canPerform(.delete) else { throw AlbumMutationError.refused(translated("Photos does not allow this album to be removed")) }
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges { PHAssetCollectionChangeRequest.deleteAssetCollections([album] as NSArray) }
        guard !(await albumExists(id)) else { throw CarriedError.storage("Photos album removal was not confirmed") }
        // PHAssetChangeRequest.deleteAssets is intentionally never used here.
    }
}

extension OwnedPhotoLibrary: PhotoCorrectionLibrary {
    private static let correctionFormat = "hm.photo.correction"

    func correctionEdit(_ id: String) async throws -> PhotoCorrectionEdit {
        guard await authorized() else { throw CarriedError.unavailable }
        guard let asset = Self.correctionAsset(id) else { return .absent }
        let input = try await Self.correctionInput(asset, network: false)
        return Self.correctionEdit(input, asset: asset)
    }

    func writeCorrection(_ png: Data, for id: String, originalDigest: String, mark: PhotoCorrectionMark,
                         replacing expected: PhotoCorrectionEdit,
                         allowWrite: @Sendable () async -> Bool) async throws {
        guard await authorized(), let asset = Self.correctionAsset(id),
              let original = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo }) else {
            throw AlbumMutationError.refused(translated("The original photo is unavailable on this iPhone."))
        }
        let input = try await Self.correctionInput(asset, network: false)
        guard Self.correctionEdit(input, asset: asset) == expected else {
            throw AlbumMutationError.refused(translated("The photo was edited in Photos."))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("original")
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        do {
            try await PHAssetResourceManager.default().writeData(for: original, toFile: file, options: options)
        } catch {
            throw AlbumMutationError.refused(translated("Photos does not have the original on this iPhone."))
        }
        guard try UploadQueue.sha256(file) == originalDigest else {
            throw AlbumMutationError.refused(translated("The original photo no longer matches its HMFoto receipt."))
        }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let originalURL = input.fullSizeImageURL,
              let originalSource = CGImageSourceCreateWithURL(originalURL as CFURL, nil),
              let dimensions = CGImageSourceCopyPropertiesAtIndex(originalSource, 0, nil) as? [CFString: Any],
              let width = dimensions[kCGImagePropertyPixelWidth] as? Int,
              let height = dimensions[kCGImagePropertyPixelHeight] as? Int else {
            throw AlbumMutationError.refused(translated("The photo's full image size could not be verified."))
        }
        let swapped = (5...8).contains(Int(input.fullSizeImageOrientation))
        guard image.width == (swapped ? height : width), image.height == (swapped ? width : height) else {
            throw AlbumMutationError.refused(translated("The correction does not match the photo's full size."))
        }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: Self.correctionFormat, formatVersion: "1",
                                                 data: try JSONEncoder().encode(mark))
        if asset.mediaSubtypes.contains(.photoLive), let live = PHLivePhotoEditingContext(livePhotoEditingInput: input) {
            // The server PNG is already upright. Return it to the Live Photo
            // renderer's frame coordinates and preserve every motion frame.
            let oriented = CIImage(cgImage: image).oriented(Self.inverse(live.orientation))
            live.frameProcessor = { frame, _ in
                guard frame.type == .photo else { return frame.image }
                let scaled = oriented.transformed(by: .init(scaleX: frame.renderScale, y: frame.renderScale))
                return scaled.transformed(by: .init(translationX: frame.image.extent.minX - scaled.extent.minX,
                                                    y: frame.image.extent.minY - scaled.extent.minY))
            }
            try await live.saveLivePhoto(to: output, options: nil)
        } else {
            guard !asset.mediaSubtypes.contains(.photoLive),
                  let destination = CGImageDestinationCreateWithURL(output.renderedContentURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw AlbumMutationError.refused(translated("Photos could not prepare the corrected photo."))
            }
            let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            let transferable = [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary,
                                kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary]
            var properties = sourceProperties.filter { transferable.contains($0.key) }
            properties[kCGImagePropertyOrientation] = 1
            properties[kCGImageDestinationLossyCompressionQuality] = 1
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw AlbumMutationError.refused(translated("Photos could not encode the corrected photo."))
            }
        }
        try Task.checkCancellation()
        guard await allowWrite(), await authorized(),
              let latest = Self.correctionAsset(id), latest.modificationDate == asset.modificationDate else {
            throw AlbumMutationError.refused(translated("The Photos library changed during correction."))
        }
        // PhotoKit runs this block on its own transaction queue.
        try await Self.commitCorrection(output, asset: latest)
        guard try await correctionEdit(id) == .correction(mark) else {
            throw AlbumMutationError.uncertain(translated("The Photos edit could not be verified."))
        }
    }

    func revertCorrection(_ id: String, matching mark: PhotoCorrectionMark,
                          allowWrite: @Sendable () async -> Bool) async throws -> Bool {
        guard let asset = Self.correctionAsset(id), try await correctionEdit(id) == .correction(mark),
              await allowWrite(), await authorized(), let latest = Self.correctionAsset(id),
              latest.modificationDate == asset.modificationDate else { return false }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: latest).revertAssetContentToOriginal()
        }
        return try await correctionEdit(id) == .original
    }

    private static func correctionAsset(_ id: String) -> PHAsset? {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options).firstObject,
              asset.mediaType == .image else { return nil }
        return asset
    }

    private static func correctionEdit(_ input: PHContentEditingInput, asset: PHAsset) -> PhotoCorrectionEdit {
        if let adjustment = input.adjustmentData {
            guard adjustment.formatIdentifier == correctionFormat, adjustment.formatVersion == "1",
                  let mark = try? JSONDecoder().decode(PhotoCorrectionMark.self, from: adjustment.data) else { return .otherEdit }
            return .correction(mark)
        }
        return PHAssetResource.assetResources(for: asset).contains { $0.type == .fullSizePhoto } ? .otherEdit : .original
    }

    /// The callback transfers a read-only Photos input into the editing task.
    private struct ReceivedCorrectionInput: @unchecked Sendable {
        let value: PHContentEditingInput
    }

    private static func correctionInput(_ asset: PHAsset, network: Bool) async throws -> PHContentEditingInput {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = network
        options.canHandleAdjustmentData = { _ in true }
        let input = await withCheckedContinuation { (continuation: CheckedContinuation<ReceivedCorrectionInput?, Never>) in
            asset.requestContentEditingInput(with: options) { value, _ in
                continuation.resume(returning: value.map { ReceivedCorrectionInput(value: $0) })
            }
        }
        guard let input else { throw CarriedError.unavailable }
        return input.value
    }

    private static func commitCorrection(_ output: PHContentEditingOutput, asset: PHAsset) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).contentEditingOutput = output
        }
    }

    private static func inverse(_ orientation: CGImagePropertyOrientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .left: return .right
        case .right: return .left
        default: return orientation
        }
    }
}
