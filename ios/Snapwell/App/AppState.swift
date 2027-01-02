import SwiftUI

enum AppTab: Hashable {
    case all
    case spaces
    case search
}

enum DetailHost: Equatable {
    case all
    case search
    case space(String)
}

struct DetailGridTarget: Equatable {
    let itemID: String
    let host: DetailHost
    let frame: CGRect

    static func visible(itemID: String, host: DetailHost, frame: CGRect, viewport: CGRect) -> Self? {
        guard frame.width > 0, frame.height > 0, !viewport.isEmpty else { return nil }
        let intersection = frame.intersection(viewport)
        guard !intersection.isNull,
              intersection.width * intersection.height >= frame.width * frame.height * 0.5 else {
            return nil
        }
        return Self(itemID: itemID, host: host, frame: frame)
    }
}

struct UndoableDeletion: Equatable {
    struct Item: Equatable {
        let id: String
        let filename: String
        /// What the one the library already had took over, when this was a duplicate of it.
        var takeover: DuplicateRemoval.Takeover?
    }

    let items: [Item]
}

/// The layouts of a Space's canvas before and after recent changes.
struct CanvasHistory {
    private(set) var undoSteps: [CanvasPlacements] = []
    private(set) var redoSteps: [CanvasPlacements] = []

    mutating func add(_ replaced: CanvasPlacements) {
        guard !replaced.isEmpty else { return }
        undoSteps = (undoSteps + [replaced]).suffix(20)
        redoSteps = []
    }

    /// `apply` puts positions back and returns the ones they replace.
    mutating func undo(_ apply: (CanvasPlacements) -> CanvasPlacements) {
        if let last = undoSteps.popLast() { redoSteps.append(apply(last)) }
    }

    mutating func redo(_ apply: (CanvasPlacements) -> CanvasPlacements) {
        if let last = redoSteps.popLast() { undoSteps.append(apply(last)) }
    }
}

@Observable
@MainActor
final class AppState {
    /// Whether the grid below an open item shows similar colors instead of related items.
    var showsSimilarColors = false
    let gridColumns: GridColumnPreferences
    let libraryShuffle: LibraryShufflePreferences
    /// The comments shown in the full-screen viewer.
    let comments: ImageCommentSession

    init(
        gridColumns: GridColumnPreferences? = nil, libraryShuffle: LibraryShufflePreferences? = nil,
        commentStore: ImageCommentStore? = nil
    ) {
        comments = ImageCommentSession(store: commentStore ?? .shared)
        self.gridColumns = gridColumns ?? GridColumnPreferences(device: .current)
        self.libraryShuffle = libraryShuffle ?? LibraryShufflePreferences()
    }

    var selectedTab: AppTab = .all
    var isLibraryUnavailable = false
    var detailHost: DetailHost?
    var selectedIndex: Int?
    var selectedItemId: String?
    var sourceRect: CGRect = .zero
    var thumbnailImage: UIImage?
    var detailGridTarget: DetailGridTarget?
    var detailGridViewport: CGRect = .zero
    var showOverlay = false
    var pendingSearchActivation = false
    var pendingSearchPattern: String?
    var pendingGlobalSearch = false
    var activeSpaceId: String? = nil
    /// The selected picture on the open canvas.
    var canvasSelection: String?
    var canvasHistory: [String: CanvasHistory] = [:]
    var searchSpaceId: String? = nil
    var searchText = ""

    func momentQuery(for host: DetailHost?) -> String {
        if host == .search { return searchText }
        if #available(iOS 26, *) { return "" }
        return host == .all ? searchText : ""
    }

    var searchScores: [String: Double] = [:]
    var searchScoresQuery = ""
    var showPhotosPicker = false
    var showFilesPicker = false
    var isImporting = false
    var importStage = ""
    var importCompletedCount = 0
    var importTotalCount = 0
    var importMessage: String?
    /// The last deleted item, while Undo is on screen.
    var undoableDeletion: UndoableDeletion?
    var itemToDelete: MediaItem?
    var shareItem: URL?
    var activeNudge: Nudge?
    var isShowingWhatsNew = false
    var showAISettings = false
    /// Restoring from the screen that says the library is missing. Settings has its own sheet.
    var isRestoringBackup = false
    var opensAISettingsAfterNudge = false

    func dismissAPIKeyNudgeIfConfigured(isConfigured: Bool) {
        guard isConfigured, activeNudge == .apiKey else { return }
        activeNudge = nil
    }

    /// The search that `host` shows results of. Before iOS 26, search is part of the All tab.
    func searchQuery(for host: DetailHost?, usesSearchTab: Bool) -> String {
        host == (usesSearchTab ? DetailHost.search : .all) ? searchText : ""
    }

    func queuePatternSearch(_ pattern: String) {
        pendingSearchPattern = pattern
        pendingSearchActivation = true
        pendingGlobalSearch = true
    }

    func applyPendingSearchIfNeeded(prefersDedicatedSearchTab: Bool) {
        guard pendingSearchActivation else {
            pendingGlobalSearch = false
            return
        }

        if let pendingSearchPattern {
            searchText = pendingSearchPattern
        }

        selectedTab = prefersDedicatedSearchTab ? .search : .all
        pendingSearchPattern = nil
        pendingSearchActivation = false
    }
}
