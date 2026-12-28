import Foundation

enum DownloadState: Sendable, Equatable {
    case downloaded
    case downloading
    case notPresent
}

enum ICloudFile {
    /// Converts Finder's on-disk placeholder name (`.photo.png.icloud`) to
    /// the canonical iCloud container name (`photo.png`).
    static func canonicalName(fromPlaceholder name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return nil }
        let start = name.index(after: name.startIndex)
        let end = name.index(name.endIndex, offsetBy: -".icloud".count)
        guard start < end else { return nil }
        return String(name[start..<end])
    }

    static func placeholderURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// The on-disk entry for a file: the file itself, or its placeholder when only that exists.
    /// Moving either within the container moves the iCloud item without downloading it.
    static func entryURL(for url: URL) -> URL? {
        let fileManager = FileManager.default
        return [url, placeholderURL(for: url)].first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Read fresh from disk, because a URL from an earlier scan can hold cached values.
    static func modificationDate(of url: URL) -> Date? {
        var freshURL = url
        freshURL.removeAllCachedResourceValues()
        return try? freshURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func downloadState(of url: URL, isUsingiCloud: Bool) -> DownloadState {
        let fileManager = FileManager.default

        guard isUsingiCloud else {
            return fileManager.fileExists(atPath: url.path) ? .downloaded : .notPresent
        }

        if fileManager.fileExists(atPath: url.path) {
            var freshURL = url
            freshURL.removeAllCachedResourceValues()
            let values = try? freshURL.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if let status = values?.ubiquitousItemDownloadingStatus, status != .current {
                return .downloading
            }
            return .downloaded
        }

        if fileManager.fileExists(atPath: placeholderURL(for: url).path) {
            return .downloading
        }

        return .notPresent
    }
}

extension FileManager {
    /// Returns false when there already is a file. `moveItem` checks first and could replace one that
    /// arrives from iCloud at that moment.
    func moveWithoutReplacing(_ source: URL, to destination: URL) throws -> Bool {
        #if canImport(Darwin)
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return true }
        if errno == EEXIST { return false }
        // Not every disk supports this.
        guard errno == ENOTSUP || errno == EINVAL else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        #endif
        guard !fileExists(atPath: destination.path) else { return false }
        try moveItem(at: source, to: destination)
        return true
    }
}
