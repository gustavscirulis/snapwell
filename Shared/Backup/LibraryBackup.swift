import Foundation

struct LibraryBackupProgress: Equatable, Sendable {
    var completed = 0
    var total = 0
}

/// Copies the library's files into a `BackupFolder`. Only new and changed files are copied, and
/// the library itself is only read.
struct LibraryBackup: Sendable {
    let library: URL
    let isUsingiCloud: Bool
    let destination: BackupFolder
    let device: String
    /// Stays the same on this device.
    let owner: String
    var keepsOriginals = false
    var access: LibraryFileAccess

    init(
        library: URL, isUsingiCloud: Bool, destination: BackupFolder, device: String, owner: String,
        keepsOriginals: Bool = false, access: LibraryFileAccess? = nil
    ) {
        self.library = library
        self.isUsingiCloud = isUsingiCloud
        self.destination = destination
        self.device = device
        self.owner = owner
        self.keepsOriginals = keepsOriginals
        self.access = access ?? .library(isUsingiCloud: isUsingiCloud)
    }

    /// Runs off the main actor. A cancelled or failed backup continues where it stopped the next time.
    func run(
        now: Date = .now, progress: @escaping @Sendable (LibraryBackupProgress) -> Void = { _ in }
    ) async throws -> BackupSummary {
        guard !BackupFolder.isInside(destination.root, library) else { throw LibraryBackupError.locationInLibrary }
        let files = try LibraryFile.all(in: library, access: access)
        guard files.contains(where: { $0.folder == "metadata" || $0.path == "spaces.json" }) else {
            throw LibraryBackupError.emptyLibrary
        }
        do {
            try destination.prepare()
            try destination.lock(owner: owner, now: .now)
        } catch { throw Self.readable(error) }
        // Downloading or copying one long video can outlast the lock.
        let renewing = Task { [destination, owner] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { try? destination.lock(owner: owner, now: .now) }
            }
        }
        destination.removePartialCopies()
        let result: Result<BackupSummary, any Error>
        do {
            result = .success(try await copy(files, now: now, progress: progress))
        } catch { result = .failure(Self.readable(error)) }
        renewing.cancel()
        // One last renewal could otherwise bring the lock back.
        await renewing.value
        destination.unlock(owner: owner)
        return try result.get()
    }

    private func copy(
        _ files: [LibraryFile], now: Date, progress: @Sendable (LibraryBackupProgress) -> Void
    ) async throws -> BackupSummary {
        let backups = try destination.summaries()
        let previous = backups.first { $0.owner == owner }
        let previousEntries = previous.flatMap { try? destination.entries(of: $0) } ?? []
        // Another device's backup may already have the same files. A list may be damaged, so the next one is used.
        let ownEntries = !previousEntries.isEmpty ? previousEntries
            : backups.lazy.filter { $0.owner == owner && $0 != previous }.compactMap { try? destination.entries(of: $0) }.first ?? []
        let othersEntries = backups.lazy.filter { $0.owner != owner }.compactMap { try? destination.entries(of: $0) }.first ?? []
        var known: [String: BackupEntry] = [:]
        for entry in othersEntries + ownEntries + destination.unfinishedEntries() { known[entry.path] = entry }

        let parts = BackupFolder.partsToCheck(since: previous?.checkedAt, now: now)
        var entries: [BackupEntry] = []
        var incomplete = Set<String>(), tooLarge = Set<String>()
        let maximumFileSize = destination.maximumFileSize
        var status = LibraryBackupProgress(total: files.count)
        var lastSave = ContinuousClock.now
        var evictions = Evictions(access: access)
        /// Without a connection, waiting for each file in turn could take days.
        var failedDownloads = 0
        func saveProgress() {
            var copied = known
            for entry in entries { copied[entry.path] = entry }
            destination.saveUnfinished(Array(copied.values))
            lastSave = .now
        }

        // Small files first, and all asked for at once, because the items need them.
        for file in files where file.folder == "metadata" && access.state(file.url) == .downloading {
            access.download(file.url)
        }
        do {
            for file in files {
                try Task.checkCancellation()
                let saved = known[file.path]
                if let saved, file.matches(saved), try destination.holdsIntact(saved, checking: parts) {
                    entries.append(saved)
                } else if let maximumFileSize, let size = BackupFolder.size(of: file.url), size > maximumFileSize {
                    // Not even downloaded, because the drive can't hold it.
                    incomplete.insert(file.stem)
                    tooLarge.insert(file.stem)
                } else if let entry = try await save(file, replacing: saved, failedDownloads: &failedDownloads, evictions: &evictions) {
                    entries.append(entry)
                } else if file.stillExists {
                    // An earlier copy is better than none, but the item doesn't count as backed up.
                    if let saved, destination.holds(saved) { entries.append(saved) }
                    if file.folder != "thumbnails" { incomplete.insert(file.stem) }
                }
                evictions.repeatDue()
                status.completed += 1
                if status.completed % 10 == 0 || status.completed == status.total { progress(status) }
                if ContinuousClock.now - lastSave > .seconds(20) {
                    saveProgress()
                    try destination.lock(owner: owner, now: .now)
                }
            }
            // A library that disappeared meanwhile, for example after signing out of iCloud, must not
            // look like one whose items were deleted.
            _ = try LibraryFile.all(in: library, access: access)
            // Another device may have taken over while this one was asleep.
            try destination.lock(owner: owner, now: .now)
        } catch {
            saveProgress()
            // Stopping shouldn't take longer because of this.
            Task.detached { [evictions] in await evictions.finish() }
            throw error
        }

        await evictions.finish()

        let stems = Dictionary(grouping: entries, by: \.folder).mapValues { Set($0.map(\.stem)) }
        let items = (stems["images"] ?? []).intersection(stems["metadata"] ?? [])
        let spaces = entries.first { $0.path == "spaces.json" }.flatMap(destination.url(of:))
            .flatMap { try? Data(contentsOf: $0) }.flatMap(SpaceListFile.decode)?.spaces.count ?? 0

        entries.sort { $0.path < $1.path }
        if var previous, previous.incompleteCount == incomplete.count, (previous.tooLargeCount ?? 0) == tooLarge.count,
           entries.map(\.withoutDate) == previousEntries.map(\.withoutDate) {
            // Nothing changed, so another list would only take up space.
            previous.checkedAt = now
            try destination.save(previous)
            destination.clearUnfinished()
            return previous
        }
        var summary = BackupSummary(
            id: Self.name(for: now), createdAt: now, checkedAt: now, device: device, owner: owner,
            itemCount: items.count, spaceCount: spaces, incompleteCount: incomplete.count,
            tooLargeCount: tooLarge.isEmpty ? nil : tooLarge.count
        )
        summary = try destination.save(summary, entries: entries)
        destination.clearUnfinished()
        // The new backup is complete, even if tidying up fails.
        do { try destination.removeExpired(now: now) } catch { print("[Backup] Couldn't remove old backups: \(error)") }
        return summary
    }

    /// Returns nil when the library file can't be read now.
    /// `earlier` is the last known copy, which is missing, damaged or older.
    private func save(
        _ file: LibraryFile, replacing earlier: BackupEntry?, failedDownloads: inout Int, evictions: inout Evictions
    ) async throws -> BackupEntry? {
        var wasOnlineOnly = false
        defer {
            if wasOnlineOnly, file.folder == "images", !keepsOriginals { evictions.evict(file.url) }
        }
        if access.state(file.url) == .downloading {
            // Thumbnails can be made again.
            guard file.folder != "thumbnails", failedDownloads < 3 else { return nil }
            // Also when the backup is stopped while it waits, because the file may arrive just then.
            wasOnlineOnly = true
            guard try await access.waitForDownload(file.url) else {
                failedDownloads += 1
                return nil
            }
            failedDownloads = 0
        }

        let folder = file.folder.isEmpty ? destination.root : destination.root.appendingPathComponent(file.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appendingPathComponent(BackupFolder.partialPrefix + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: partial) }
        // Before reading, so that an edit meanwhile is noticed the next time.
        let modified = file.currentModified
        let copy: (size: Int64, sha256: String)
        do {
            copy = try BackupFolder.copy(file.url, to: partial)
        } catch let error as BackupSourceError {
            print("[Backup] Couldn't read \(file.path): \(error.underlying)")
            return nil
        }

        if let earlier, earlier.sha256 == copy.sha256, earlier.size == copy.size, let target = destination.url(of: earlier) {
            // The same contents, so replacing a lost or damaged copy repairs every backup that has it.
            if try !destination.holds(earlier) || BackupFolder.checksum(of: target) != earlier.sha256 {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: partial, to: target)
            }
            return BackupEntry(path: file.path, stored: earlier.stored, size: copy.size, modified: modified, sha256: copy.sha256)
        }
        for stored in [file.path, file.path(marked: String(copy.sha256.prefix(12)))] {
            let target = destination.root.appendingPathComponent(stored)
            if FileManager.default.fileExists(atPath: target.path) {
                // Earlier backups may need the copy that is there.
                guard BackupFolder.size(of: target) == copy.size,
                      try BackupFolder.checksum(of: target) == copy.sha256 else { continue }
            } else {
                try FileManager.default.moveItem(at: partial, to: target)
            }
            return BackupEntry(path: file.path, stored: stored, size: copy.size, modified: modified, sha256: copy.sha256)
        }
        // Both names hold damaged copies. The second one belongs to exactly these contents.
        let stored = file.path(marked: String(copy.sha256.prefix(12)))
        let target = destination.root.appendingPathComponent(stored)
        try FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
        return BackupEntry(path: file.path, stored: stored, size: copy.size, modified: modified, sha256: copy.sha256)
    }

    private static func name(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date) + " " + UUID().uuidString.prefix(4)
    }

    static func readable(_ error: any Error) -> any Error {
        if error is LibraryBackupError || error is CancellationError { return error }
        let error = error as NSError
        let posix = (error.domain == NSPOSIXErrorDomain ? error : error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        if (error as? CocoaError)?.code == .fileWriteOutOfSpace || posix == Int(ENOSPC) { return LibraryBackupError.diskFull }
        return error
    }
}

