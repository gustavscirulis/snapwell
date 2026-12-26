import Foundation
import SwiftUI

enum SidebarItem: Hashable {
    case all
    case space(String) // Space.id
}

enum SpaceMembershipAction {
    case toggle(String)
    case add(String)
    case remove(String)
    case clearAll
}

/// A measured grid cell that can receive the detail image on close.
struct DetailGridTarget: Equatable {
    let itemID: String
    let frame: CGRect
}

@Observable
@MainActor
final class AppState {
    var selectedIds: Set<String> = []
    var anchorId: String?

    init() {
        // Restore persisted state
        if let savedId = UserDefaults.standard.string(forKey: "lastActiveSpaceId") {
            sidebarSelection = .space(savedId)
        } else {
            sidebarSelection = .all
        }
    }

    var sidebarSelection: SidebarItem = .all {
        didSet {
            let newId: String? = if case .space(let id) = sidebarSelection { id } else { nil }
            UserDefaults.standard.set(newId, forKey: "lastActiveSpaceId")
        }
    }

    var activeSpaceId: String? {
        if case .space(let id) = sidebarSelection { return id }
        return nil
    }
    var searchText: String = ""
    var detailItem: String? = nil  // MediaItem id
    /// Frozen when detail opens, in DetailSplitViewRoot coordinates.
    var detailSourceFrame: CGRect? = nil
    var detailOpeningImage: NSImage? = nil
    var detailHidesSource = false
    /// Only the current, visible grid cell may become a close destination, in DetailSplitViewRoot coordinates.
    var detailGridTarget: DetailGridTarget? = nil
    var detailGridViewport: CGRect = .zero
    /// How far the grid is scrolled, so that pictures can glide from it to the canvas.
    @ObservationIgnored var gridScrollOffset: CGFloat = 0
    var isSettingsOpen: Bool = false
    var isDraggingFromApp: Bool = false

    /// Session-only audio override for full-screen video. nil = follow the
    /// persisted `videoAudioEnabled` setting. Deliberately not persisted —
    /// hitting mute lasts for the session, then resets to the setting.
    var videoAudioOverride: Bool?

    /// Effective audio state for full-screen video playback.
    var videoAudioEnabled: Bool {
        videoAudioOverride ?? UserDefaults.standard.bool(forKey: "videoAudioEnabled")
    }

    /// Items currently animating deletion (value 1). Absent entries are normal (stage 0).
    var deletingItemStages: [String: Int] = [:]

    func deleteStage(for id: String) -> Int {
        deletingItemStages[id] ?? 0
    }

    // Unified undo/redo stacks — hold both deletion and space-change snapshots in LIFO order
    private(set) var undoStack: [UndoBatch] = []
    private(set) var redoStack: [UndoBatch] = []

    // Toast notifications
    var toasts: [ToastMessage] = []

    func showToast(_ message: String, duration: Double = 3) {
        let toast = ToastMessage(message: message)
        withAnimation(SnapSpring.standard) {
            toasts.append(toast)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration))
            withAnimation(SnapSpring.fast) {
                toasts.removeAll { $0.id == toast.id }
            }
        }
    }

    func toggleSelection(_ id: String) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
        anchorId = id
    }

    func rangeSelect(targetId: String, orderedIds: [String]) {
        guard let anchor = anchorId else {
            selectedIds = [targetId]
            return
        }

        guard let anchorIndex = orderedIds.firstIndex(of: anchor),
              let targetIndex = orderedIds.firstIndex(of: targetId) else {
            selectedIds = [targetId]
            return
        }

        let start = min(anchorIndex, targetIndex)
        let end = max(anchorIndex, targetIndex)
        let rangeIds = orderedIds[start...end]
        selectedIds.formUnion(rangeIds)
        // Anchor stays — don't update on range select
    }

    func selectAll(_ ids: [String]) {
        selectedIds = Set(ids)
        if let first = ids.first {
            anchorId = first
        }
    }

    func clearSelection() {
        selectedIds.removeAll()
        anchorId = nil
    }

    // MARK: - Undo Stack

    private let maxUndoBatches = 20

    func pushUndoBatch(_ batch: UndoBatch) {
        undoStack.append(batch)
        if undoStack.count > maxUndoBatches {
            // Moving many pictures mustn't use up the Undo of an earlier deletion.
            let oldestMove = undoStack.dropLast().firstIndex { if case .canvas = $0 { true } else { false } }
            undoStack.remove(at: oldestMove ?? 0)
        }
    }

    func popUndoBatch() -> UndoBatch? {
        undoStack.popLast()
    }

    func pushRedoBatch(_ batch: UndoBatch) {
        redoStack.append(batch)
        if redoStack.count > maxUndoBatches {
            redoStack.removeFirst(redoStack.count - maxUndoBatches)
        }
    }

    func popRedoBatch() -> UndoBatch? {
        redoStack.popLast()
    }

    func clearRedoStack() {
        redoStack.removeAll()
    }

    func pushDeleteBatch(_ items: [DeletedItemInfo]) {
        pushUndoBatch(.deletion(items))
        clearRedoStack()
    }

    func pushSpaceChangeBatch(_ changes: [SpaceChangeInfo]) {
        pushUndoBatch(.spaceChange(changes))
        clearRedoStack()
    }

    func pushCanvasBatch(_ previous: CanvasPlacements, spaceId: String) {
        guard !previous.isEmpty else { return }
        pushUndoBatch(.canvas(spaceId: spaceId, placements: previous))
        clearRedoStack()
    }
}

