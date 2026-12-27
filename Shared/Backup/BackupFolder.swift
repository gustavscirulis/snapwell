import CryptoKit
import Foundation

/// One file of the library as a backup remembers it.
struct BackupEntry: Codable, Equatable, Sendable {
    /// Where the file belongs in the library, such as `images/{id}.png`.
    let path: String
    /// Where the copy is in the backup folder. Differs from `path` only when the file changed.
    let stored: String
    let size: Int64
    /// The library file's modification date, to notice changes without reading it.
    let modified: TimeInterval
    let sha256: String

    var folder: String { path.contains("/") ? String(path.prefix { $0 != "/" }) : "" }
    /// The file's name without its extension.
    var stem: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
}

/// One point in time that the library can be restored from.
struct BackupSummary: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var version = 1
    let createdAt: Date
    /// When a later backup found that nothing had changed.
    var checkedAt: Date
    let device: String
    /// The device that made it, which doesn't change with its name.
    let owner: String
    let itemCount: Int
    let spaceCount: Int
    /// Items in the library whose files couldn't be copied, for example because iCloud was offline.
    let incompleteCount: Int
    /// Of the incomplete ones, those that are too large for the drive's format.
    var tooLargeCount: Int?
    /// Of the list of files. Damage in a file name would otherwise look like a missing file.
    var listChecksum: String?
}

enum LibraryBackupError: LocalizedError, Equatable {
    case libraryUnavailable
    case emptyLibrary
    case locationUnavailable
    case locationInLibrary
    case inUse
    case diskFull
    case noBackups
    case unreadableBackup
    case newerBackup
    case spacesNotDownloaded
    case iCloudNotReady
    case changesNotSaved

    var errorDescription: String? {
        switch self {
        case .libraryUnavailable: "Snapwell can’t read your library right now. Try again in a moment."
        case .emptyLibrary: "There’s nothing in your library to back up yet."
        case .locationUnavailable: "The backup location isn’t available. Connect the drive or choose another location."
        case .locationInLibrary: "Choose a location outside your Snapwell library."
        case .inUse: "Another device is backing up to this location. Try again in a few minutes."
        case .diskFull: "There isn’t enough free space."
        case .noBackups: "There are no Snapwell backups in this folder."
        case .unreadableBackup: "This backup is damaged. Choose an earlier one."
        case .newerBackup: "This backup was made by a newer version of Snapwell. Update Snapwell to restore it."
        case .spacesNotDownloaded: "Your Spaces are still downloading from iCloud. Try again in a moment."
        case .iCloudNotReady: "iCloud isn’t answering, so Snapwell can’t tell what is missing. Try again in a moment."
        case .changesNotSaved: "Snapwell couldn’t save your Spaces. Check that this device has free space."
        }
    }
}

/// A folder of ordinary files that holds the backups of one library:
///
///     Snapwell Backup/
///     ├── images/, metadata/, …   one copy of every file, shared by all backups
///     └── Backups/                what the library held at each point in time
///
/// Copies are never changed. A file that changed in the library gets a second copy beside the first.
struct BackupFolder: Equatable, Sendable {
    static let folderName = "Snapwell Backup"
    static let currentVersion = 1

    let root: URL

    private struct Index: Codable {
        var version = BackupFolder.currentVersion
        let files: [BackupEntry]
    }

    private struct Lock: Codable {
        let owner: String
        let date: Date
    }

    var indexFolder: URL { root.appendingPathComponent("Backups", isDirectory: true) }
    private var progressURL: URL { indexFolder.appendingPathComponent(".unfinished") }
    private var lockURL: URL { indexFolder.appendingPathComponent(".in-use.json") }

    /// Finds the backup folder in, or at, a folder that someone picked.
    static func locate(in picked: URL) -> BackupFolder {
        let picksBackup = picked.lastPathComponent == folderName
            || FileManager.default.fileExists(atPath: picked.appendingPathComponent("Backups/Read Me.txt").path)
        return BackupFolder(root: picksBackup ? picked : picked.appendingPathComponent(folderName, isDirectory: true))
    }

    static func isInside(_ url: URL, _ parent: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        return path == parentPath || path.hasPrefix(parentPath + "/")
    }

    func url(of entry: BackupEntry) -> URL? { url(ofStored: entry.stored) }

    /// The contents of a small copy. Nil when it is missing or damaged.
    func data(of entry: BackupEntry) -> Data? {
        guard let data = url(of: entry).flatMap({ try? Data(contentsOf: $0) }),
              Self.checksum(of: data) == entry.sha256 else { return nil }
        return data
    }

