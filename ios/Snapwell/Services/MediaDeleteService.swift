import Foundation

/// Moves media files to the `.trash/` directory, matching the Mac app's
/// `MediaStorageService.moveToTrash` convention and shared trash structure.
enum MediaDeleteService {
    enum DeleteError: LocalizedError {
        case missingFiles

        var errorDescription: String? {
            switch self {
            case .missingFiles: "The item's files could not be found. Refresh the library and try again."
            }
        }
    }

    /// Move a media item's files (image/video, metadata sidecar, thumbnail) to `.trash/`.
    /// Files that are only in iCloud move too, without being downloaded.
    /// Uses a rollback pattern: if any move fails, previously moved files are restored.
    static func moveToTrash(filename: String, id: String, rootURL: URL) throws {
        let fm = FileManager.default

        let imagesDir = rootURL.appendingPathComponent("images")
        let metadataDir = rootURL.appendingPathComponent("metadata")
        let thumbnailsDir = rootURL.appendingPathComponent("thumbnails")

        let trashImagesDir = rootURL.appendingPathComponent(".trash/images")
        let trashMetadataDir = rootURL.appendingPathComponent(".trash/metadata")
        let trashThumbnailsDir = rootURL.appendingPathComponent(".trash/thumbnails")
        guard ICloudFile.entryURL(for: imagesDir.appendingPathComponent(filename)) != nil else {
            throw DeleteError.missingFiles
        }

        // Ensure trash directories exist
        for dir in [trashImagesDir, trashMetadataDir, trashThumbnailsDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // Track moved files for rollback on failure
        var movedPairs: [(src: URL, dst: URL)] = []

        func moveFile(from file: URL, to destination: URL) throws {
            guard let src = ICloudFile.entryURL(for: file) else { return }
            while let existing = ICloudFile.entryURL(for: destination) { try fm.removeItem(at: existing) }
            let dst = destination.deletingLastPathComponent().appendingPathComponent(src.lastPathComponent)
            try fm.moveItem(at: src, to: dst)
            movedPairs.append((src: src, dst: dst))
        }

        func rollback() {
            for pair in movedPairs.reversed() {
                try? fm.moveItem(at: pair.dst, to: pair.src)
            }
        }

        do {
            try moveFile(from: imagesDir.appendingPathComponent(filename),
                         to: trashImagesDir.appendingPathComponent(filename))
            try moveFile(from: metadataDir.appendingPathComponent("\(id).json"),
                         to: trashMetadataDir.appendingPathComponent("\(id).json"))
            try moveFile(from: thumbnailsDir.appendingPathComponent("\(id).jpg"),
                         to: trashThumbnailsDir.appendingPathComponent("\(id).jpg"))
        } catch {
            rollback()
            throw error
        }
    }

    /// Deletes files that were moved to trash longer ago than the interval (default 30 days).
    /// Moving a file keeps its modification date, so age comes from when it was added to the
    /// trash directory.
    /// Matches the Mac app's `MediaStorageService.emptyOldTrash` behavior.
    static func emptyOldTrash(rootURL: URL, olderThan interval: TimeInterval = 30 * 24 * 3600) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-interval)

        let trashDirs = [
            rootURL.appendingPathComponent(".trash/images"),
            rootURL.appendingPathComponent(".trash/metadata"),
            rootURL.appendingPathComponent(".trash/thumbnails")
        ]

        for dir in trashDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.addedToDirectoryDateKey]
            ) else { continue }

            for file in files {
                guard let trashed = try? file.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate,
                      trashed < cutoff else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }
}
