import Foundation
import AVFoundation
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

/// Publishes media saved by the Share Extension from the App Group staging area
/// into the iCloud container so they sync to the Mac app for analysis.
enum ShareImportService {

    private static let appGroupID = "group.co.snapwell"

    /// Check the App Group pending directory and publish any media + metadata
    /// into the iCloud container. Safe to call multiple times — completed
    /// imports are deleted from the staging area.
    static func importPendingItems(to rootURL: URL) {
        // Automation hosts must never consult the real App Group.
        guard !AutomationEnvironment.isEnabled,
              let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else { return }

        importPendingItems(from: containerURL.appendingPathComponent("pending", isDirectory: true), to: rootURL)
    }

    static func importPendingItems(from pendingDir: URL, to rootURL: URL) {
        let fm = FileManager.default
        let pendingImages = pendingDir.appendingPathComponent("images", isDirectory: true)
        let pendingMetadata = pendingDir.appendingPathComponent("metadata", isDirectory: true)

        guard fm.fileExists(atPath: pendingMetadata.path) else { return }

        let imagesDir = rootURL.appendingPathComponent("images", isDirectory: true)
        let metadataDir = rootURL.appendingPathComponent("metadata", isDirectory: true)

        do {
            try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: metadataDir, withIntermediateDirectories: true)
        } catch {
            print("[ShareImport] Cannot prepare destination: \(error)")
            return
        }

        // List pending metadata files
        guard let metadataFiles = try? fm.contentsOfDirectory(
            at: pendingMetadata,
            includingPropertiesForKeys: nil
        ) else { return }

        let jsonFiles = metadataFiles.filter { $0.pathExtension == "json" }
        guard !jsonFiles.isEmpty else { return }

        #if DEBUG
        print("[ShareImport] Found \(jsonFiles.count) pending import(s)")
        #endif

        for jsonURL in jsonFiles {
            let id = jsonURL.deletingPathExtension().lastPathComponent

            // Leave incomplete or malformed shares staged for recovery.
            guard let data = try? Data(contentsOf: jsonURL),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["id"] as? String == id,
                  let type = json["type"] as? String, ["image", "video"].contains(type),
                  let ext = mediaExtension(for: jsonURL, destination: imagesDir) else { continue }
            let mediaFilename = "\(id).\(ext)"

            let srcMedia = pendingImages.appendingPathComponent(mediaFilename)
            let dstImage = imagesDir.appendingPathComponent(mediaFilename)
            let dstMetadata = metadataDir.appendingPathComponent(jsonURL.lastPathComponent)
            let receipt = pendingImages.appendingPathComponent(".\(mediaFilename).published")
            let destinationPath = Data(dstImage.standardizedFileURL.path.utf8)

            do {
                // A published file may be evicted. Wait for it rather than replacing it.
                let mediaState = ICloudFile.downloadState(of: dstImage, isUsingiCloud: true)
                let metadataState = ICloudFile.downloadState(of: dstMetadata, isUsingiCloud: true)
                let publishedHere = (try? Data(contentsOf: receipt)) == destinationPath
                if (mediaState == .downloading && !publishedHere) || metadataState == .downloading {
                    if mediaState == .downloading, ICloudDownloadPreferences.keepsOriginals {
                        DownloadRequester.shared.enqueueDownloads([dstImage], kind: .original)
                    }
                    if metadataState == .downloading { DownloadRequester.shared.requestDownload(for: dstMetadata) }
                    continue
                }

                if mediaState == .downloaded, fm.fileExists(atPath: srcMedia.path),
                   !fm.contentsEqual(atPath: dstImage.path, andPath: srcMedia.path) {
                    continue
                }

                if mediaState == .notPresent {
                    let temporaryMedia = imagesDir.appendingPathComponent(".\(mediaFilename).importing")
                    defer { try? fm.removeItem(at: temporaryMedia) }
                    if fm.fileExists(atPath: temporaryMedia.path) {
                        try fm.removeItem(at: temporaryMedia)
                    }
                    try fm.copyItem(at: srcMedia, to: temporaryMedia)
                    try fm.moveItem(at: temporaryMedia, to: dstImage)
                    // A retry can finish metadata after iCloud evicts this particular original.
                    try destinationPath.write(to: receipt, options: .atomic)
                }

                let thumbnail = rootURL.appendingPathComponent("thumbnails/\(id).jpg")
                if fm.fileExists(atPath: srcMedia.path) {
                    try SharedThumbnailWriter.writeIfMissing(from: srcMedia, to: thumbnail, isUsingiCloud: true)
                } else if mediaState == .downloaded {
                    try SharedThumbnailWriter.writeIfMissing(from: dstImage, to: thumbnail, isUsingiCloud: true)
                }

                if metadataState == .notPresent {
                    let data = try Data(contentsOf: jsonURL)
                    let temporaryMetadata = metadataDir.appendingPathComponent(".\(id).json.importing")
                    defer { try? fm.removeItem(at: temporaryMetadata) }
                    try data.write(to: temporaryMetadata, options: .atomic)
                    try fm.moveItem(at: temporaryMetadata, to: dstMetadata)
                } else {
                    // A previous attempt may have published metadata that was edited since.
                    let data = try Data(contentsOf: dstMetadata)
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    guard json?["id"] as? String == id else { continue }
                }

                // Retire the commit marker last so interrupted cleanup can also be retried.
                if fm.fileExists(atPath: srcMedia.path) {
                    try fm.removeItem(at: srcMedia)
                }
                if fm.fileExists(atPath: receipt.path) {
                    try fm.removeItem(at: receipt)
                }
                try fm.removeItem(at: jsonURL)
            } catch {
                print("[ShareImport] Pending import \(id) will be retried: \(error)")
                continue
            }

            #if DEBUG
            print("[ShareImport] Imported \(id)")
            #endif
        }
    }

    /// Read the sidecar JSON to determine whether this is a video or image.
    static func mediaExtension(for sidecarURL: URL, destination: URL? = nil) -> String? {
        guard let data = try? Data(contentsOf: sidecarURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return nil
        }
        if type == "video" { return "mp4" }
        // Sidecars intentionally keep the image type. A retry may have only the published file.
        let name = sidecarURL.deletingPathExtension().lastPathComponent
        let staging = sidecarURL.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("images")
        let fm = FileManager.default
        if fm.fileExists(atPath: staging.appendingPathComponent("\(name).gif").path) { return "gif" }
        if fm.fileExists(atPath: staging.appendingPathComponent("\(name).png").path) { return "png" }
        if let destination,
           ICloudFile.downloadState(of: destination.appendingPathComponent("\(name).gif"), isUsingiCloud: true) != .notPresent {
            return "gif"
        }
        return "png"
    }
}