/// Makes downloaded originals online-only again, so that a backup doesn't fill the disk.
private struct Evictions: Sendable {
    let access: LibraryFileAccess
    private var waiting: [(url: URL, due: ContinuousClock.Instant)] = []

    init(access: LibraryFileAccess) { self.access = access }

    mutating func evict(_ url: URL) {
        access.evict(url)
        waiting.append((url, .now + access.evictsAgainAfter))
    }

    mutating func repeatDue() {
        let now = ContinuousClock.now
        while let first = waiting.first, first.due <= now {
            access.evict(first.url)
            waiting.removeFirst()
        }
    }

    func finish() async {
        for (url, due) in waiting {
            try? await Task.sleep(until: due, clock: .continuous)
            access.evict(url)
        }
    }
}

private extension BackupEntry {
    /// iCloud can change a file's date without changing the file.
    var withoutDate: [String] { [path, stored, sha256] }
}

/// A file in the library that belongs in a backup.
struct LibraryFile: Sendable {
    let path: String
    let url: URL
    private let size: Int64?
    private let modified: TimeInterval

    var folder: String { path.contains("/") ? String(path.prefix { $0 != "/" }) : "" }
    var stem: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    var stillExists: Bool { ICloudFile.entryURL(for: url) != nil }

    /// Folders that aren't part of the library. Everything else that holds JSON files is backed up,
    /// so that new kinds of library data are never forgotten here.
    private static let skippedFolders: Set<String> = ["queue", "incoming", "PageCaptures"]