struct DeletedItemInfo {
    let id: String
    let filename: String
    let mediaType: MediaType
    let width: Int
    let height: Int
    let duration: Double?
    let spaceIds: [String]
    var createdAt: Date = .now
    var sourceId: String? = nil
    var sourceURL: String? = nil
    var embeddedVideoMetadata: EmbeddedVideoMetadata? = nil

    // Snapshot of analysis data — stored as plain values, NOT a reference to
    // the SwiftData @Model object, which becomes invalid after deletion.
    let imageContext: String?
    let imageSummary: String?
    let patterns: [PatternTag]?
    let analyzedAt: Date?
    let analysisProvider: String?
    let analysisModel: String?

    static func snapshot(of item: MediaItem) -> DeletedItemInfo {
        let analysis = item.analysisResult
        var snapshot = DeletedItemInfo(
            id: item.id,
            filename: item.filename,
            mediaType: item.mediaType,
            width: item.width,
            height: item.height,
            duration: item.duration,
            spaceIds: item.orderedSpaceIDs,
            imageContext: analysis?.imageContext,
            imageSummary: analysis?.imageSummary,
            patterns: analysis?.patterns,
            analyzedAt: analysis?.analyzedAt,
            analysisProvider: analysis?.provider,
            analysisModel: analysis?.model
        )
        snapshot.createdAt = item.createdAt
        snapshot.sourceId = item.sourceId
        snapshot.sourceURL = item.sourceURL
        snapshot.embeddedVideoMetadata = item.embeddedVideoMetadata
        return snapshot
    }
}

struct SpaceChangeInfo {
    let itemId: String
    let previousSpaceIds: [String]
}

struct DeletedSpaceInfo {
    let id: String
    let name: String
    let order: Int
    let createdAt: Date
    let customPrompt: String?
    let useCustomPrompt: Bool
    let hideFromAllMedia: Bool
    let symbolName: String?
    let isSymbolManuallySelected: Bool
    let itemIds: [String]

    init(
        id: String,
        name: String,
        order: Int,
        createdAt: Date,
        customPrompt: String?,
        useCustomPrompt: Bool,
        hideFromAllMedia: Bool,
        symbolName: String? = nil,
        isSymbolManuallySelected: Bool = false,
        itemIds: [String]
    ) {
        self.id = id
        self.name = name
        self.order = order
        self.createdAt = createdAt
        self.customPrompt = customPrompt
        self.useCustomPrompt = useCustomPrompt
        self.hideFromAllMedia = hideFromAllMedia
        self.symbolName = symbolName
        self.isSymbolManuallySelected = isSymbolManuallySelected
        self.itemIds = itemIds
    }
}

enum UndoBatch {
    case deletion([DeletedItemInfo])
    case spaceChange([SpaceChangeInfo])
    case spaceDeletion(DeletedSpaceInfo)
    /// The places that items had on a Space's canvas.
    case canvas(spaceId: String, placements: CanvasPlacements)
}

struct ToastMessage: Identifiable {
    let id = UUID()
    let message: String
}
