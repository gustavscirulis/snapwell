import Foundation
import Observation

/// The canvas layouts of this library, shared by its windows. Each platform makes `shared`.
@Observable
@MainActor
final class SpaceCanvasStore {
    enum LoadState: Equatable {
        case notLoaded, waitingForICloud, unreadable, ready
    }

    /// An edit that isn't in the library yet, for example while iCloud downloads the file.
    private struct UnsavedEdit: Codable {
        var queuedAt: Date
        /// In the format of a canvas file.
        var layout: Data
    }

    static let canvasSpacesKey = "canvasSpaceIds"
    static let unsavedEditsKey = "unsavedCanvasEdits"

    private(set) var layouts: [String: CanvasPlacements] = [:]
    private(set) var states: [String: LoadState] = [:]
    /// Which Spaces open as a canvas. Local to this device, like the other view settings.
    private var canvasSpaceIds: Set<String>
    /// Kept on disk, so that quitting doesn't lose them.
    @ObservationIgnored private var unsaved: [String: UnsavedEdit]
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retryDelay: Duration = .seconds(5)

    @ObservationIgnored private var stamps: [String: CanvasFiles.Stamp] = [:]
    /// The library may not be known yet, and can move to iCloud while the app is open.
    @ObservationIgnored private let library: @MainActor () -> CanvasFiles?
    @ObservationIgnored private var openRoot: URL?
    @ObservationIgnored private let defaults: UserDefaults

    init(library: @escaping @MainActor () -> CanvasFiles?, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        canvasSpaceIds = Set(defaults.stringArray(forKey: Self.canvasSpacesKey) ?? [])
        unsaved = defaults.data(forKey: Self.unsavedEditsKey)
            .flatMap { try? JSONDecoder().decode([String: UnsavedEdit].self, from: $0) } ?? [:]
    }

    func showsCanvas(_ spaceId: String) -> Bool { canvasSpaceIds.contains(spaceId) }

    func setShowsCanvas(_ shows: Bool, for spaceId: String) {
        if shows { canvasSpaceIds.insert(spaceId) } else { canvasSpaceIds.remove(spaceId) }
        defaults.set(canvasSpaceIds.sorted(), forKey: Self.canvasSpacesKey)
    }

    private func files() -> CanvasFiles? {
        guard let files = library() else { return nil }
        if files.root != openRoot {
            if openRoot != nil {
                layouts = [:]
                states = [:]
                stamps = [:]
            }
            openRoot = files.root
        }
        return files
    }

    func state(of spaceId: String) -> LoadState { states[spaceId] ?? .notLoaded }

    /// Reads the file again and keeps the newest position of each item. Nothing is written
    /// until someone changes the layout, so opening a canvas can't replace a file that iCloud
    /// hasn't listed yet.
    func load(_ spaceId: String) {
        guard let files = files() else { return }
        // From before reading, so that a change meanwhile is noticed.
        stamps[spaceId] = files.stamp(spaceId: spaceId)
        let state: LoadState
        let known = CanvasFile.newest(layouts[spaceId] ?? [:], unsavedPlacements(spaceId))
        switch files.read(spaceId: spaceId) {
        case .missing:
            if known != layouts[spaceId] ?? [:] { layouts[spaceId] = known }
            state = .ready
        case .placements(let saved):
            // A position chosen by Snapwell on this device gives way to the saved one.
            let merged = CanvasFile.newest(saved, known)
            if merged != layouts[spaceId] { layouts[spaceId] = merged }
            state = .ready
        case .waiting:
            // A layout that is already open stays usable while iCloud fetches a newer one.
            state = states[spaceId] == .ready ? .ready : .waitingForICloud
        case .unreadable:
            state = .unreadable
        }
        if states[spaceId] != state { states[spaceId] = state }
        saveUnsavedEdits()
    }

    /// Whether there is something new to load, such as a change that arrived from another device.
    func hasChanged(_ spaceId: String) -> Bool {
        guard let files = files() else { return false }
        return state(of: spaceId) != .ready || files.stamp(spaceId: spaceId) != stamps[spaceId]
    }

    /// Gives items without a position a place. This isn't an edit, so it isn't saved by itself.
    func place(_ shapes: [CanvasItemShape], in spaceId: String) {
        guard state(of: spaceId) == .ready else { return }
        let current = layouts[spaceId] ?? [:]
        let placed = CanvasGeometry.placing(shapes, in: current)
        if placed != current { layouts[spaceId] = placed }
    }

