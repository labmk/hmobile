// Invented pixels only; regenerate with xcrun --sdk macosx swift <this-file> <directory>.
import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
guard CommandLine.arguments.count == 2 else { fatalError("Usage: make-live-share-fixture.swift <output-directory>") }
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let identifier = "5F781D25-AE99-4B15-844B-11597C51D5AE"
let still = dir.appendingPathComponent("Invented.jpg"), movie = dir.appendingPathComponent("Invented.mov")
try? FileManager.default.removeItem(at: movie)
let color = CGColorSpaceCreateDeviceRGB()
let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
let destination = CGImageDestinationCreateWithURL(still as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyMakerAppleDictionary: ["17": identifier]] as CFDictionary)
precondition(CGImageDestinationFinalize(destination))
let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
let contentID = AVMutableMetadataItem(); contentID.identifier = .quickTimeMetadataContentIdentifier; contentID.value = identifier as NSString
writer.metadata = [contentID]
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 128])
let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 128])
writer.add(input)
let specification: [String: Any] = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time", kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: "com.apple.metadata.datatype.int8"]
var format: CMFormatDescription?
precondition(CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &format) == noErr)
let timeInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
let timed = AVAssetWriterInputMetadataAdaptor(assetWriterInput: timeInput); writer.add(timeInput)
precondition(writer.startWriting()); writer.startSession(atSourceTime: .zero)
for frame in 0..<30 {
 while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
 var buffer: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &buffer)
 CVPixelBufferLockBaseAddress(buffer!, [])
 let bytes = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
 for i in 0..<(CVPixelBufferGetBytesPerRow(buffer!) * 128 / 4) { bytes[i*4] = 255; bytes[i*4+1] = 230; bytes[i*4+2] = UInt8(frame*5); bytes[i*4+3] = 40 }
 CVPixelBufferUnlockBaseAddress(buffer!, [])
 precondition(pixels.append(buffer!, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
}
let moment = AVMutableMetadataItem(); moment.identifier = AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.still-image-time"); moment.dataType = "com.apple.metadata.datatype.int8"; moment.value = NSNumber(value: Int8(0))
precondition(timed.append(AVTimedMetadataGroup(items: [moment], timeRange: CMTimeRange(start: CMTime(value: 15, timescale: 30), duration: CMTime(value: 1, timescale: 30)))))
input.markAsFinished(); timeInput.markAsFinished()
await writer.finishWriting()
precondition(writer.status == .completed)
let source = CGImageSourceCreateWithURL(still as CFURL, nil)!
let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
print("invented still identifier", (props[kCGImagePropertyMakerAppleDictionary] as? NSDictionary)?["17"] ?? "ABSENT")
print("invented motion bytes", try Data(contentsOf: movie).count)
