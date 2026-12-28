import HMSDK
import AVFoundation
import HMSDK
import Foundation
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers

/// Provider files are copied before callbacks expire; Live Photo bytes are never re-encoded.
@MainActor enum ShareResources {
    static let passTypeIdentifier = "com.apple.pkpass"
    static let passMIME = "application/vnd.apple.pkpass"
    static let textMIME = "text/plain"

    struct File: Sendable { let url: URL; let name: String; let mime: String }
    struct Selection: Sendable { let files: [File]; let live: Bool }
    struct Handoff {
        let sent: Int
        let expected: Int
        let error: (any Error)?
        var complete: Bool { error == nil && sent == expected }
    }
    enum Failure: Error, LocalizedError {
        case unsupported, unreadableLive, incompleteLive, identifiers, unreadable
        var errorDescription: String? {
            switch self {
            case .unsupported: translated("Share text, an image, a PDF, a Wallet pass or a Live Photo.")
            case .unreadableLive: translated("The Live Photo could not be read. Its parts were not sent.")
            case .incompleteLive: translated("Both Live Photo parts are required. Its parts were not sent.")
            case .identifiers: translated("The Live Photo identifiers do not match. Its parts were not sent.")
            case .unreadable: translated("The shared file could not be read.")
            }
        }
    }
    static func load(_ provider: NSItemProvider) async throws -> Selection {
        let bundle = PHLivePhoto.readableTypeIdentifiersForItemProvider.first ?? "com.apple.live-photo-bundle"
        if provider.canLoadObject(ofClass: PHLivePhoto.self) || provider.hasItemConformingToTypeIdentifier(bundle)
            || provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier) {
            var live: PHLivePhoto?
            if provider.canLoadObject(ofClass: PHLivePhoto.self) {
                live = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: PHLivePhoto.self) { item, _ in continuation.resume(returning: item as? PHLivePhoto) }
                }
            }
            if live == nil {
                // Object-backed providers use the public NSSecureCoding item representation.
                let type = provider.hasItemConformingToTypeIdentifier(bundle) ? bundle : UTType.livePhoto.identifier
                live = await withCheckedContinuation { continuation in
                    provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in continuation.resume(returning: item as? PHLivePhoto) }
                }
            }
            guard let live else { throw Failure.unreadableLive }
            return try await export(live)
        }
        let identifier: String
        if provider.hasItemConformingToTypeIdentifier(passTypeIdentifier) { identifier = passTypeIdentifier }
        else if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) { identifier = UTType.pdf.identifier }
        else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) { identifier = UTType.image.identifier }
        else if let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) }).first(where: {
            $0 == .text || $0.conforms(to: .plainText)
        }) { return try await loadText(provider, type: type) }
        else { throw Failure.unsupported }
        let suggested = provider.suggestedName
        let file: File? = await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: identifier) { source, _ in
                guard let source else { continuation.resume(returning: nil); return }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-share-" + UUID().uuidString)
                var name = URL(fileURLWithPath: suggested ?? source.lastPathComponent).lastPathComponent
                if ["", "/", ".", ".."].contains(name) { name = "Shared" }
                if (name as NSString).pathExtension.isEmpty {
                    if identifier == passTypeIdentifier { name += ".pkpass" }
                    else if !source.pathExtension.isEmpty { name += "." + source.pathExtension }
                }
                let target = directory.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: target)
                    let mime = identifier == passTypeIdentifier ? passMIME :
                        (UTType(filenameExtension: target.pathExtension)?.preferredMIMEType ??
                         UTType(identifier)?.preferredMIMEType ?? "application/octet-stream")
                    continuation.resume(returning: File(url: target, name: name, mime: mime))
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    continuation.resume(returning: nil)
                }
            }
        }
        guard let file else { throw Failure.unreadable }
        return Selection(files: [file], live: false)
    }

    private static func loadText(_ provider: NSItemProvider, type: UTType) async throws -> Selection {
        var text: String?
        if provider.canLoadObject(ofClass: NSString.self) {
            text = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: NSString.self) { item, _ in
                    continuation.resume(returning: (item as? NSString).map { $0 as String })
                }
            }
        }
        if text == nil {
            text = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                    let encoding: String.Encoding = type == .utf16PlainText || type == .utf16ExternalPlainText ? .utf16 : .utf8
                    continuation.resume(returning: data.flatMap { String(data: $0, encoding: encoding) })
                }
            }
        }
        if text == nil {
            // Some host apps register an NSString item instead of a modern object or data representation.
            text = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                    continuation.resume(returning: (item as? String) ?? (item as? NSAttributedString)?.string)
                }
            }
        }
        guard let text, !text.isEmpty else { throw Failure.unreadable }
        try Task.checkCancellation()
        let name = translated("Shared text.txt")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-share-" + UUID().uuidString)
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw Failure.unreadable
        }
        return Selection(files: [File(url: url, name: name, mime: textMIME)], live: false)
    }

    static func export(_ live: PHLivePhoto) async throws -> Selection {
        let resources = PHAssetResource.assetResources(for: live)
        guard let still = resources.first(where: { $0.type == .photo || $0.type == .fullSizePhoto }),
              let motion = resources.first(where: { $0.type == .pairedVideo || $0.type == .fullSizePairedVideo }) else { throw Failure.incompleteLive }
        var files: [File] = []
        do {
            for resource in [still, motion] {
                let name = URL(fileURLWithPath: resource.originalFilename).lastPathComponent
                guard !["", "/", ".", ".."].contains(name) else { throw Failure.incompleteLive }
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hm-share-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(name)
                let options = PHAssetResourceRequestOptions(); options.isNetworkAccessAllowed = true
                let ok = await withCheckedContinuation { continuation in
                    PHAssetResourceManager.default().writeData(for: resource, toFile: target, options: options) { error in continuation.resume(returning: error == nil) }
                }
                guard ok else { try? FileManager.default.removeItem(at: directory); throw Failure.incompleteLive }
                files.append(File(url: target, name: name, mime: UTType(resource.uniformTypeIdentifier)?.preferredMIMEType ?? "application/octet-stream"))
            }
            let stillID = (CGImageSourceCreateWithURL(files[0].url as CFURL, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [String: Any])?[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]
            let identifier = stillID?["17"] as? String
            let metadata = try await AVURLAsset(url: files[1].url).loadMetadata(for: .quickTimeMetadata)
            var movieID: String?
            for item in metadata where item.identifier == .quickTimeMetadataContentIdentifier { movieID = try await item.load(.stringValue) }
            guard let identifier, !identifier.isEmpty, identifier == movieID else { throw Failure.identifiers }
            return Selection(files: files, live: true)
        } catch {
            cleanup(Selection(files: files, live: true))
            throw error
        }
    }
    static func handoff(_ selection: Selection, send: (File) async throws -> Void) async -> Handoff {
        var sent = 0
        for file in selection.files {
            do { try await send(file); sent += 1 }
            catch { return Handoff(sent: sent, expected: selection.files.count, error: error) }
        }
        return Handoff(sent: sent, expected: selection.files.count, error: nil)
    }
    static func cleanup(_ selection: Selection) {
        for directory in Set(selection.files.map { $0.url.deletingLastPathComponent() }) { try? FileManager.default.removeItem(at: directory) }
    }
}
