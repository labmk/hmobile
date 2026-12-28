import AVFoundation
import CryptoKit
import ImageIO
import Photos
import UniformTypeIdentifiers
import XCTest

final class LiveSaveChecks: XCTestCase {
    private func fixture(_ ext: String) throws -> URL {
        let bundle = Bundle(for: Self.self)
        if let file = bundle.url(forResource: "Invented", withExtension: ext) { return file }
        let files = FileManager.default.enumerator(at: bundle.bundleURL, includingPropertiesForKeys: nil)!
        return try XCTUnwrap(files.compactMap { $0 as? URL }.first { $0.lastPathComponent == "Invented." + ext })
    }
    private func identifier(_ photo: URL) throws -> String? {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(photo as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        return (properties?[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any])?["17"] as? String
    }
    @MainActor private func samples(_ url: URL, _ type: AVMediaType) async throws -> [Data] {
        let asset = AVURLAsset(url: url)
        var result: [Data] = []
        for track in try await asset.loadTracks(withMediaType: type) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output); XCTAssertTrue(reader.startReading())
            while let sample = output.copyNextSampleBuffer() {
                if let buffer = CMSampleBufferGetDataBuffer(sample) {
                    var data = Data(count: CMBlockBufferGetDataLength(buffer))
                    let status = data.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
                    XCTAssertEqual(status, noErr); result.append(data)
                }
            }
            XCTAssertEqual(reader.status, .completed)
        }
        return result
    }
    @MainActor func testReconstructConvertedStillAndPreserveMotionSamples() async throws {
        let original = try fixture("jpg"), movie = try fixture("mov")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(original as CFURL, nil))
        let jpeg = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                                  [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let input = Data(referencing: jpeg), video = try Data(contentsOf: movie), originalBytes = try Data(contentsOf: original)
        let mismatch = NSMutableData()
        let mismatchedDestination = try XCTUnwrap(CGImageDestinationCreateWithData(mismatch, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(mismatchedDestination, try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                                  [kCGImagePropertyMakerAppleDictionary: ["17": "00000000-0000-0000-0000-000000000001"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(mismatchedDestination))
        for still in [input, originalBytes, Data(referencing: mismatch)] {
            let pair = try await LivePhotoSave.prepare(photo: still, video: video)
            defer { pair.cleanup() }
            let id = try XCTUnwrap(identifier(pair.still))
            XCTAssertNotEqual(id, try identifier(original))
            XCTAssertNotEqual(id, "00000000-0000-0000-0000-000000000001")
            let metadata = try await AVURLAsset(url: pair.motion).load(.metadata)
            let contentID = try XCTUnwrap(metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier })
            let movieID = try await contentID.load(.stringValue)
            XCTAssertEqual(id, movieID)
            let oldVideo = try await samples(movie, .video), newVideo = try await samples(pair.motion, .video)
            XCTAssertFalse(oldVideo.isEmpty); XCTAssertEqual(oldVideo, newVideo)
            let oldTimed = try await samples(movie, .metadata), newTimed = try await samples(pair.motion, .metadata)
            XCTAssertFalse(oldTimed.isEmpty); XCTAssertEqual(oldTimed, newTimed)
            let reconstructed: PHLivePhoto? = await withCheckedContinuation { continuation in
                PHLivePhoto.request(withResourceFileURLs: [pair.still, pair.motion], placeholderImage: nil,
                                    targetSize: .zero, contentMode: .aspectFit) { live, info in
                    if info[PHLivePhotoInfoIsDegradedKey] as? Bool == true { return }
                    continuation.resume(returning: live)
                }
            }
            XCTAssertEqual(try XCTUnwrap(reconstructed).size, CGSize(width: 128, height: 128))
            if still == input {
                let rebuilt = try XCTUnwrap(CGImageSourceCreateWithURL(pair.still as CFURL, nil))
                let properties = CGImageSourceCopyPropertiesAtIndex(rebuilt, 0, nil) as? [String: Any]
                let exif = properties?[kCGImagePropertyExifDictionary as String] as? [String: Any]
                XCTAssertEqual(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String, "2020:01:02 03:04:05")
            }
        }
        XCTAssertEqual(try Data(contentsOf: movie), video)
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
    }
    @MainActor func testInvalidPairFailsAndCleansTemporaryFiles() async throws {
        func directories() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("live-save-") })
        }
        let before = try directories()
        for (photo, movie) in [(Data([1,2,3]), try Data(contentsOf: fixture("mov"))),
                               (try Data(contentsOf: fixture("jpg")), Data([1,2,3]))] {
            do { let pair = try await LivePhotoSave.prepare(photo: photo, video: movie); pair.cleanup(); XCTFail("Invalid pair accepted") }
            catch { }
        }
        XCTAssertEqual(try directories(), before)
    }
}
