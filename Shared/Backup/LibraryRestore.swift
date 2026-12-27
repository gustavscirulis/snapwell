import Foundation
import SwiftData

/// What a backup has that the library doesn't. Making one changes nothing.
struct RestorePlan: Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        let id: String
        let media: BackupEntry
        let sidecar: BackupEntry
        let thumbnail: BackupEntry?
        let createdAt: Date
        var isVideo = false
    }

    struct MissingSpace: Identifiable, Sendable {
        let space: SidecarSpace
        /// Everything that was in it, including items that are still in the library.
        let itemIDs: [String]
        var id: String { space.id }
    }

    let backup: BackupSummary
    /// Newest first.
    let items: [Item]
    let spaces: [MissingSpace]
    /// Comments, canvas layouts and similar files of items and Spaces that are still in the library.
    let details: [BackupEntry]
    /// Missing items that the backup can't bring back, because its own copies are gone.
    let damagedCount: Int
    /// The backup's list of Spaces is damaged, so missing Spaces can't be found.
    var hasDamagedSpaces = false
    /// Items still in the library whose damaged description may have named a missing Space.
    var unknownMemberships = 0
    /// iCloud lists nothing and neither does this device. The library is gone, or hasn't arrived yet.
    var isLibraryEmpty = false

    var isEmpty: Bool { items.isEmpty && spaces.isEmpty && details.isEmpty }

    fileprivate let entries: [BackupEntry]
}

struct RestoreResult: Equatable, Sendable {
    var restoredItems = 0
    var failedItems = 0
    var failedDetails = 0
}

/// Brings back what is missing from the library. It never replaces or removes anything there.
struct LibraryRestore: Sendable {
    let library: URL
    let isUsingiCloud: Bool
    let source: BackupFolder
    var access: LibraryFileAccess
    /// The store of the open library. A new Spaces file has to list the Spaces that are in it.
    let store: @MainActor @Sendable () -> ModelContext?

    init(
        library: URL, isUsingiCloud: Bool, source: BackupFolder, access: LibraryFileAccess? = nil,
        store: @escaping @MainActor @Sendable () -> ModelContext? = { nil }
    ) {
        self.store = store
        self.library = library
        self.isUsingiCloud = isUsingiCloud
        self.source = source
        self.access = access ?? .library(isUsingiCloud: isUsingiCloud)
    }

    // MARK: - Finding what is missing

    func plan(for backup: BackupSummary) async throws -> RestorePlan {
        let entries = try source.entries(of: backup)
        let library = try await currentLibrary()
        let byFolder = Dictionary(grouping: entries, by: \.folder)
        func byStem(_ folder: String) -> [String: BackupEntry] {
            Dictionary((byFolder[folder] ?? []).map { ($0.stem, $0) }, uniquingKeysWith: { first, _ in first })
        }
        let media = byStem("images"), sidecars = byStem("metadata"), thumbnails = byStem("thumbnails")

        var items: [RestorePlan.Item] = []
        var damaged = 0
        for (id, sidecar) in sidecars where !library.items.contains(id) {
            // Without its original in the backup, it wasn't an item of the library either.
            guard let original = media[id] else { continue }
            guard source.holds(original), let metadata = read(sidecar, as: SidecarMetadata.self) else {
                damaged += 1
                continue
            }
            items.append(RestorePlan.Item(
                id: id, media: original, sidecar: sidecar,
                thumbnail: thumbnails[id].flatMap { source.holds($0) ? $0 : nil },
                createdAt: metadata.createdAt, isVideo: metadata.type == "video"
            ))
        }
        items.sort { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }

        let spacesEntry = entries.first { $0.path == "spaces.json" }
        let savedSpaces = spacesEntry.flatMap(source.data(of:)).flatMap(SpaceListFile.decode)?.spaces
        let missing = (savedSpaces ?? []).filter { !library.spaceIDs.contains($0.id) }
        var members: [String: [String]] = [:]
        var unknownMemberships = 0
        if !missing.isEmpty {
            let missingIDs = Set(missing.map(\.id))
            for (id, entry) in sidecars where media[id] != nil {
                guard let sidecar = read(entry, as: SidecarMetadata.self) else {
                    if library.items.contains(id) { unknownMemberships += 1 }
                    continue
                }
                for space in sidecar.normalizedSpaceIDs where missingIDs.contains(space) {
                    members[space, default: []].append(id)
                }
            }
        }

        // Copies that can't be read may only be out of reach.
        try requireSource()

        let known = library.items.union(library.spaceIDs)
        let details = entries.filter { entry in
            !["", "images", "metadata", "thumbnails"].contains(entry.folder)
                && !library.exists(entry) && Self.owners(of: entry).contains(where: known.contains)
        }
        return RestorePlan(
            backup: backup, items: items,
            spaces: missing.map { RestorePlan.MissingSpace(space: $0, itemIDs: (members[$0.id] ?? []).sorted()) },
            details: details, damagedCount: damaged,
            hasDamagedSpaces: spacesEntry != nil && savedSpaces == nil, unknownMemberships: unknownMemberships,
            isLibraryEmpty: library.isEmptyInICloud, entries: entries
        )
    }

