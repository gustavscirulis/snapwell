import UIKit
import Foundation
import AVFoundation

enum PickedMedia {
    /// A staged copy of the original file.
    case image(URL)
    case video(URL)

    var stagedURL: URL {
        switch self {
        case .image(let url), .video(let url): url
        }
    }
}

/// Writes images and sidecar JSON directly to the iCloud container.
/// Reuses the same ID and metadata format as the Share Extension.
enum ImageImportService {

    struct ImportResult {
        let importedIDs: [String]
        let failureCount: Int
        var successCount: Int { importedIDs.count }
    }

    /// Import in picker order. The progress callback runs after each selected item.
    @MainActor
    static func importItems(
        _ items: [PickedMedia],
        to rootURL: URL,
        spaceId: String? = nil,
        progress: ((Int, Int) -> Void)? = nil
    ) async -> ImportResult {
        var importedIDs: [String] = []
        var failure = 0
        for (index, item) in items.enumerated() {
            switch item {
            case .image(let stagedURL):
                let imported = await Task.detached(priority: .userInitiated) {
                    importImageFile(stagedURL, to: rootURL, spaceId: spaceId)
                }.value
                if let imported {
                    importedIDs.append(imported)
                } else {
                    failure += 1
                }
                try? FileManager.default.removeItem(at: stagedURL)
            case .video(let stagedURL):
                let imported = await Task.detached(priority: .userInitiated) {
                    await importVideo(stagedURL, to: rootURL, spaceId: spaceId)
                }.value
                if let imported {
                    importedIDs.append(imported)
                } else {
                    failure += 1
                }
                try? FileManager.default.removeItem(at: stagedURL)
            }
            progress?(index + 1, items.count)
            await Task.yield()
        }
        return ImportResult(importedIDs: importedIDs, failureCount: failure)
    }