    /// Nil for a path that would lead out of the folder.
    func url(ofStored path: String) -> URL? {
        Self.isSafe(path) ? root.appendingPathComponent(path) : nil
    }

    static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }

    /// Whether the copy is still there and complete.
    func holds(_ entry: BackupEntry) -> Bool {
        url(of: entry).flatMap(Self.size) == entry.size
    }

    /// The copies to read again, as days of a 30 day cycle: one part for each day since the last
    /// backup. A drive can damage a file without changing its size.
    static func partsToCheck(since last: Date?, now: Date) -> Set<Int> {
        func day(_ date: Date) -> Int { Int(date.timeIntervalSince1970 / 86_400) }
        let today = day(now)
        guard let last, day(last) < today else { return [today % 30] }
        return Set((max(day(last) + 1, today - 29)...today).map { $0 % 30 })
    }

    /// Whether the copy is there, and undamaged if it is in one of the parts to check.
    func holdsIntact(_ entry: BackupEntry, checking parts: Set<Int>) throws -> Bool {
        guard holds(entry), let url = url(of: entry) else { return false }
        guard parts.contains((Int(entry.sha256.prefix(4), radix: 16) ?? 0) % 30) else { return true }
        do { return try Self.checksum(of: url) == entry.sha256 } catch let error as CancellationError { throw error } catch { return false }
    }

    static func size(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    // MARK: - Reading

    /// Newest first. Empty when the folder has no backups. Throws when it can't be read.
    func summaries() throws -> [BackupSummary] {
        guard FileManager.default.fileExists(atPath: indexFolder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: indexFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") && !$0.lastPathComponent.hasSuffix(".files.json") }
            .compactMap { try? Self.decoder.decode(BackupSummary.self, from: Data(contentsOf: $0)) }
            .filter { FileManager.default.fileExists(atPath: indexURL($0.id).path) }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }

    func entries(of backup: BackupSummary) throws -> [BackupEntry] {
        guard backup.version <= Self.currentVersion else { throw LibraryBackupError.newerBackup }
        guard let index = index(of: backup.id, listChecksum: backup.listChecksum) else {
            throw LibraryBackupError.unreadableBackup
        }
        // The files may come from anywhere, so a path can't be trusted.
        return index.files.filter { Self.isSafe($0.path) && Self.isSafe($0.stored) }
    }

    /// Nil when the list is missing or damaged.
    private func index(of id: String, listChecksum: String?) -> Index? {
        guard let data = try? Data(contentsOf: indexURL(id)),
              listChecksum == nil || Self.checksum(of: data) == listChecksum else { return nil }
        return try? Self.decoder.decode(Index.self, from: data)
    }

    private func indexURL(_ id: String) -> URL { indexFolder.appendingPathComponent("\(id).files.json") }
    private func summaryURL(_ id: String) -> URL { indexFolder.appendingPathComponent("\(id).json") }
    /// Takes the place of the summary while a backup is being removed.
    private func expiredURL(_ id: String) -> URL { indexFolder.appendingPathComponent("\(id).expired") }

    // MARK: - Writing

    func prepare() throws {
        try FileManager.default.createDirectory(at: indexFolder, withIntermediateDirectories: true)
        let readMe = indexFolder.appendingPathComponent("Read Me.txt")
        guard !FileManager.default.fileExists(atPath: readMe.path) else { return }
        try Data("""
        This folder is a backup of a Snapwell library.

        Your original images and videos are in “images”. You can open and copy them without Snapwell.
        To restore them with their descriptions, comments, Spaces and canvas layouts, open Snapwell,
        go to Settings > Backup and choose Restore from Backup.

        Please don’t move, rename or edit the files in this folder.

        """.utf8).write(to: readMe, options: .atomic)
    }

    /// The summary comes last, so an interrupted backup is never listed.
    func save(_ backup: BackupSummary, entries: [BackupEntry]) throws -> BackupSummary {
        let list = try Self.encoder.encode(Index(files: entries))
        var backup = backup
        backup.listChecksum = Self.checksum(of: list)
        try list.write(to: indexURL(backup.id), options: .atomic)
        try save(backup)
        return backup
    }

    func save(_ backup: BackupSummary) throws {
        try Self.encoder.encode(backup).write(to: summaryURL(backup.id), options: .atomic)
    }

    /// What an interrupted backup had already copied.
    func unfinishedEntries() -> [BackupEntry] {
        guard let data = try? Data(contentsOf: progressURL), data.count > Self.checksumLength,
              case let list = Data(data.dropFirst(Self.checksumLength)),
              Data(Self.checksum(of: list).utf8) == data.prefix(Self.checksumLength),
              let index = try? Self.decoder.decode(Index.self, from: list) else { return [] }
        return index.files.filter { Self.isSafe($0.path) && Self.isSafe($0.stored) }
    }

    /// Starts with the checksum of the rest, because the next backup relies on it.
    func saveUnfinished(_ entries: [BackupEntry]) {
        guard let list = try? Self.encoder.encode(Index(files: entries)) else { return }
        try? (Data(Self.checksum(of: list).utf8) + list).write(to: progressURL, options: .atomic)
    }

    private static let checksumLength = 64

    func clearUnfinished() { try? FileManager.default.removeItem(at: progressURL) }

    /// Two devices can share a folder, but not at the same moment. A lock that is left behind expires.
    func lock(owner: String, now: Date) throws {
        if let lock = (try? Data(contentsOf: lockURL)).flatMap({ try? Self.decoder.decode(Lock.self, from: $0) }),
           lock.owner != owner, abs(now.timeIntervalSince(lock.date)) < Self.lockLifetime {
            throw LibraryBackupError.inUse
        }
        try Self.encoder.encode(Lock(owner: owner, date: now)).write(to: lockURL, options: .atomic)
    }

    /// Another device may have taken over a lock that expired, for example while an iPhone was asleep.
    func unlock(owner: String) {
        guard (try? Data(contentsOf: lockURL)).flatMap({ try? Self.decoder.decode(Lock.self, from: $0) })?.owner == owner
        else { return }
        try? FileManager.default.removeItem(at: lockURL)
    }

    static let lockLifetime: TimeInterval = 15 * 60

    // MARK: - Old backups

    /// Keeps every backup of the last 30 days, then two for each month of the last year: the latest,
    /// and the one with the most items, in case something was lost during that month. Each device's
    /// backups count separately, because two libraries can share a folder.
    ///
    /// Age is measured from the second newest backup, so the last two always stay, and a single
    /// backup made while the clock was wrong can't make all others look old.
    static func expired(_ backups: [BackupSummary], now: Date, calendar: Calendar = .current) -> [BackupSummary] {
        Dictionary(grouping: backups, by: \.owner).values.flatMap { backups -> [BackupSummary] in
            // The library still matched a backup when it was last checked, so that is its age.
            let newestFirst = backups.sorted { ($0.checkedAt, $0.createdAt) > ($1.checkedAt, $1.createdAt) }
            guard newestFirst.count > 2,
                  case let reference = min(now, newestFirst[1].checkedAt),
                  let monthAgo = calendar.date(byAdding: .day, value: -30, to: reference),
                  let yearAgo = calendar.date(byAdding: .year, value: -1, to: reference) else { return [] }
            let months = Dictionary(grouping: newestFirst) { calendar.dateComponents([.year, .month], from: $0.checkedAt) }
            let kept = months.values.flatMap { month in
                [month.first, month.max { $0.itemCount < $1.itemCount }].compactMap { $0?.id }
            }
            return newestFirst.dropFirst(2).filter {
                $0.checkedAt < yearAgo || ($0.checkedAt < monthAgo && !kept.contains($0.id))
            }
        }
    }

    /// Removes expired backups, then the copies that no remaining backup needs. Only files that
    /// a backup listed are ever deleted, never others that someone put here.
    func removeExpired(now: Date) throws {
        let fm = FileManager.default
        for backup in Self.expired(try summaries(), now: now) {
            // It isn't offered any more. The mark goes last, so that stopping halfway continues the
            // next time. A list without a mark may be a new backup whose summary iCloud hasn't brought yet.
            try? fm.removeItem(at: expiredURL(backup.id))
            try fm.moveItem(at: summaryURL(backup.id), to: expiredURL(backup.id))
        }
        let names = try fm.contentsOfDirectory(atPath: indexFolder.path)
        // In a folder that iCloud manages, a list may not be on this device. It might need any copy.
        guard !names.contains(where: { ICloudFile.canonicalName(fromPlaceholder: $0) != nil }) else { return }
        var marked = Set(names.filter { $0.hasSuffix(".expired") }.map { String($0.dropLast(".expired".count)) })
        var candidates = Set<String>(), needed = Set<String>()
        for name in names where name.hasSuffix(".files.json") && !name.hasPrefix(".") {
            let id = String(name.dropLast(".files.json".count))
            let isExpired = marked.contains(id) && !fm.fileExists(atPath: summaryURL(id).path)
            let summary = (try? Data(contentsOf: isExpired ? expiredURL(id) : summaryURL(id)))
                .flatMap { try? Self.decoder.decode(BackupSummary.self, from: $0) }
            guard let index = index(of: id, listChecksum: summary?.listChecksum) else {
                // Goes away without its copies, because nobody can tell which they are.
                if isExpired { continue }
                // This one might need any of the copies too.
                return
            }
            if isExpired {
                candidates.formUnion(index.files.map(\.stored))
            } else {
                marked.remove(id)
                needed.formUnion(index.files.map(\.stored))
            }
        }
        for stored in candidates.subtracting(needed) {
            guard let file = url(ofStored: stored), fm.fileExists(atPath: file.path) else { continue }
            try fm.removeItem(at: file)
        }
        for id in marked {
            if fm.fileExists(atPath: indexURL(id).path) { try fm.removeItem(at: indexURL(id)) }
            try fm.removeItem(at: expiredURL(id))
        }
    }

    /// Copies that were cut off by a crash. Call only while holding the lock.
    func removePartialCopies() {
        let fm = FileManager.default
        for folder in [root] + ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []) {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(Self.partialPrefix) {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
            }
        }
    }

    static let partialPrefix = ".copying-"

    // MARK: - Copying

    /// FAT32 holds files of up to 4 GB. Nil when there is no such limit.
    var maximumFileSize: Int64? {
        #if canImport(Darwin)
        (try? root.resourceValues(forKeys: [.volumeMaximumFileSizeKey]))?.volumeMaximumFileSize.map(Int64.init)
        #else
        nil
        #endif
    }

    /// Copies in pieces and returns the checksum of what was written.
    static func copy(_ source: URL, to destination: URL) throws -> (size: Int64, sha256: String) {
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: source) } catch { throw BackupSourceError(underlying: error) }
        defer { try? input.close() }
        try? FileManager.default.removeItem(at: destination)
        try Data().write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var hasher = SHA256(), size: Int64 = 0
        while true {
            try Task.checkCancellation()
            let count = try autoreleasepool {
                let data: Data
                do { data = try input.read(upToCount: 1 << 20) ?? Data() } catch { throw BackupSourceError(underlying: error) }
                hasher.update(data: data)
                try output.write(contentsOf: data)
                return data.count
            }
            guard count > 0 else { break }
            size += Int64(count)
        }
        // A drive can be unplugged right after the backup says that it's done.
        try output.synchronize()
        return (size, Self.hex(hasher.finalize()))
    }

    static func checksum(of url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            let data = try input.read(upToCount: 1 << 20) ?? Data()
            hasher.update(data: data)
            return !data.isEmpty
        }) { try Task.checkCancellation() }
        return Self.hex(hasher.finalize())
    }

    static func checksum(of data: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: data)
        return hex(hasher.finalize())
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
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

