import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Publishes the sidecar last so the app never observes an incomplete share.
enum ShareStagingStore {
    static func stage(media: Data, sidecar: Data, id: String, mediaExtension: String,
                      in pendingDirectory: URL,
                      writeSidecar: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) throws {
        try stage(sidecar: sidecar, id: id, mediaExtension: mediaExtension, in: pendingDirectory,
                  writeMedia: { try media.write(to: $0, options: .atomic) }, writeSidecar: writeSidecar)
    }

    /// Moves a file into place, so a long video never has to fit in the extension's memory.
    static func stage(movingFileAt file: URL, sidecar: Data, id: String, in pendingDirectory: URL) throws {
        try stage(sidecar: sidecar, id: id, mediaExtension: file.pathExtension.lowercased(), in: pendingDirectory,
                  writeMedia: { try FileManager.default.moveItem(at: file, to: $0) },
                  writeSidecar: { try $0.write(to: $1, options: .atomic) })
    }

    private static func stage(sidecar: Data, id: String, mediaExtension: String, in pendingDirectory: URL,
                              writeMedia: (URL) throws -> Void,
                              writeSidecar: (Data, URL) throws -> Void) throws {
        guard !id.isEmpty, id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil,
              MediaFormats.all.contains(mediaExtension) else { throw CocoaError(.fileWriteInvalidFileName) }
        let fm = FileManager.default
        let images = pendingDirectory.appendingPathComponent("images", isDirectory: true)
        let metadata = pendingDirectory.appendingPathComponent("metadata", isDirectory: true)
        try fm.createDirectory(at: images, withIntermediateDirectories: true)
        try fm.createDirectory(at: metadata, withIntermediateDirectories: true)
        let mediaURL = images.appendingPathComponent("\(id).\(mediaExtension)")
        let sidecarURL = metadata.appendingPathComponent("\(id).json")
        guard !fm.fileExists(atPath: mediaURL.path), !fm.fileExists(atPath: sidecarURL.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        try writeMedia(mediaURL)
        do {
            try writeSidecar(sidecar, sidecarURL)
        } catch {
            try? fm.removeItem(at: mediaURL)
            throw error
        }
    }
}

/// The file types both apps can store and open.
enum MediaFormats {
    static let videos: Set<String> = ["mp4", "mov", "m4v", "avi", "webm"]
    static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "bmp"]
    static let all = videos.union(images)
}

/// An image file that can be kept exactly as it is.
struct OriginalImage {
    let fileExtension: String
    /// Pixels as displayed, after applying the photo's rotation.
    let width: Int
    let height: Int

    /// Nil when the data isn't an image, or is in a format that has to be converted.
    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        self.init(source)
    }

    init?(contentsOf url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        self.init(source)
    }

    private init?(_ source: CGImageSource) {
        let extensions: [(UTType, String)] = [
            (.jpeg, "jpg"), (.png, "png"), (.gif, "gif"), (.heic, "heic"), (.webP, "webp"), (.tiff, "tiff"), (.bmp, "bmp"),
        ]
        guard let type = CGImageSourceGetType(source) as String?,
              let fileExtension = extensions.first(where: { $0.0.identifier == type })?.1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        self.fileExtension = fileExtension
        self.width = orientation >= 5 ? height : width
        self.height = orientation >= 5 ? width : height
    }
}

extension Data {
    /// Providers can advertise a generic image type alongside their GIF representation.
    var isGIF: Bool {
        starts(with: "GIF89a".utf8) || starts(with: "GIF87a".utf8)
    }
}