    private func read<T: Decodable>(_ entry: BackupEntry, as type: T.Type) -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return source.data(of: entry).flatMap { try? decoder.decode(type, from: $0) }
    }

    /// The item or Space that a file such as `canvas/{id}.json` or `comments/{id}_{comment}.json` belongs to.
    static func owners(of entry: BackupEntry) -> [String] {
        guard let separator = entry.stem.lastIndex(of: "_") else { return [entry.stem] }
        return [entry.stem, String(entry.stem[..<separator])]
    }

    private struct CurrentLibrary {
        let root: URL
        let items: Set<String>
        /// Items whose sidecar is here, even if the original isn't. Leaves out those that can't be read.
        let sidecarIDs: Set<String>
        /// Items whose sidecar iCloud knows, but this device doesn't list yet.
        let arrivingSidecarIDs: Set<String>
        let spaceIDs: Set<String>
        /// The Spaces that can still be read in a damaged Spaces file. Nil when the file is intact.
        let salvagedSpaces: [SidecarSpace]?

        let cloudPaths: Set<String>
        let isEmptyInICloud: Bool

        /// Also when the file is only in iCloud.
        func exists(_ entry: BackupEntry) -> Bool {
            cloudPaths.contains(entry.path) || ICloudFile.entryURL(for: root.appendingPathComponent(entry.path)) != nil
        }
    }

    private func currentLibrary() async throws -> CurrentLibrary {
        let listing = await access.cloudPaths()
        try Task.checkCancellation()
        guard let cloudPaths = listing else { throw LibraryBackupError.iCloudNotReady }
        /// The IDs of files in a folder that this device doesn't list yet.
        func arriving(_ folder: String) -> [String] {
            cloudPaths.filter { $0.hasPrefix("\(folder)/") }
                .filter { ICloudFile.entryURL(for: library.appendingPathComponent($0)) == nil }
                .map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        }
        // Before looking at the folders, so that a file that lands meanwhile is in one of the two.
        let arrivingSidecars = Set(arriving("metadata"))
        let arrivingItems = arrivingSidecars.union(arriving("images"))
        func names(_ folder: String) throws -> Set<String> {
            let url = library.appendingPathComponent(folder, isDirectory: true)
            if let names = LibraryFile.names(in: url) { return names }
            // A folder that is gone is what a backup is for. One that can't be read is not.
            guard !FileManager.default.fileExists(atPath: url.path) else { throw LibraryBackupError.libraryUnavailable }
            return []
        }
        let media = Set(try names("images").map { ($0 as NSString).deletingPathExtension })
        let sidecars = try names("metadata").filter { $0.hasSuffix(".json") }.filter { name in
            let url = library.appendingPathComponent("metadata/\(name)")
            guard access.state(url) == .downloaded, let data = try? Data(contentsOf: url) else { return true }
            return (try? JSONSerialization.jsonObject(with: data)) != nil
        }.map { ($0 as NSString).deletingPathExtension }
        // iCloud lists at least the files that are here, unless it isn't working.
        for (folder, isEmpty) in [("images", media.isEmpty), ("metadata", sidecars.isEmpty)]
        where isUsingiCloud && !isEmpty && !cloudPaths.contains(where: { $0.hasPrefix("\(folder)/") }) {
            throw LibraryBackupError.iCloudNotReady
        }
        // An item with any part on its way isn't missing. Its details may be newer than the backup's.
        let items = media.intersection(sidecars).union(arrivingItems)

        let spacesURL = library.appendingPathComponent("spaces.json")
        if cloudPaths.contains("spaces.json"), ICloudFile.entryURL(for: spacesURL) == nil {
            throw LibraryBackupError.spacesNotDownloaded
        }
        if access.state(spacesURL) == .downloading {
            guard try await access.waitForDownload(spacesURL) else { throw LibraryBackupError.spacesNotDownloaded }
        }
        let list = try? Data(contentsOf: spacesURL)
        let spaces = list.flatMap(SpaceListFile.decode)?.spaces
        return CurrentLibrary(
            root: library, items: items, sidecarIDs: Set(sidecars),
            arrivingSidecarIDs: arrivingSidecars.subtracting(sidecars), spaceIDs: Set((spaces ?? []).map(\.id)),
            salvagedSpaces: spaces == nil ? list.map(SpaceListFile.readableSpaces) ?? [] : nil,
            cloudPaths: cloudPaths, isEmptyInICloud: isUsingiCloud && cloudPaths.isEmpty)
    }

    // MARK: - Restoring

    /// Stopping halfway leaves complete items only. Restoring again continues with the rest.
    func restore(
        _ plan: RestorePlan, itemIDs: Set<String>, spaceIDs: Set<String>, includesDetails: Bool,
        progress: @escaping @Sendable (LibraryBackupProgress) -> Void = { _ in }
    ) async throws -> RestoreResult {
        do {
            for folder in ["images", "metadata", "thumbnails"] {
                try FileManager.default.createDirectory(
                    at: library.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            return try await add(
                plan, itemIDs: itemIDs, spaceIDs: spaceIDs, includesDetails: includesDetails, progress: progress)
        } catch { throw LibraryBackup.readable(error) }
    }

    private func add(
        _ plan: RestorePlan, itemIDs: Set<String>, spaceIDs: Set<String>, includesDetails: Bool,
        progress: @Sendable (LibraryBackupProgress) -> Void
    ) async throws -> RestoreResult {
        // More of the library may have arrived from iCloud since the plan was made.
        let current = try await currentLibrary()
        // Only a library that was already empty when the user agreed to restore may be empty now.
        guard !current.isEmptyInICloud || plan.isLibraryEmpty else { throw LibraryBackupError.iCloudNotReady }
        let items = plan.items.filter { itemIDs.contains($0.id) && !current.items.contains($0.id) }
        let spaces = plan.spaces.filter { spaceIDs.contains($0.id) && !current.spaceIDs.contains($0.id) }
        var result = RestoreResult()
        var status = LibraryBackupProgress(total: items.count)
        progress(status)

        removeInterruptedCopies()
        let details = plan.entries.filter { !["", "images", "metadata", "thumbnails"].contains($0.folder) }
        let detailsByOwner = Dictionary(
            details.filter { !current.exists($0) }.flatMap { entry in Self.owners(of: entry).map { ($0, [entry]) } }, uniquingKeysWith: +)
        // Without the backup's Spaces nobody can tell which are gone. Another backup may bring them back.
        var keptSpaces: Set<String>?
        if !plan.hasDamagedSpaces {
            keptSpaces = current.spaceIDs.union(spaceIDs)
            if let salvaged = current.salvagedSpaces {
                // Spaces that aren't in the list now, but will be in the new one.
                keptSpaces?.formUnion(salvaged.map(\.id))
                keptSpaces?.formUnion(await MainActor.run { SidecarWriteService.storedSpaceIDs(in: store()) })
            }
        }
        let saved = Dictionary(plan.entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let filenames = Dictionary(
            plan.entries.filter { $0.folder == "images" }.map { ($0.stem, ($0.path as NSString).lastPathComponent) },
            uniquingKeysWith: { first, _ in first })

        // Spaces come before items, so that items find them when the apps read the files. A Space that
        // is back doesn't count as missing the next time, so everything else that belongs to it goes first.
        if !spaces.isEmpty {
            // Its place in the Space could neither be added now nor found missing later.
            guard !spaces.contains(where: { !current.arrivingSidecarIDs.isDisjoint(with: $0.itemIDs) }) else {
                throw LibraryBackupError.iCloudNotReady
            }
            result.failedDetails += plan.unknownMemberships
            var memberships: [SidecarWriteService.RestoredMembership] = []
            // What the library's own file says is newer than the backup.
            let salvaged = Dictionary((current.salvagedSpaces ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for space in spaces {
                try Task.checkCancellation()
                for entry in detailsByOwner[space.id] ?? [] { result.failedDetails += try addCopy(of: entry) ? 0 : 1 }
                // Deleting a Space took these items out of it. The others get their place with their sidecar.
                for id in space.itemIDs where salvaged[space.id] == nil && current.sidecarIDs.contains(id) {
                    guard let entry = saved["metadata/\(id).json"], let filename = filenames[id] else { continue }
                    guard let sidecar = read(entry, as: SidecarMetadata.self) else {
                        try requireSource()
                        result.failedDetails += 1
                        continue
                    }
                    memberships.append(.init(sidecar: sidecar, filename: filename, spaceID: space.id))
                }
            }
            let guidance = saved["spaces.json"].flatMap(source.data(of:)).flatMap(SpaceListFile.decode)
            try requireSource()
            let damagedList = try setAsideDamagedSpaces()
            let restoredIDs = Set(spaces.map(\.id))
            let list = spaces.map { salvaged[$0.id] ?? $0.space } + salvaged.values.filter { !restoredIDs.contains($0.id) }
            let isSaved = await MainActor.run { [memberships] in
                SidecarWriteService.restoreSpaces(
                    list, memberships: memberships, guidance: guidance, context: store(),
                    rootURL: library, isUsingiCloud: isUsingiCloud)
            }
            guard isSaved else {
                if let damagedList {
                    _ = try? FileManager.default.moveWithoutReplacing(
                        damagedList, to: library.appendingPathComponent("spaces.json"))
                }
                throw LibraryBackupError.changesNotSaved
            }
        }

        for item in items {
            try Task.checkCancellation()
            do {
                // Before anything is added, so that a damaged one leaves no original without details.
                let sidecar = try restoredSidecar(of: item, spaceIDs: keptSpaces)
                // With its sidecar in the library, an item is complete as soon as its original is there.
                // Otherwise comments go second, because those of an item that can't come back would keep
                // out the ones of a better backup.
                let isCompleteWithMedia = current.sidecarIDs.contains(item.id)
                func addDetails() throws {
                    for entry in detailsByOwner[item.id] ?? [] { result.failedDetails += try addCopy(of: entry) ? 0 : 1 }
                }
                if isCompleteWithMedia { try addDetails() }
                guard try addCopy(of: item.media) else { throw LibraryBackupError.unreadableBackup }
                if !isCompleteWithMedia { try addDetails() }
                if let thumbnail = item.thumbnail, !current.exists(thumbnail) { _ = try addCopy(of: thumbnail) }
                // Goes last, because the apps show an item as soon as its sidecar is there.
                try SidecarWriteService.restoreSidecar(
                    sidecar, id: item.id, rootURL: library, isUsingiCloud: isUsingiCloud)
                result.restoredItems += 1
            } catch let error where error is BackupSourceError || error as? LibraryBackupError == .unreadableBackup {
                print("[Restore] Couldn't restore \(item.id): \(error)")
                result.failedItems += 1
            }
            status.completed += 1
            progress(status)
        }

        if includesDetails {
            for entry in plan.details where !current.exists(entry) { result.failedDetails += try addCopy(of: entry) ? 0 : 1 }
        }
        return result
    }

    /// Adds a file unless the library has one, and only when the copy is intact.
    /// Returns false when it isn't.
    private func addCopy(of entry: BackupEntry) throws -> Bool {
        let target = library.appendingPathComponent(entry.path)
        guard ICloudFile.entryURL(for: target) == nil else { return true }
        guard let copy = source.url(of: entry) else { return false }
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // An interrupted copy must not look like a complete file.
        let partial = folder.appendingPathComponent("\(Self.partialPrefix)\(target.lastPathComponent)")
        defer { try? FileManager.default.removeItem(at: partial) }
        do {
            guard try BackupFolder.copy(copy, to: partial).sha256 == entry.sha256 else { return false }
        } catch is BackupSourceError {
            try requireSource()
            return false
        }
        guard ICloudFile.entryURL(for: target) == nil else { return true }
        _ = try FileManager.default.moveWithoutReplacing(partial, to: target)
        return true
    }

    private static let partialPrefix = ".restoring-"

    /// Left behind when the app quit during a restore. A recent one may belong to another device.
    private func removeInterruptedCopies() {
        let fm = FileManager.default
        for folder in (try? fm.contentsOfDirectory(at: library, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(Self.partialPrefix) {
                let file = folder.appendingPathComponent(name)
                guard let date = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                      Date.now.timeIntervalSince(date) > 3600 else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }

    /// An unplugged drive isn't a damaged copy.
    private func requireSource() throws {
        guard FileManager.default.fileExists(atPath: source.indexFolder.path) else {
            throw LibraryBackupError.locationUnavailable
        }
    }

    /// Keeps the item in all of its Spaces when `spaceIDs` is nil.
    private func restoredSidecar(of item: RestorePlan.Item, spaceIDs: Set<String>?) throws -> [String: Any] {
        guard let data = source.data(of: item.sidecar),
              var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            try requireSource()
            throw LibraryBackupError.unreadableBackup
        }
        guard let spaceIDs else { return json }
        // Not Spaces that are gone and stay gone.
        if let ids = json["spaceIds"] as? [String] { json["spaceIds"] = ids.filter(spaceIDs.contains) }
        if let id = json["spaceId"] as? String, !spaceIDs.contains(id) { json["spaceId"] = nil }
        return json
    }

    /// A list that can't be read would block every edit of Spaces. It is kept under another name.
    private func setAsideDamagedSpaces() throws -> URL? {
        let url = library.appendingPathComponent("spaces.json")
        guard access.state(url) == .downloaded, let data = try? Data(contentsOf: url),
              SpaceListFile.decode(data) == nil else { return nil }
        let damaged = library.appendingPathComponent("spaces damaged \(UUID().uuidString.prefix(4)).json")
        try FileManager.default.moveItem(at: url, to: damaged)
        return damaged
    }
}
