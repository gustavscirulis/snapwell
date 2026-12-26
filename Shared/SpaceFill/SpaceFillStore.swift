import Foundation
import Observation

/// The rules of this library's Spaces and what has been decided for their items.
@Observable
@MainActor
final class SpaceFillStore {
    /// A change that isn't in the library yet, for example while iCloud downloads the file.
    private struct UnsavedRecord: Codable {
        var queuedAt: Date
        /// In the format of a rule file.
        var record: Data
    }

    static let unsavedKey = "unsavedSpaceRules"

    private(set) var records: [String: SpaceFillRecord] = [:]
    /// Spaces whose file was read, or that have none.
    private(set) var readable: Set<String> = []
    /// Kept on disk, so that quitting doesn't lose them.
    @ObservationIgnored private var unsaved: [String: UnsavedRecord]
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: Duration = .seconds(5)
    @ObservationIgnored private let library: @MainActor () -> SpaceFillFiles?
    @ObservationIgnored private var openRoot: URL?
    @ObservationIgnored private var openedAt = Date.distantPast
    /// Spaces that iCloud may still have a file for.
    @ObservationIgnored private(set) var unlisted: Set<String> = []
    @ObservationIgnored private let defaults: UserDefaults

    init(library: @escaping @MainActor () -> SpaceFillFiles?, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        unsaved = defaults.data(forKey: Self.unsavedKey)
            .flatMap { try? JSONDecoder().decode([String: UnsavedRecord].self, from: $0) } ?? [:]
    }

    /// The library can move to iCloud while the app is open.
    private func files(now: Date = .now) -> SpaceFillFiles? {
        guard let files = library() else { return nil }
        if files.root != openRoot {
            if openRoot != nil {
                records = [:]
                readable = []
            }
            openRoot = files.root
            openedAt = now
        }
        return files
    }

    func rule(for spaceId: String) -> SpaceFillRule { records[spaceId]?.rule ?? SpaceFillRule() }

    func isActive(_ spaceId: String) -> Bool { rule(for: spaceId).isActive }

    /// Reads the file again and keeps the newest of each change.
    func load(_ spaceId: String, now: Date = .now) {
        guard let files = files(now: now) else {
            readable.remove(spaceId)
            return
        }
        let known = SpaceFillRecord.newest(records[spaceId] ?? SpaceFillRecord(), unsavedRecord(spaceId))
        var merged = known
        var isReadable = true
        unlisted.remove(spaceId)
        switch files.read(spaceId: spaceId) {
        case .missing:
            // Soon after launch on a new device, the file may exist without being listed yet.
            if files.isUsingiCloud, now.timeIntervalSince(openedAt) < CanvasFile.unlistedGracePeriod {
                unlisted.insert(spaceId)
            }
        case .record(let saved): merged = SpaceFillRecord.newest(saved, known)
        case .waiting, .unreadable: isReadable = false
        }
        if merged != records[spaceId] ?? SpaceFillRecord() { records[spaceId] = merged }
        if isReadable != readable.contains(spaceId) {
            if isReadable { readable.insert(spaceId) } else { readable.remove(spaceId) }
        }
    }

    func setRule(text: String, isOn: Bool, for spaceId: String, now: Date = .now) {
        load(spaceId, now: now)
        let current = rule(for: spaceId)
        guard text != current.text || isOn != current.isOn else { return }
        // Later than any earlier edit, even if another device's clock is ahead.
        let editedAt = max(now.timeIntervalSince1970, current.editedAt + 0.001)
        save(SpaceFillRecord(rule: SpaceFillRule(text: text, isOn: isOn, editedAt: editedAt)), spaceId: spaceId, now: now)
    }

    func record(_ entries: [String: SpaceFillEntry], for spaceId: String, now: Date = .now) {
        guard !entries.isEmpty else { return }
        save(SpaceFillRecord(entries: entries), spaceId: spaceId, now: now)
    }

    // MARK: - Saving

    var hasUnsavedChanges: Bool { !unsaved.isEmpty }

    private func unsavedRecord(_ spaceId: String) -> SpaceFillRecord {
        unsaved[spaceId].flatMap { SpaceFillFile.decode($0.record) } ?? SpaceFillRecord()
    }

    private func save(_ change: SpaceFillRecord, spaceId: String, now: Date) {
        records[spaceId] = SpaceFillRecord.newest(records[spaceId] ?? SpaceFillRecord(), change)
        let queuedAt = unsaved[spaceId]?.queuedAt ?? now
        let pending = SpaceFillRecord.newest(unsavedRecord(spaceId), change)
        if files(now: now)?.write(pending, spaceId: spaceId, queuedAt: queuedAt, now: now) == true {
            if unsaved.removeValue(forKey: spaceId) != nil { keepUnsaved() }
        } else if let data = try? SpaceFillFile.merging(pending, into: nil) {
            unsaved[spaceId] = UnsavedRecord(queuedAt: queuedAt, record: data)
            keepUnsaved()
            retryDelay = .seconds(5)
            retryLater()
        }
    }

    /// Tries again to save what is waiting, including changes from an earlier launch.
    func saveUnsavedChanges(now: Date = .now) {
        for (spaceId, change) in unsaved {
            guard files(now: now)?.write(
                unsavedRecord(spaceId), spaceId: spaceId, queuedAt: change.queuedAt, now: now
            ) == true else { continue }
            unsaved[spaceId] = nil
            keepUnsaved()
            // The file can hold changes this device hasn't seen yet.
            load(spaceId, now: now)
        }
        retryLater()
    }

    private func keepUnsaved() {
        if unsaved.isEmpty {
            defaults.removeObject(forKey: Self.unsavedKey)
        } else if let data = try? JSONEncoder().encode(unsaved) {
            defaults.set(data, forKey: Self.unsavedKey)
        }
    }

    private func retryLater() {
        guard !unsaved.isEmpty, retry == nil else { return }
        let delay = retryDelay
        retryDelay = min(delay * 2, .seconds(300))
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            retry = nil
            saveUnsavedChanges()
        }
    }

    /// Moves rules saved while iCloud was unavailable into the iCloud library.
    func adoptRules(from localRoot: URL) {
        for (file, record) in files()?.localRecords(in: localRoot) ?? [] {
            save(record, spaceId: file.deletingPathExtension().lastPathComponent, now: .now)
            // What couldn't be saved yet is kept with the other unsaved changes.
            try? FileManager.default.removeItem(at: file)
        }
    }
}
