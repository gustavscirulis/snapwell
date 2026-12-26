import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Publish the same shared JPEG beside media created on iOS and macOS.
enum SharedThumbnailWriter {
    static func writeIfMissing(from source: URL, to destination: URL, isUsingiCloud: Bool) throws {
        guard ICloudFile.downloadState(of: destination, isUsingiCloud: isUsingiCloud) == .notPresent,
              let image = previewImage(at: source) else { return }
        let data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(encoder, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(encoder) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (data as Data).write(to: destination, options: .atomic)
    }

    private static func previewImage(at url: URL) -> CGImage? {
        if ["mp4", "mov", "m4v", "avi", "webm"].contains(url.pathExtension.lowercased()) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 800, height: 800)
            return (try? generator.copyCGImage(at: .zero, actualTime: nil))
                ?? (try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil))
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 800,
        ] as CFDictionary)
    }
}
