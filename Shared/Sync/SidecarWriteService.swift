import Foundation
import SwiftData

/// Merges edits into existing sidecars on both platforms. Edits made while an iCloud file is a
/// placeholder are journaled locally, then merged into the downloaded JSON before the next sync.
/// The Mac app calls this through `MetadataSidecarService`.
@MainActor
enum SidecarWriteService {
    private struct PendingAnalysis: Codable {
        let imageContext: String
        let imageSummary: String
        let moments: [VideoMoment]?
        let patterns: [SidecarPattern]
        let analyzedAt: Date
    }

    private struct PendingItemEdit: Codable {
        let baseline: SidecarMetadata
        var filename: String?
        /// Replaces the whole list. Used when the previous membership isn't known.
        var spaceIds: [String]?
        /// Changes to the list, so Spaces added on another device are kept.
        var addedSpaceIds: [String]?
        var removedSpaceIds: [String]?
        var analysis: PendingAnalysis?
        var addedSourceURL: String?
        var removedSourceURL: String?
    }

    /// The parts of a Space that can be edited on their own.
    enum SpaceField: String, Codable {
        case name, order, visibility, guidance, symbol

        var keys: [String] {
            switch self {
            case .name: ["name"]
            case .order: ["order"]
            case .visibility: ["hideFromAllMedia"]
            case .guidance: ["customPrompt", "useCustomPrompt"]
            case .symbol: ["symbolName", "isSymbolManuallySelected"]
            }
        }
    }

    private struct PendingSpaceEdit: Codable {
        let id: String
        /// Nil means delete this space.
        let value: SidecarSpace?
        /// The edited parts, or nil for the whole Space.
        var fields: Set<SpaceField>?
        /// An unedited Space that a new file has to list. Ignored when a file already exists.
        var isForNewFile: Bool?
        /// A Space from a local library. One with the same ID in the file is newer.
        var isMigrated: Bool?

        /// Both edits may still be waiting, so parts changed by the earlier one are kept.
        func following(_ earlier: PendingSpaceEdit?) -> PendingSpaceEdit {
            guard value != nil, let earlier, earlier.isForNewFile != true, earlier.isMigrated != true else { return self }
            var combined = self
            if let fields, earlier.value != nil, let earlierFields = earlier.fields {
                combined.fields = fields.union(earlierFields)
            } else {
                combined.fields = nil
            }
            return combined
        }
    }

    private struct PendingGuidance: Codable {
        let text: String?
        let isEnabled: Bool
    }

    private struct PendingRoot: Codable {
        var items: [String: PendingItemEdit] = [:]
        var spaces: [String: PendingSpaceEdit] = [:]
        // Optional so that journals saved by earlier versions still decode.
        var guidance: PendingGuidance?
        var spacesQueuedAt: Date?

        var hasSpaceEdits: Bool { !spaces.isEmpty || guidance != nil }
        var isEmpty: Bool { items.isEmpty && !hasSpaceEdits }
    }

    /// How long iCloud gets to list an existing spaces.json before a new one is written.
    static let unlistedSpacesGracePeriod: TimeInterval = 60