    /// These return the ID of the new item, or nil when it couldn't be imported.
    private static func importVideo(_ source: URL, to rootURL: URL, spaceId: String?) async -> String? {
        let ext = source.pathExtension.lowercased()
        guard ["mp4", "mov", "m4v", "avi", "webm"].contains(ext) else { return nil }
        let fm = FileManager.default
        let id = UUID().uuidString
        let mediaDir = rootURL.appendingPathComponent("images", isDirectory: true)
        let metadataDir = rootURL.appendingPathComponent("metadata", isDirectory: true)
        let thumbnailDir = rootURL.appendingPathComponent("thumbnails", isDirectory: true)
        let mediaURL = mediaDir.appendingPathComponent("\(id).\(ext)")
        let metadataURL = metadataDir.appendingPathComponent("\(id).json")
        let thumbnailURL = thumbnailDir.appendingPathComponent("\(id).jpg")
        var committed = false
        defer {
            if !committed {
                try? fm.removeItem(at: mediaURL)
                try? fm.removeItem(at: metadataURL)
                try? fm.removeItem(at: thumbnailURL)
            }
        }
        do {
            for directory in [mediaDir, metadataDir, thumbnailDir] {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let asset = AVURLAsset(url: source)
            let duration = try await asset.load(.duration).seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1200, height: 1200)
            let frame: CGImage
            do {
                frame = try generator.copyCGImage(at: .zero, actualTime: nil)
            } catch {
                let fallbackSecond = duration.isFinite ? min(max(duration / 2, 0), 1) : 1
                let fallbackTime = CMTime(seconds: fallbackSecond, preferredTimescale: 600)
                frame = try generator.copyCGImage(at: fallbackTime, actualTime: nil)
            }
            guard let thumbnail = UIImage(cgImage: frame).jpegData(compressionQuality: 0.85) else { return nil }
            var width = frame.width
            var height = frame.height
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let display = CGRect(origin: .zero, size: size).applying(transform).standardized
                if display.width > 0, display.height > 0 {
                    width = Int(display.width)
                    height = Int(display.height)
                }
            }

            let embeddedMetadata = try? await EmbeddedVideoMetadataReader.read(from: asset)
            try fm.copyItem(at: source, to: mediaURL)
            try thumbnail.write(to: thumbnailURL, options: .atomic)
            let sidecar = SidecarMetadata(
                id: id, type: "video", width: width, height: height,
                createdAt: Date(), duration: duration.isFinite ? duration : nil,
                spaceIds: spaceId.map { [$0] }, imageContext: nil, imageSummary: nil,
                patterns: nil, sourceURL: nil, analyzedAt: nil,
                embeddedVideoMetadata: embeddedMetadata
            )
            try SidecarWriteService.writeImportedSidecar(sidecar, to: metadataURL)
            committed = true
            return id
        } catch {
            print("[ImageImport] Failed to import video: \(error)")
            return nil
        }
    }

    /// Keeps the original file when both apps can open it. Other formats, such as RAW, become PNG.
    private static func importImageFile(_ source: URL, to rootURL: URL, spaceId: String?) -> String? {
        autoreleasepool {
            if let original = OriginalImage(contentsOf: source) {
                return writeImage(
                    ext: original.fileExtension, width: original.width, height: original.height,
                    to: rootURL, spaceId: spaceId
                ) { try FileManager.default.copyItem(at: source, to: $0) }
            }
            guard let image = UIImage(contentsOfFile: source.path) else { return nil }
            return writePNG(image, to: rootURL, spaceId: spaceId)
        }
    }

    /// Import images that have no original file. They are stored as PNG.
    /// If `spaceId` is provided, the sidecar will reference that space membership.
    static func importImages(_ images: [UIImage], to rootURL: URL, spaceId: String? = nil) async -> ImportResult {
        var importedIDs: [String] = []
        var failure = 0
        for image in images {
            if let id = autoreleasepool(invoking: { writePNG(image, to: rootURL, spaceId: spaceId) }) {
                importedIDs.append(id)
            } else {
                failure += 1
            }

            // Yield between images to keep UI responsive
            await Task.yield()
        }

        return ImportResult(importedIDs: importedIDs, failureCount: failure)
    }

    private static func writePNG(_ image: UIImage, to rootURL: URL, spaceId: String?) -> String? {
        guard let data = image.pngData() else { return nil }
        return writeImage(
            ext: "png", width: Int(image.size.width * image.scale), height: Int(image.size.height * image.scale),
            to: rootURL, spaceId: spaceId
        ) { try data.write(to: $0, options: .atomic) }
    }

    private static func writeImage(
        ext: String, width: Int, height: Int, to rootURL: URL, spaceId: String?, writeMedia: (URL) throws -> Void
    ) -> String? {
        let fm = FileManager.default
        let id = UUID().uuidString
        let imageURL = rootURL.appendingPathComponent("images/\(id).\(ext)")
        let metadataURL = rootURL.appendingPathComponent("metadata/\(id).json")
        let thumbnailURL = rootURL.appendingPathComponent("thumbnails/\(id).jpg")
        let sidecar = SidecarMetadata(
            id: id, type: "image", width: width, height: height, createdAt: Date(), duration: nil,
            spaceIds: spaceId.map { [$0] }, imageContext: nil, imageSummary: nil,
            patterns: nil, sourceURL: nil, analyzedAt: nil
        )
        do {
            for url in [imageURL, metadataURL] {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            try writeMedia(imageURL)
            try SharedThumbnailWriter.writeIfMissing(from: imageURL, to: thumbnailURL, isUsingiCloud: true)
            // The sidecar goes last, so sync never sees an item without its files.
            try SidecarWriteService.writeImportedSidecar(sidecar, to: metadataURL)
            return id
        } catch {
            print("[ImageImport] Failed to import image: \(error)")
            try? fm.removeItem(at: imageURL)
            try? fm.removeItem(at: thumbnailURL)
            return nil
        }
    }
}