    /// Throws when the library can't be read, because that must not look like an empty one.
    static func all(in library: URL, access: LibraryFileAccess) throws -> [LibraryFile] {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw LibraryBackupError.libraryUnavailable
        }
        var folders: [String] = []
        for url in top where !url.lastPathComponent.hasPrefix(".") && !skippedFolders.contains(url.lastPathComponent) {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { folders.append(url.lastPathComponent) }
        }
        var files: [LibraryFile] = []
        let spaces = library.appendingPathComponent("spaces.json")
        if ICloudFile.entryURL(for: spaces) != nil { files.append(LibraryFile(path: "spaces.json", url: spaces)) }
        // What people wrote comes before the originals, which can take hours.
        let media: Set<String> = ["images", "thumbnails"]
        for folder in folders.filter({ !media.contains($0) }).sorted() + ["thumbnails", "images"] {
            guard folders.contains(folder) else { continue }
            guard let names = names(in: library.appendingPathComponent(folder)) else {
                throw LibraryBackupError.libraryUnavailable
            }
            for name in names.sorted() where media.contains(folder) || name.hasSuffix(".json") {
                files.append(LibraryFile(path: "\(folder)/\(name)", url: library.appendingPathComponent("\(folder)/\(name)")))
            }
        }
        // Items without any originals mean that the folder is missing or hasn't arrived.
        // The other way round, the items' details are missing.
        if files.contains(where: { $0.folder == "metadata" }) != files.contains(where: { $0.folder == "images" }) {
            throw LibraryBackupError.libraryUnavailable
        }
        return files
    }

    /// File names in a folder, including those that are only in iCloud. Nil when it can't be read.
    static func names(in folder: URL) -> Set<String>? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        return Set(names.compactMap { name in
            let name = ICloudFile.canonicalName(fromPlaceholder: name) ?? name
            return name.hasPrefix(".") || (name as NSString).pathExtension.isEmpty ? nil : name
        })
    }

    private init(path: String, url: URL) {
        self.path = path
        self.url = url
        size = BackupFolder.size(of: url)
        modified = ICloudFile.modificationDate(of: url)?.timeIntervalSince1970 ?? 0
    }

    var currentModified: TimeInterval { ICloudFile.modificationDate(of: url)?.timeIntervalSince1970 ?? 0 }

    /// Whether a copy is up to date, without downloading the file to compare it.
    func matches(_ entry: BackupEntry) -> Bool {
        // Originals never change, and iCloud gives them new dates.
        if folder == "images" { return size == nil || size == entry.size }
        // An old kind of iCloud placeholder says nothing about the file.
        guard let size else { return folder == "thumbnails" }
        return size == entry.size && abs(modified - entry.modified) < 0.001
    }

    func path(marked mark: String) -> String {
        let fileExtension = (path as NSString).pathExtension
        return (path as NSString).deletingPathExtension + "~" + mark + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
    }
}

/// `spaces.json`, in both formats that Snapwell has used.
enum SpaceListFile {
    /// The Spaces that are intact in a list that can't be read as a whole.
    static func readableSpaces(_ data: Data) -> [SidecarSpace] {
        let json = try? JSONSerialization.jsonObject(with: data)
        let spaces = (json as? [String: Any])?["spaces"] as? [Any] ?? json as? [Any] ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return spaces.filter(JSONSerialization.isValidJSONObject).compactMap {
            (try? JSONSerialization.data(withJSONObject: $0)).flatMap { try? decoder.decode(SidecarSpace.self, from: $0) }
        }
    }

    static func decode(_ data: Data) -> SidecarSpacesFile? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(SidecarSpacesFile.self, from: data) { return file }
        return (try? decoder.decode([SidecarSpace].self, from: data)).map {
            SidecarSpacesFile(spaces: $0, allSpaceGuidance: nil, useAllSpaceGuidance: false)
        }
    }
}