    private nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let journalURL: URL = {
        if AutomationEnvironment.isEnabled {
            return AutomationEnvironment.rootURL.appendingPathComponent("pending-sidecar-edits.json")
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Snapwell/pending-sidecar-edits.json")
    }()

    private static func loadJournal() -> [String: PendingRoot] {
        guard let data = try? Data(contentsOf: journalURL),
              let decoded = try? decoder.decode([String: PendingRoot].self, from: data) else { return [:] }
        return decoded
    }

    private static var journal: [String: PendingRoot] = loadJournal()

    static func reloadPendingFromDisk() {
        journal = loadJournal()
    }

    private static func key(for rootURL: URL) -> String { rootURL.standardizedFileURL.path }

    @discardableResult
    private static func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try encoder.encode(journal).write(to: journalURL, options: .atomic)
            return true
        } catch {
            print("[SidecarWrite] Failed to save pending edit journal: \(error)")
            return false
        }
    }

    /// Mac callers pass the storage mode. iOS callers rely on the active library.
    private static func usesICloud(_ rootURL: URL) -> Bool {
        #if os(iOS)
        FileSystemManager.shared?.isUsingiCloud == true &&
            FileSystemManager.shared?.rootURL?.standardizedFileURL == rootURL.standardizedFileURL
        #else
        false
        #endif
    }

    private static func state(of url: URL, isUsingiCloud: Bool) -> DownloadState {
        let hasPlaceholder = FileManager.default.fileExists(atPath: ICloudFile.placeholderURL(for: url).path)
        return ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud || hasPlaceholder)
    }

    nonisolated static func writeImportedSidecar(_ sidecar: SidecarMetadata, to url: URL) throws {
        try encoder.encode(sidecar).write(to: url, options: .atomic)
    }

    static func writeEmbeddedVideoMetadata(
        _ metadata: EmbeddedVideoMetadata, id: String, rootURL: URL, isUsingiCloud: Bool
    ) -> EmbeddedVideoMetadata? {
        let url = rootURL.appendingPathComponent("metadata/\(id).json")
        do {
            return try EmbeddedVideoMetadataBackfill.merge(metadata, id: id, at: url, isUsingiCloud: isUsingiCloud)
        } catch {
            print("[SidecarWrite] Failed to save embedded metadata for \(id): \(error)")
            return nil
        }
    }

    private static func baseline(for item: MediaItem) -> SidecarMetadata {
        SidecarMetadata(
            id: item.id, type: item.mediaType.rawValue, width: item.width, height: item.height,
            createdAt: item.createdAt, duration: item.duration, spaceIds: item.orderedSpaceIDs,
            imageContext: item.analysisResult?.imageContext,
            moments: item.analysisResult?.moments,
            imageSummary: item.analysisResult?.imageSummary,
            patterns: item.analysisResult?.patterns.map {
                SidecarPattern(name: $0.name, confidence: $0.confidence)
            },
            sourceURL: item.sourceURL, analyzedAt: item.analysisResult?.analyzedAt,
            embeddedVideoMetadata: item.embeddedVideoMetadata
        )
    }

    /// Pass the Space IDs from before the edit so that only the difference is merged.
    static func writeSpaceMembership(
        for item: MediaItem, previous: [String]? = nil, rootURL: URL, isUsingiCloud: Bool? = nil
    ) {
        let current = item.orderedSpaceIDs
        enqueueItem(item, rootURL: rootURL, isUsingiCloud: isUsingiCloud) { edit in
            guard let previous, edit.spaceIds == nil else {
                edit.spaceIds = current
                edit.addedSpaceIds = nil
                edit.removedSpaceIds = nil
                return
            }
            let added = current.filter { !previous.contains($0) }
            let removed = previous.filter { !current.contains($0) }
            edit.addedSpaceIds = (edit.addedSpaceIds ?? []).filter { !removed.contains($0) && !added.contains($0) } + added
            edit.removedSpaceIds = (edit.removedSpaceIds ?? []).filter { !added.contains($0) && !removed.contains($0) } + removed
        }
    }

    static func writeSpaceId(for item: MediaItem, rootURL: URL) {
        writeSpaceMembership(for: item, rootURL: rootURL)
    }

    static func writeAnalysis(for item: MediaItem, rootURL: URL, isUsingiCloud: Bool? = nil) {
        guard let result = item.analysisResult else { return }
        enqueueItem(item, rootURL: rootURL, isUsingiCloud: isUsingiCloud) { edit in
            edit.analysis = PendingAnalysis(
                imageContext: result.imageContext, imageSummary: result.imageSummary,
                moments: result.moments,
                patterns: result.patterns.map { SidecarPattern(name: $0.name, confidence: $0.confidence) },
                analyzedAt: result.analyzedAt
            )
        }
    }

    /// Adds a link, unless the file has one by the time it is written.
    static func addSourceURL(_ link: String, to item: MediaItem, rootURL: URL, isUsingiCloud: Bool? = nil) {
        enqueueItem(item, rootURL: rootURL, isUsingiCloud: isUsingiCloud) {
            ($0.addedSourceURL, $0.removedSourceURL) = (link, nil)
        }
    }

    /// Removes a link that was added, but not one that replaced it.
    static func removeSourceURL(_ link: String, from item: MediaItem, rootURL: URL, isUsingiCloud: Bool? = nil) {
        enqueueItem(item, rootURL: rootURL, isUsingiCloud: isUsingiCloud) {
            ($0.addedSourceURL, $0.removedSourceURL) = (nil, link)
        }
    }

    /// Writes the edit straight away when the file is here, and journals it otherwise.
    private static func enqueueItem(
        _ item: MediaItem, rootURL: URL, isUsingiCloud: Bool?, change: (inout PendingItemEdit) -> Void
    ) {
        // A new sidecar would bring back half of an item that another device deleted.
        guard !wasDeletedElsewhere(filename: item.filename, id: item.id, rootURL: rootURL) else {
            discardItemEdit(id: item.id, rootURL: rootURL)
            return
        }
        let rootKey = key(for: rootURL)
        var root = journal[rootKey] ?? PendingRoot()
        var edit = root.items[item.id] ?? PendingItemEdit(baseline: baseline(for: item), filename: item.filename)
        change(&edit)
        let wasPending = root.items[item.id] != nil
        if flushItem(edit, id: item.id, rootURL: rootURL, isUsingiCloud: isUsingiCloud ?? usesICloud(rootURL)) {
            guard wasPending else { return }
            root.items.removeValue(forKey: item.id)
        } else {
            root.items[item.id] = edit
        }
        save(root, for: rootKey)
    }

    private static func save(_ root: PendingRoot, for rootKey: String) {
        journal[rootKey] = root.isEmpty ? nil : root
        persist()
    }

    /// Pass the edited `fields` so that changes to the others from another device are kept.
    static func upsertSpace(
        _ space: Space, fields: Set<SpaceField>? = nil, rootURL: URL, isUsingiCloud: Bool? = nil
    ) {
        upsertSpaces([space], fields: fields, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
    }

    /// Merges each supplied Space by ID, so Spaces from other devices are not dropped.
    static func upsertSpaces(
        _ spaces: [Space], fields: Set<SpaceField>? = nil, rootURL: URL, isUsingiCloud: Bool? = nil
    ) {
        let edits = spaces.map { PendingSpaceEdit(id: $0.id, value: sidecar(for: $0), fields: fields) }
        enqueueSpaces(edits, context: spaces.first?.modelContext, rootURL: rootURL, isUsingiCloud: isUsingiCloud)
    }

    /// Call after deleting the Space from `context`.
    static func deleteSpace(id: String, from context: ModelContext?, rootURL: URL, isUsingiCloud: Bool? = nil) {
        enqueueSpaces(
            [PendingSpaceEdit(id: id, value: nil)], context: context, rootURL: rootURL, isUsingiCloud: isUsingiCloud
        )
    }

    static func writeAllSpaceGuidance(
        _ text: String?, isEnabled: Bool, from context: ModelContext?, rootURL: URL, isUsingiCloud: Bool? = nil
    ) {
        enqueueSpaces(
            [], guidance: PendingGuidance(text: text, isEnabled: isEnabled),
            context: context, rootURL: rootURL, isUsingiCloud: isUsingiCloud
        )
    }

    /// Queues Spaces from a local library until iCloud's list can be read or a new one written.
    /// Returns whether they are safely stored.
    static func addMigratedSpaces(_ spaces: [SidecarSpace], rootURL: URL) -> Bool {
        let rootKey = key(for: rootURL)
        var root = journal[rootKey] ?? PendingRoot()
        // Edits that are already waiting are newer.
        for space in spaces where root.spaces[space.id] == nil {
            root.spaces[space.id] = PendingSpaceEdit(id: space.id, value: space, isMigrated: true)
        }
        if root.spacesQueuedAt == nil { root.spacesQueuedAt = .now }
        journal[rootKey] = root.isEmpty ? nil : root
        return persist()
    }

    // MARK: - Restoring from a backup

    /// An item that is still in the library and belongs back in a restored Space.
    struct RestoredMembership: Sendable {
        let sidecar: SidecarMetadata
        let filename: String
        let spaceID: String
    }

    /// Adds Spaces that are missing from the library, and puts items back in them. A Space with the
    /// same ID in the file is newer. Without a Spaces file, so are the Spaces in the store, and `guidance`
    /// is only used when the store has none.
    ///
    /// Everything is saved in the journal before the library changes, so that a Space can't come
    /// back without its items when the app quits halfway. Returns false when that isn't possible, for
    /// example because the disk is full. The Spaces and items are as before then.
    static func restoreSpaces(
        _ spaces: [SidecarSpace], memberships: [RestoredMembership], guidance: SidecarSpacesFile?,
        context: ModelContext? = nil, rootURL: URL, isUsingiCloud: Bool
    ) -> Bool {
        let rootKey = key(for: rootURL)
        var root = journal[rootKey] ?? PendingRoot()
        let hasFile = ICloudFile.entryURL(for: rootURL.appendingPathComponent("spaces.json")) != nil
        let stored = hasFile ? [] : (try? context?.fetch(FetchDescriptor<Space>())) ?? []
        let current = Dictionary(stored.map { ($0.id, sidecar(for: $0)) }, uniquingKeysWith: { first, _ in first })
        let edits = spaces.filter { root.spaces[$0.id]?.value == nil }
            .map { PendingSpaceEdit(id: $0.id, value: current[$0.id] ?? $0, isMigrated: true) }
        queueSpaces(
            edits,
            guidance: hasFile || !stored.isEmpty || root.guidance != nil ? nil : guidance.map { PendingGuidance(text: $0.allSpaceGuidance, isEnabled: $0.useAllSpaceGuidance) },
            context: context, rootURL: rootURL, in: &root
        )
        // Items that aren't in a Space of the store were taken out of it.
        for membership in memberships where current[membership.spaceID] == nil {
            let id = membership.sidecar.id, spaceID = membership.spaceID
            guard ICloudFile.entryURL(for: rootURL.appendingPathComponent("metadata/\(id).json")) != nil else { continue }
            var edit = root.items[id] ?? PendingItemEdit(baseline: membership.sidecar, filename: membership.filename)
            if edit.spaceIds != nil {
                edit.spaceIds = (edit.spaceIds ?? []).filter { $0 != spaceID } + [spaceID]
            } else {
                edit.addedSpaceIds = (edit.addedSpaceIds ?? []).filter { $0 != spaceID } + [spaceID]
                edit.removedSpaceIds = edit.removedSpaceIds?.filter { $0 != spaceID }
            }
            root.items[id] = edit
        }
        let previous = journal[rootKey]
        journal[rootKey] = root.isEmpty ? nil : root
        guard persist() else {
            journal[rootKey] = previous
            return false
        }
        flushPending(rootURL: rootURL, isUsingiCloud: isUsingiCloud)
        return true
    }

    static func storedSpaceIDs(in context: ModelContext?) -> Set<String> {
        Set(((try? context?.fetch(FetchDescriptor<Space>())) ?? []).map(\.id))
    }

    /// Adds an item's sidecar unless there is a readable one.
    nonisolated static func restoreSidecar(
        _ json: [String: Any], id: String, rootURL: URL, isUsingiCloud: Bool
    ) throws {
        let url = rootURL.appendingPathComponent("metadata/\(id).json")
        let restored = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        if ICloudFile.entryURL(for: url) != nil {
            guard ICloudFile.downloadState(of: url, isUsingiCloud: isUsingiCloud) == .downloaded,
                  let data = try? Data(contentsOf: url),
                  (try? JSONSerialization.jsonObject(with: data)) == nil else { return }
            try restored.write(to: url, options: .atomic)
            return
        }
        // A newer one may arrive from iCloud at this moment.
        let partial = url.deletingLastPathComponent().appendingPathComponent(".restoring-\(id).json")
        defer { try? FileManager.default.removeItem(at: partial) }
        try restored.write(to: partial, options: .atomic)
        _ = try FileManager.default.moveWithoutReplacing(partial, to: url)
    }

    private static func sidecar(for space: Space) -> SidecarSpace {
        SidecarSpace(
            id: space.id, name: space.name, order: space.order, createdAt: space.createdAt,
            customPrompt: space.customPrompt, useCustomPrompt: space.useCustomPrompt,
            hideFromAllMedia: space.hideFromAllMedia,
            symbolName: space.symbolName,
            isSymbolManuallySelected: space.isSymbolManuallySelected
        )
    }

    private static func enqueueSpaces(
        _ edits: [PendingSpaceEdit], guidance: PendingGuidance? = nil, context: ModelContext?,
        rootURL: URL, isUsingiCloud: Bool?
    ) {
        guard !edits.isEmpty || guidance != nil else { return }
        let rootKey = key(for: rootURL)
        var root = journal[rootKey] ?? PendingRoot()
        queueSpaces(edits, guidance: guidance, context: context, rootURL: rootURL, in: &root)
        if flushSpaces(root, rootURL: rootURL, isUsingiCloud: isUsingiCloud ?? usesICloud(rootURL)) {
            root.spaces = [:]
            root.guidance = nil
            root.spacesQueuedAt = nil
        }
        guard journal[rootKey] != nil || !root.isEmpty else { return }
        save(root, for: rootKey)
    }

    private static func queueSpaces(
        _ edits: [PendingSpaceEdit], guidance: PendingGuidance?, context: ModelContext?, rootURL: URL,
        in root: inout PendingRoot
    ) {
        guard !edits.isEmpty || guidance != nil else { return }
        for edit in edits { root.spaces[edit.id] = edit.following(root.spaces[edit.id]) }
        // A new file has to list every Space, or the next sync would remove the others.
        if let context, ICloudFile.entryURL(for: rootURL.appendingPathComponent("spaces.json")) == nil {
            for space in (try? context.fetch(FetchDescriptor<Space>())) ?? [] where root.spaces[space.id] == nil {
                root.spaces[space.id] = PendingSpaceEdit(id: space.id, value: sidecar(for: space), isForNewFile: true)
            }
        }
        if let guidance { root.guidance = guidance }
        if root.spacesQueuedAt == nil { root.spacesQueuedAt = .now }
    }

    /// Legacy bulk writer.
    static func writeSpaces(_ spaces: [Space], rootURL: URL) {
        upsertSpaces(spaces, rootURL: rootURL)
    }

    static func hasPendingItemEdit(id: String, rootURL: URL) -> Bool {
        journal[key(for: rootURL)]?.items[id] != nil
    }

    static func pendingItemIDs(rootURL: URL) -> Set<String> {
        Set((journal[key(for: rootURL)]?.items ?? [:]).keys)
    }

    static func discardItemEdit(id: String, rootURL: URL) {
        let rootKey = key(for: rootURL)
        guard var root = journal[rootKey], root.items.removeValue(forKey: id) != nil else { return }
        save(root, for: rootKey)
    }

    static func hasPendingSpaceEdits(rootURL: URL) -> Bool {
        journal[key(for: rootURL)]?.hasSpaceEdits == true
    }

    static func flushPending(rootURL: URL, isUsingiCloud: Bool? = nil, now: Date = .now) {
        let rootKey = key(for: rootURL)
        guard var root = journal[rootKey] else { return }
        let isUsingiCloud = isUsingiCloud ?? usesICloud(rootURL)
        var changed = false
        for (id, edit) in root.items.sorted(by: { $0.key < $1.key }) {
            if wasDeletedElsewhere(filename: edit.filename, id: id, rootURL: rootURL)
                || flushItem(edit, id: id, rootURL: rootURL, isUsingiCloud: isUsingiCloud) {
                root.items.removeValue(forKey: id)
                changed = true
            }
        }
        if root.hasSpaceEdits, flushSpaces(root, rootURL: rootURL, isUsingiCloud: isUsingiCloud, now: now) {
            root.spaces = [:]
            root.guidance = nil
            root.spacesQueuedAt = nil
            changed = true
        }
        if changed { save(root, for: rootKey) }
    }

    /// The sidecar and original are both gone.
    private static func wasDeletedElsewhere(filename: String?, id: String, rootURL: URL) -> Bool {
        let images = rootURL.appendingPathComponent("images", isDirectory: true)
        guard let filename, FileManager.default.fileExists(atPath: images.path) else { return false }
        return ICloudFile.entryURL(for: rootURL.appendingPathComponent("metadata/\(id).json")) == nil
            && ICloudFile.entryURL(for: images.appendingPathComponent(filename)) == nil
    }

    private static func flushItem(_ edit: PendingItemEdit, id: String, rootURL: URL, isUsingiCloud: Bool) -> Bool {
        let url = rootURL.appendingPathComponent("metadata/\(id).json")
        let state = state(of: url, isUsingiCloud: isUsingiCloud)
        if state == .downloading {
            DownloadRequester.shared.requestDownload(for: url)
            return false
        }
        let data: Data
        if state == .downloaded {
            guard let existing = try? Data(contentsOf: url) else { return false }
            data = existing
        } else {
            guard let baseline = try? encoder.encode(edit.baseline) else { return false }
            data = baseline
        }
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        var spaceIds = edit.spaceIds
        if spaceIds == nil, edit.addedSpaceIds != nil || edit.removedSpaceIds != nil {
            let added = edit.addedSpaceIds ?? []
            let dropped = Set(added + (edit.removedSpaceIds ?? []))
            var existing = json["spaceIds"] as? [String] ?? []
            if existing.isEmpty, let legacy = json["spaceId"] as? String { existing = [legacy] }
            spaceIds = existing.filter { !dropped.contains($0) } + added
        }
        if let ids = spaceIds {
            json.removeValue(forKey: "spaceId")
            if ids.isEmpty { json.removeValue(forKey: "spaceIds") }
            else { json["spaceIds"] = ids }
        }
        let savedLink = json["sourceURL"] as? String ?? ""
        if let link = edit.removedSourceURL, savedLink.isEmpty || link == savedLink {
            json.removeValue(forKey: "sourceURL")
            // A missing link can also mean that it was never saved, so other devices are told which one to remove.
            json["removedSourceURL"] = link
        }
        if let link = edit.addedSourceURL, savedLink.isEmpty {
            json["sourceURL"] = link
            if json["removedSourceURL"] as? String == link { json.removeValue(forKey: "removedSourceURL") }
        }
        // Another device may have saved a later analysis while this one was waiting.
        let savedAnalysis = (json["analyzedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        if let analysis = edit.analysis {
            let pending = SavedAnalysis(
                context: analysis.imageContext, summary: analysis.imageSummary,
                patterns: analysis.patterns.map { PatternTag(name: $0.name, confidence: $0.confidence) },
                moments: analysis.moments
            )
            let saved = SavedAnalysis(json: json)
            if state == .notPresent {
                pending.write(to: &json)
                json["analyzedAt"] = ISO8601DateFormatter().string(from: analysis.analyzedAt)
            } else if analysis.analyzedAt >= (savedAnalysis ?? .distantPast) {
                pending.keepingDescription(of: saved).write(to: &json)
                json["analyzedAt"] = ISO8601DateFormatter().string(from: analysis.analyzedAt)
            } else {
                let merged = saved.keepingDescription(of: pending)
                if merged != saved { merged.write(to: &json) }
            }
        }
        do {
            let output = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try output.write(to: url, options: .atomic)
            return true
        } catch {
            print("[SidecarWrite] Failed to merge \(id): \(error)")
            return false
        }
    }

    private static func flushSpaces(
        _ root: PendingRoot, rootURL: URL, isUsingiCloud: Bool, now: Date = .now
    ) -> Bool {
        let url = rootURL.appendingPathComponent("spaces.json")
        let state = state(of: url, isUsingiCloud: isUsingiCloud)
        if state == .downloading {
            DownloadRequester.shared.requestDownload(for: url)
            return false
        }
        // On a new device iCloud may not have listed the file yet. Writing a new one would replace it.
        if state == .notPresent, isUsingiCloud,
           now.timeIntervalSince(root.spacesQueuedAt ?? now) < unlistedSpacesGracePeriod {
            return false
        }
        var json: [String: Any] = [
            "spaces": [],
            "useAllSpaceGuidance": UserDefaults.standard.bool(forKey: "useAllSpacePrompt")
        ]
        if let guidance = UserDefaults.standard.string(forKey: "allSpacePrompt") {
            json["allSpaceGuidance"] = guidance
        }
        if state == .downloaded {
            guard let data = try? Data(contentsOf: url) else { return false }
            if let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                json = existing
            } else if let legacy = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                json["spaces"] = legacy
            } else {
                return false
            }
        }
        guard var spaces = json["spaces"] as? [[String: Any]] else { return false }
        do {
            for edit in root.spaces.values {
                let previous = spaces.first { $0["id"] as? String == edit.id }
                if state == .downloaded {
                    if edit.isForNewFile == true || (edit.isMigrated == true && previous != nil) { continue }
                    // Reordering names every Space, including one that another device just deleted.
                    if previous == nil, edit.fields == [.order] { continue }
                }
                spaces.removeAll { $0["id"] as? String == edit.id }
                guard let value = edit.value else { continue }
                let encoded = try encoder.encode(value)
                guard let fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                    return false
                }
                var merged = previous ?? [:]
                let editedKeys = previous == nil ? nil : edit.fields.map { Set($0.flatMap(\.keys)) }
                for (key, fieldValue) in fields where editedKeys?.contains(key) != false {
                    if value.symbolName == nil,
                       (key == "symbolName" || key == "isSymbolManuallySelected") {
                        continue
                    }
                    merged[key] = fieldValue
                }
                if value.customPrompt == nil, editedKeys?.contains("customPrompt") != false { merged.removeValue(forKey: "customPrompt") }
                spaces.append(merged)
            }
            if let guidance = root.guidance {
                json["allSpaceGuidance"] = guidance.text
                json["useAllSpaceGuidance"] = guidance.isEnabled
            }
            spaces.sort { ($0["order"] as? Int ?? 0) < ($1["order"] as? Int ?? 0) }
            json["spaces"] = spaces
            let output = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try output.write(to: url, options: .atomic)
            return true
        } catch {
            print("[SidecarWrite] Failed to merge spaces: \(error)")
            return false
        }
    }
}

extension MediaItem {
    /// Removes the link that another device removed, then takes the saved one if this item has none.
    func updateSourceURL(from sidecar: SidecarMetadata) {
        if let removed = sidecar.removedSourceURL, sourceURL == removed { sourceURL = nil }
        if sourceURL == nil, let saved = sidecar.sourceURL { sourceURL = saved }
    }
}
