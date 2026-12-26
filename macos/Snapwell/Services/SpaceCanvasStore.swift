import Foundation
import Observation

/// The canvas layouts of this library, shared by its windows.
@Observable
@MainActor
final class SpaceCanvasStore {
    enum LoadState: Equatable {
        case notLoaded, waitingForICloud, unreadable, ready
    }

    static let shared = SpaceCanvasStore()
    static let canvasSpacesKey = "canvasSpaceIds"

    private(set) var layouts: [String: CanvasPlacements] = [:]
    private(set) var states: [String: LoadState] = [:]
    /// Which Spaces open as a canvas. Local to this Mac, like the other view settings.
    private var canvasSpaceIds: Set<String>
    /// Edits that couldn't be saved yet.
    @ObservationIgnored private var unsaved: Set<String> = []

    @ObservationIgnored private let sidecars: MetadataSidecarService
    @ObservationIgnored private let defaults: UserDefaults

    init(sidecars: MetadataSidecarService = .shared, defaults: UserDefaults = .standard) {
        self.sidecars = sidecars
        self.defaults = defaults
        canvasSpaceIds = Set(defaults.stringArray(forKey: Self.canvasSpacesKey) ?? [])
    }

    func showsCanvas(_ spaceId: String) -> Bool { canvasSpaceIds.contains(spaceId) }

    func setShowsCanvas(_ shows: Bool, for spaceId: String) {
        if shows { canvasSpaceIds.insert(spaceId) } else { canvasSpaceIds.remove(spaceId) }
        defaults.set(canvasSpaceIds.sorted(), forKey: Self.canvasSpacesKey)
    }

    func state(of spaceId: String) -> LoadState { states[spaceId] ?? .notLoaded }

    /// Reads the file again and keeps the newest position of each item. Nothing is written
    /// until someone moves an item, so opening a canvas can't replace a file that iCloud
    /// hasn't listed yet.
    func load(_ spaceId: String) {
        let state: LoadState
        switch sidecars.readCanvas(spaceId: spaceId) {
        case .missing:
            state = .ready
        case .placements(let saved):
            // A position chosen by Snapwell on this Mac gives way to the saved one.
            let merged = CanvasFile.newest(saved, layouts[spaceId] ?? [:])
            if merged != layouts[spaceId] { layouts[spaceId] = merged }
            state = .ready
        case .waiting:
            // A layout that is already open stays usable while iCloud fetches a newer one.
            state = states[spaceId] == .ready ? .ready : .waitingForICloud
        case .unreadable:
            state = states[spaceId] == .ready ? .ready : .unreadable
        }
        if states[spaceId] != state { states[spaceId] = state }
        if unsaved.contains(spaceId) { save(spaceId) }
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
        var previous: CanvasPlacements = [:]
        for (id, change) in changes {
            previous[id] = layout[id]
            var placement = change
            // Later than any earlier edit, even if another device's clock is ahead.
            placement.editedAt = max(now.timeIntervalSince1970, (layout[id]?.editedAt ?? 0) + 0.001)
            layout[id] = placement
        }
        layouts[spaceId] = layout
        save(spaceId)
        return previous
    }

    private func save(_ spaceId: String) {
        if sidecars.writeCanvas(layouts[spaceId] ?? [:], spaceId: spaceId) {
            unsaved.remove(spaceId)
        } else {
            unsaved.insert(spaceId)
        }
    }

    func hasUnsavedChanges(_ spaceId: String) -> Bool { unsaved.contains(spaceId) }
}
