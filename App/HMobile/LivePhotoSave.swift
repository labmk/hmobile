import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Rebuild a downloaded pair, including JPEGs whose server conversion lost MakerApple17.
/// This is only for Save Live Photo. Ordinary originals and upload resources stay untouched.
enum LivePhotoSave {
    struct Pair {
        let directory: URL
        let still: URL
        let motion: URL
        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }
    enum Failure: Error { case invalidStill, invalidMovie, exportFailed }

    nonisolated static func prepare(photo: Data, video: Data) async throws -> Pair {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("live-save-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pair = Pair(directory: directory, still: directory.appendingPathComponent("Live.jpg"),
                        motion: directory.appendingPathComponent("Live.mov"))
        do {
            let identifier = UUID().uuidString
            guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
                  let type = CGImageSourceGetType(source),
                  let destination = CGImageDestinationCreateWithURL(pair.still as CFURL, type, 1, nil) else { throw Failure.invalidStill }
            var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:]
            var apple = properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
            apple["17"] = identifier
            properties[kCGImagePropertyMakerAppleDictionary as String] = apple
            CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.invalidStill }

            let input = directory.appendingPathComponent("Source.mov")
            try video.write(to: input)
            let asset = AVURLAsset(url: input)
            guard !(try await asset.loadTracks(withMediaType: .video)).isEmpty else { throw Failure.invalidMovie }
            guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw Failure.invalidMovie }
            let metadata = try await asset.load(.metadata).filter { $0.identifier != .quickTimeMetadataContentIdentifier }
            let contentID = AVMutableMetadataItem()
            contentID.identifier = .quickTimeMetadataContentIdentifier
            contentID.value = identifier as NSString
            contentID.dataType = kCMMetadataBaseDataType_UTF8 as String
            exporter.metadata = metadata + [contentID]
            exporter.outputURL = pair.motion
            exporter.outputFileType = .mov
            // Passthrough keeps compressed video/audio and the timed still-image metadata track.
            await withCheckedContinuation { continuation in
                exporter.exportAsynchronously { continuation.resume() }
            }
            guard exporter.status == .completed else { throw exporter.error ?? Failure.exportFailed }
            try FileManager.default.removeItem(at: input)
            return pair
        } catch {
            pair.cleanup()
            throw error
        }
    }
}
