// Invented PhotoKit library for scripts/media-acceptance-probe, never a real device.
import UIKit
import Photos
import CryptoKit

@main struct FixtureMain {
    static func main() { UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(FixtureDelegate.self)) }
}
final class FixtureDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { try? String(describing: error).write(to: URL.documentsDirectory.appendingPathComponent("error.txt"), atomically: true, encoding: .utf8); exit(1) }
        }
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Fixture", sessionRole: session.role)
        config.delegateClass = FixtureScene.self
        return config
    }
    @MainActor func run() async throws {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("seed") {
            var ids: [String] = []
            for i in 0..<13 {
                let file = Bundle.main.url(forResource: "pattern-\(i)", withExtension: "png")!
                var id = ""
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.creationDate = Date(timeIntervalSince1970: 1_600_000_000)
                    request.addResource(with: .photo, fileURL: file, options: nil)
                    request.isFavorite = i == 0
                    id = request.placeholderForCreatedAsset!.localIdentifier
                }
                ids.append(id)
            }
            try await Task.sleep(for: .seconds(1))
            let synced = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            let kept = PHAsset.fetchAssets(withLocalIdentifiers: [ids[1]], options: nil)
            var albumID = ""
            try await PHPhotoLibrary.shared().performChanges {
                let sync = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "Invented sync")
                sync.addAssets(synced)
                albumID = sync.placeholderForCreatedAssetCollection.localIdentifier
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: "Invented keep")
                album.addAssets(kept)
            }
            UserDefaults.standard.set(ids, forKey: "owned")
            UserDefaults.standard.set(albumID, forKey: "album")
            try albumID.write(to: URL.documentsDirectory.appendingPathComponent("album.txt"), atomically: true, encoding: .utf8)
        }
        if args.contains("extend") {
            var liveID = ""
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = Date(timeIntervalSince1970: 1_600_000_000)
                request.addResource(with: .photo, fileURL: Bundle.main.url(forResource: "Invented", withExtension: "jpg")!, options: nil)
                request.addResource(with: .pairedVideo, fileURL: Bundle.main.url(forResource: "Invented", withExtension: "mov")!, options: nil)
                let placeholder = request.placeholderForCreatedAsset!
                liveID = placeholder.localIdentifier
                let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [UserDefaults.standard.string(forKey: "album")!], options: nil).firstObject!
                PHAssetCollectionChangeRequest(for: collection)!.addAssets([placeholder] as NSArray)
            }
            UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: "owned") ?? []) + [liveID], forKey: "owned")
            let ids = UserDefaults.standard.stringArray(forKey: "owned") ?? []
            guard ids.count > 3, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [ids[3]], options: nil).firstObject else {
                throw NSError(domain: "Fixture.editAsset", code: 1)
            }
            let input: PHContentEditingInput = try await withCheckedThrowingContinuation { continuation in
                asset.requestContentEditingInput(with: nil) { input, _ in
                    if let input { continuation.resume(returning: input) }
                    else { continuation.resume(throwing: NSError(domain: "Fixture", code: 1)) }
                }
            }
            let output = PHContentEditingOutput(contentEditingInput: input)
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 96))
            try renderer.jpegData(withCompressionQuality: 0.9) { context in
                UIColor.purple.setFill(); context.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
                UIColor.yellow.setFill(); context.fill(CGRect(x: 10, y: 10, width: 24, height: 40))
            }.write(to: output.renderedContentURL)
            output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.novak.invented", formatVersion: "1", data: Data("invented edit".utf8))
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest(for: asset).contentEditingOutput = output }
        }
        if let id = UserDefaults.standard.string(forKey: "album"), let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            try String(PHAsset.fetchAssets(in: album, options: nil).count).write(to: URL.documentsDirectory.appendingPathComponent("album-count.txt"), atomically: true, encoding: .utf8)
        }
        var manifest: [[String: Any]] = []
        let all = PHAsset.fetchAssets(withLocalIdentifiers: UserDefaults.standard.stringArray(forKey: "owned") ?? [], options: nil)
        for i in 0..<all.count {
            let asset = all.object(at: i)
            var parts: [[String: Any]] = []
            for r in PHAssetResource.assetResources(for: asset) where [.photo, .video, .pairedVideo, .fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo].contains(r.type) {
                let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    PHAssetResourceManager.default().writeData(for: r, toFile: file, options: nil) { error in
                        if let error { c.resume(throwing: error) } else { c.resume() }
                    }
                }
                let data = try Data(contentsOf: file)
                parts.append(["type":r.type.rawValue,"filename":r.originalFilename,"sha256":SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined(),"bytes":data.count])
                try FileManager.default.removeItem(at: file)
            }
            manifest.append(["id":asset.localIdentifier,"favorite":asset.isFavorite,"live":asset.mediaSubtypes.contains(.photoLive),"edited":asset.hasAdjustments,"parts":parts])
        }
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted,.sortedKeys]).write(to: URL.documentsDirectory.appendingPathComponent("manifest.json"))
    }
}

final class FixtureScene: NSObject, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        window = UIWindow(windowScene: scene); window?.rootViewController = UIViewController(); window?.makeKeyAndVisible()
    }
}
