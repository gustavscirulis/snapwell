import Foundation

/// Asks iCloud which files the library has. On a new device that is known before the files are listed
/// in their folders, and restoring an older copy over them would replace newer details.
@MainActor
enum ICloudListing {
    /// Paths such as `images/{id}.png`. Nil when iCloud doesn't answer in time, because part of
    /// the list would look like a library with things missing.
    static func paths(timeout: Duration = .seconds(30)) async -> Set<String>? {
        let query = NSMetadataQuery()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        // Every file. `LIKE '*'` finds none on macOS 27.
        query.predicate = NSPredicate(format: "%K != ''", NSMetadataItemFSNameKey)
        guard query.start() else { return nil }
        defer { query.stop() }
        let deadline = ContinuousClock.now + timeout
        repeat {
            try? await Task.sleep(for: .milliseconds(200))
        } while query.isGathering && ContinuousClock.now < deadline && !Task.isCancelled
        guard !query.isGathering else { return nil }
        query.disableUpdates()
        var paths = Set<String>()
        for index in 0..<query.resultCount {
            guard let item = query.result(at: index) as? NSMetadataItem,
                  let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !path.contains("/.trash/") else { continue }
            let parts = path.split(separator: "/").suffix(2)
            guard let name = parts.last, let folder = parts.first else { continue }
            paths.insert(folder == "Documents" ? String(name) : parts.joined(separator: "/"))
        }
        return paths
    }
}