/// The library file couldn't be read, as opposed to a problem with the backup location.
struct BackupSourceError: Error {
    let underlying: any Error
}

/// How backups see the library's iCloud files. Tests replace it.
struct LibraryFileAccess: Sendable {
    var state: @Sendable (URL) -> DownloadState
    var download: @Sendable (URL) -> Void
    /// Makes a file online-only again.
    var evict: @Sendable (URL) -> Void
    /// iCloud often brings a file back that is made online-only right after its download, so it is
    /// done once more after this time.
    var evictsAgainAfter: Duration = .seconds(5)
    /// Library files that iCloud knows about, such as `images/{id}.png`, even if this device doesn't
    /// list them yet. Nil when iCloud doesn't answer.
    var cloudPaths: @Sendable () async -> Set<String>? = { [] }
    var pollInterval: Duration = .milliseconds(500)
    /// How long to wait for a file before leaving it out, given its size when known.
    var patience: @Sendable (Int64?) -> Duration = { size in
        .seconds(size.map { 60 + Double($0) / 250_000 } ?? 180)
    }

    static func library(isUsingiCloud: Bool) -> LibraryFileAccess {
        LibraryFileAccess(
            state: { ICloudFile.downloadState(of: $0, isUsingiCloud: isUsingiCloud) },
            download: { DownloadRequester.shared.requestDownload(for: $0) },
            evict: { try? FileManager.default.evictUbiquitousItem(at: $0) },
            cloudPaths: { isUsingiCloud ? await ICloudListing.paths() : [] }
        )
    }

    /// Returns false when the file didn't arrive.
    func waitForDownload(_ url: URL) async throws -> Bool {
        let deadline = ContinuousClock.now + patience(BackupFolder.size(of: url))
        download(url)
        while state(url) == .downloading {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: pollInterval)
            download(url)
        }
        return state(url) == .downloaded
    }
}
