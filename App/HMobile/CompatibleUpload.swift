import AVFoundation
import HMSDK
import ImageIO
import Photos
import UniformTypeIdentifiers

enum CompatibleUpload {
    struct Result: Sendable {
        let file: URL
        let mime: String
        let filename: String
        func clean() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    static func canConvert(_ entry: UploadQueue.Entry) -> Bool {
        entry.permanentFormatRefusal && (entry.mime.hasPrefix("image/") || entry.mime == "video/3gpp")
    }

    static func prepare(_ entry: UploadQueue.Entry, staged: URL?) async throws -> Result {
        let resource = photoResource(entry)
        var original: URL?
        if let (resource, name) = resource {
            do {
                original = try await PhotoSync.exportExact(resource, as: name)
                UploadLog.write("media diagnostic: Photos export succeeded; UTI \(resource.uniformTypeIdentifier)")
            } catch {
                record(error, at: "Photos original export")
            }
        }
        defer {
            if let original { try? FileManager.default.removeItem(at: original.deletingLastPathComponent()) }
        }
        describe(entry, original: original, staged: staged)
        let dir = URL.temporaryDirectory.appendingPathComponent("compatible-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let photo = entry.mime.hasPrefix("image/")
        let stem = (entry.filename as NSString).deletingPathExtension
        let result = Result(file: dir.appendingPathComponent(photo ? "copy.jpg" : "copy.mp4"),
                            mime: photo ? "image/jpeg" : "video/mp4",
                            filename: stem + (photo ? " (compatible).jpg" : " (compatible).mp4"))
        do {
            if photo {
                var saved = false
                for input in [original, staged].compactMap({ $0 }) where !saved {
                    if let image = CGImageSourceCreateWithURL(input as CFURL, nil) {
                        saved = writeJPEG(image, to: result.file)
                        UploadLog.write("media diagnostic: ImageIO render \(saved ? "succeeded" : "failed (status \(CGImageSourceGetStatus(image).rawValue))")")
                    }
                }
                if !saved, let asset = photoAsset(entry) {
                    let bytes = try await renderedPhoto(asset)
                    if let source = CGImageSourceCreateWithData(bytes as CFData, nil) { saved = writeJPEG(source, to: result.file) }
                    UploadLog.write("media diagnostic: Photos render \(saved ? "succeeded" : "failed")")
                }
                guard saved else { throw HMError.transport(translated("Could not render a JPEG copy")) }
            } else {
                guard let input = original ?? staged else { throw HMError.transport(translated("Could not read the original video")) }
                let named = dir.appendingPathComponent("original.3gp")
                try FileManager.default.copyItem(at: input, to: named)
                defer { try? FileManager.default.removeItem(at: named) }
                let asset = AVURLAsset(url: named)
                guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                    throw HMError.transport(translated("Could not open the original video"))
                }
                try await exporter.export(to: result.file, as: .mp4)
                UploadLog.write("media diagnostic: MP4 export succeeded")
            }
            return result
        } catch {
            record(error, at: "compatible export")
            result.clean()
            throw error
        }
    }

    private static func photoAsset(_ entry: UploadQueue.Entry) -> PHAsset? {
        guard let source = entry.source, source.hasPrefix(PhotoSync.prefix) else { return nil }
        let local = PhotoPart.split(String(source.dropFirst(PhotoSync.prefix.count))).base
        return PHAsset.fetchAssets(withLocalIdentifiers: [local], options: nil).firstObject
    }

    private static func photoResource(_ entry: UploadQueue.Entry) -> (PHAssetResource, String)? {
        guard let asset = photoAsset(entry), let source = entry.source else { return nil }
        return PhotoSync.resource(asset, PhotoPart.split(source).part)
    }

    private static func renderedPhoto(_ asset: PHAsset) async throws -> Data {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: info?[PHImageErrorKey] as? Error ?? HMError.transport("Photos returned no image data")) }
            }
        }
    }

    private static func writeJPEG(_ source: CGImageSource, to file: URL) -> Bool {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ] as CFDictionary),
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    private static func describe(_ entry: UploadQueue.Entry, original: URL?, staged: URL?) {
        for (role, url) in [("Photos original", original), ("staged", staged)] {
            guard let url else { continue }
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let matches = (try? UploadQueue.sha256(url)) == entry.sha256
            var format = ""
            if entry.mime.hasPrefix("image/") {
                if let image = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    let p = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
                    format = "; ImageIO type \(CGImageSourceGetType(image) as String? ?? "unknown"), status \(CGImageSourceGetStatus(image).rawValue), dimensions \(p?[kCGImagePropertyPixelWidth] ?? "?")x\(p?[kCGImagePropertyPixelHeight] ?? "?"), depth \(p?[kCGImagePropertyDepth] ?? "?")"
                } else {
                    format = "; ImageIO could not open"
                }
                if let handle = try? FileHandle(forReadingFrom: url) {
                    defer { try? handle.close() }
                    if let header = try? handle.read(upToCount: 12), header.count == 12,
                       header[4..<8] == Data("ftyp".utf8),
                       let brand = String(data: header[8..<12], encoding: .ascii),
                       brand.utf8.allSatisfy({ (32...126).contains($0) }) {
                        format += "; major brand \(brand)"
                    }
                }
            }
            UploadLog.write("media diagnostic: \(role), \(entry.mime), \(bytes) bytes; matches queued hash \(matches)\(format)")
        }
    }

    private static func record(_ error: Error, at stage: String) {
        let e = error as NSError
        UploadLog.write("media diagnostic: \(stage) failed (\(e.domain) \(e.code))")
    }
}