    /// Saves positions chosen by a person, and returns the ones they replace.
    @discardableResult
    func apply(_ changes: CanvasPlacements, to spaceId: String, now: Date = .now) -> CanvasPlacements {
        guard !changes.isEmpty else { return [:] }
        var layout = layouts[spaceId] ?? [:]
        var saved: CanvasPlacements = [:]
        if case .placements(let placements) = files()?.read(spaceId: spaceId) { saved = placements }
        var previous: CanvasPlacements = [:]
        for (id, change) in changes {
            previous[id] = layout[id]
            var placement = change
            // Later than any earlier edit, even if another device's clock is ahead.
            let lastEdit = max(layout[id]?.editedAt ?? 0, saved[id]?.editedAt ?? 0)
            placement.editedAt = max(now.timeIntervalSince1970, lastEdit + 0.001)
            layout[id] = placement
        }
        layouts[spaceId] = layout
        save(layout, spaceId: spaceId, now: now)
        return previous
    }

    // MARK: - Saving

    var hasUnsavedChanges: Bool { !unsaved.isEmpty }

    func hasUnsavedChanges(_ spaceId: String) -> Bool { unsaved[spaceId] != nil }

    private func unsavedPlacements(_ spaceId: String) -> CanvasPlacements {
        unsaved[spaceId].flatMap { CanvasFile.decode($0.layout) } ?? [:]
    }

    private func save(_ placements: CanvasPlacements, spaceId: String, now: Date) {
        let queuedAt = unsaved[spaceId]?.queuedAt ?? now
        let placements = CanvasFile.newest(unsavedPlacements(spaceId), placements)
        if files()?.write(placements, spaceId: spaceId, queuedAt: queuedAt, now: now) == true {
            if unsaved.removeValue(forKey: spaceId) != nil {
                keepUnsavedEdits()
                showSavedLayout(spaceId)
            }
        } else if let layout = try? CanvasFile.merging(placements, into: nil) {
            unsaved[spaceId] = UnsavedEdit(queuedAt: queuedAt, layout: layout)
            keepUnsavedEdits()
            retryDelay = .seconds(5)
            retryLater()
        }
    }

    /// The file an edit was merged into can hold an arrangement this device hasn't seen yet.
    private func showSavedLayout(_ spaceId: String) {
        guard let layout = layouts[spaceId], case .placements(let saved) = files()?.read(spaceId: spaceId)
        else { return }
        let merged = CanvasFile.newest(saved, layout)
        if merged != layout { layouts[spaceId] = merged }
    }

    /// Tries again to save edits that are waiting, including those from an earlier launch.
    func saveUnsavedEdits(now: Date = .now) {
        for (spaceId, edit) in unsaved {
            guard files()?.write(
                unsavedPlacements(spaceId), spaceId: spaceId, queuedAt: edit.queuedAt, now: now
            ) == true else { continue }
            unsaved[spaceId] = nil
            keepUnsavedEdits()
            showSavedLayout(spaceId)
        }
        retryLater()
    }

    private func keepUnsavedEdits() {
        if unsaved.isEmpty {
            defaults.removeObject(forKey: Self.unsavedEditsKey)
        } else if let data = try? JSONEncoder().encode(unsaved) {
            defaults.set(data, forKey: Self.unsavedEditsKey)
        }
    }

    private func retryLater() {
        guard !unsaved.isEmpty, retry == nil else { return }
        let delay = retryDelay
        // A damaged file may never accept the edit, so ask less and less often.
        retryDelay = min(delay * 2, .seconds(300))
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            retry = nil
            saveUnsavedEdits()
        }
    }

    /// Moves layouts saved while iCloud was unavailable into the iCloud library.
    func adoptLayouts(from localRoot: URL) {
        for (file, placements) in files()?.localLayouts(in: localRoot) ?? [] {
            let spaceId = file.deletingPathExtension().lastPathComponent
            save(placements, spaceId: spaceId, now: .now)
            if let layout = layouts[spaceId] { layouts[spaceId] = CanvasFile.newest(layout, placements) }
            // What couldn't be saved yet is kept with the other unsaved edits.
            try? FileManager.default.removeItem(at: file)
        }
    }
}
