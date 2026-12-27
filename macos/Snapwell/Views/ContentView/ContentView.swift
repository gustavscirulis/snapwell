import SwiftUI
import SwiftData
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(GridColumnPreferences.self) private var gridColumns
    @Environment(LibraryShufflePreferences.self) private var libraryShuffle
    @Environment(SearchIndexService.self) private var searchService
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MediaItem.createdAt, order: .reverse) private var allItems: [MediaItem]
    @Query(sort: \Space.order) private var spaces: [Space]
    @State private var appState = AppState()
    @State private var videoPreview = VideoPreviewManager()
    @State private var importService = ImportService()
    @State private var spaceIconCoordinator = SpaceIconSuggestionCoordinator()

    @State private var syncWatcher = SyncWatcher()
    @State private var bridgeSyncID = UUID()
    @State private var isDragTargeted = false
    @State private var pendingEditSpaceId: String?
    @State private var electronImportURL: URL?
    @State private var showImportPanel = false
    @State private var indexRebuildTask: Task<Void, Never>?
    @State private var apiKeyNudgeTask: Task<Void, Never>?
    /// Pre-computed search scores keyed by item ID. Empty = no active search.
    @State private var searchScores: [String: Double] = [:]
    @State private var searchScoresQuery = ""
    @State private var isSearchActive = false
    /// Incremented whenever the search result set is replaced, so the grid can reset its scroll
    /// offset instead of resolving a deep offset against a wholly new item list.
    @State private var searchGeneration = 0
    @State private var isSearchFieldPresented = false
    @State private var shareAnchorView: NSView?
    @State private var columnVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var canvasStore = SpaceCanvasStore.shared
    @State private var spaceFiller = SpaceFiller.shared
    @State private var spaceFillerObserverID = UUID()
    /// The Space whose description is being edited.
    @State private var describedSpace: Space?
    @State private var commentStore = ImageCommentStore.shared
    @State private var canvasToolbar = CanvasToolbarState()
    /// The Space whose canvas or grid was just switched on, so that its pictures glide there.
    @State private var canvasSwitchSpaceId: String?
    @State private var leavingCanvasSpaceId: String?
    private let duplicateCheck = DuplicateCheck.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if DEBUG
    @AppStorage("debugSimulateEmptyState") private var debugSimulateEmptyState = false
    #else
    private let debugSimulateEmptyState = false
    #endif

    private func itemsForSpace(_ spaceId: String?) -> [MediaItem] {
        var items = allItems

        if let spaceId {
            items = items.filter { $0.belongs(to: spaceId) }
        } else {
            items = items.filter { !$0.spaces.contains(where: { $0.hideFromAllMedia }) }
        }

        guard isSearchActive else { return libraryShuffle.ordered(items) }

        let query = appState.searchText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let scores = query == searchScoresQuery ? searchScores : [:]
        guard !scores.isEmpty else {
            // Search is active but no results yet — check for special keywords
            if query == "video" { return items.filter { $0.isVideo } }
            if query == "image" { return items.filter { !$0.isVideo } }
            return []
        }

        return items
            .filter { scores[$0.id] != nil }
            .sorted { a, b in
                let scoreA = scores[a.id] ?? 0
                let scoreB = scores[b.id] ?? 0
                return scoreA > scoreB
            }
    }

    private var activeFilteredItems: [MediaItem] {
        itemsForSpace(appState.activeSpaceId)
    }

    private var detailNavigationTitle: String {
        if let detailId = appState.detailItem,
           let item = allItems.first(where: { $0.id == detailId }),
           let summary = item.analysisResult?.imageSummary,
           !summary.isEmpty {
            return summary
        }
        if let spaceId = appState.activeSpaceId,
           let space = spaces.first(where: { $0.id == spaceId }) {
            return space.name
        }
        return "All media"
    }

    var body: some View {
        @Bindable var appState = appState
        // Computed once per pass — `activeFilteredItems` re-filters and re-sorts `allItems` on
        // every access, and body used it three times.
        let filteredItems = activeFilteredItems
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SpaceSidebarView(
                spaces: spaces,
                selection: $appState.sidebarSelection,
                pendingEditSpaceId: $pendingEditSpaceId,
                onCreateSpace: createSpace,
                onDeleteSpace: deleteSpace,
                onRenameSpace: renameSpace,
                onReorderSpaces: reorderSpaces,
                onChangeSpaceMembership: updateSpaceMembership,
                onToggleHideFromAllMedia: toggleHideFromAllMedia,
                onSetSpaceSymbol: setSpaceSymbol,
                onFillAutomatically: { describedSpace = $0 }
            )
        } detail: {
            ZStack {
                detailContent(items: filteredItems)
                    .onDrop(of: [.fileURL, .image], isTargeted: $isDragTargeted) { providers in
                        if appState.isDraggingFromApp { return false }
                        handleDrop(providers)
                        return true
                    }

                // Detail overlay — hero zoom from thumbnail
                if let detailId = appState.detailItem,
                   let sourceFrame = appState.detailSourceFrame {
                    let overlayItems = filteredItems.contains(where: { $0.id == detailId })
                        ? filteredItems : allItems
                    DetailItemView(
                        items: overlayItems,
                        orderingGeneration: libraryShuffle.generation,
                        startItemId: detailId,
                        sourceFrame: sourceFrame,
                        openingImage: appState.detailOpeningImage,
                        onClose: {
                            appState.detailItem = nil
                            appState.detailSourceFrame = nil
                            appState.detailOpeningImage = nil
                            appState.detailGridTarget = nil
                            appState.detailHidesSource = false
                        },
                        onCurrentItemChanged: { newId in
                            appState.detailGridTarget = nil
                            appState.detailItem = newId
                        },
                        onShare: { id, frame in
                            shareItems(Set([id]), sourceFrame: frame)
                        },
                        onRedoAnalysis: { id in
                            retryAnalysis(Set([id]))
                        },
                        onDelete: { id in
                            deleteItems(Set([id]))
                        },
                        onChangeSpaceMembership: { id, action in
                            updateSpaceMembership(itemIds: Set([id]), action: action)
                        },
                        spaces: spaces,
                        activeSpaceId: appState.activeSpaceId
                    )
                }

                // Floating video layer — grid hover previews only
                FloatingVideoLayer(onDelete: { ids in deleteItems(ids) })

                // Selection badge. On a canvas, one selected picture speaks for itself.
                if !appState.selectedIds.isEmpty && appState.detailItem == nil
                    && !(appState.selectedIds.count == 1 && appState.activeSpaceId.map(isShowingCanvas) == true) {
                    VStack {
                        Spacer()
                        SelectionBadge(count: appState.selectedIds.count)
                            .padding(.bottom, duplicateNotice == nil ? 24 : 100)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(SnapSpring.standard, value: appState.selectedIds.isEmpty)
                }

                // Toast notifications
                ToastOverlay(toasts: appState.toasts)
                    .padding(.bottom, duplicateNotice == nil ? 0 : 76)

                duplicateNoticeOverlay

                // Drag overlay — only for external drags (Finder, browser, etc.)
                if isDragTargeted && !appState.isDraggingFromApp {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.snapAccent, lineWidth: 3)
                        .background(Color.snapAccent.opacity(0.1))
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
            }
        }
        .frame(minWidth: 720, minHeight: 400)
        .coordinateSpace(name: DetailCoordinateSpace.splitViewRoot)
        .navigationTitle(detailNavigationTitle)
        .navigationSubtitle(appState.activeSpaceId.flatMap { spaceFiller.progress[$0]?.text } ?? "")
        .searchable(text: $appState.searchText, isPresented: $isSearchFieldPresented, placement: .toolbar, prompt: "Search...")
        .toolbar {
            if appState.detailItem != nil {
                ToolbarItem(placement: .navigation) {
                    Button {
                        // DetailItemView handles the close animation via its own triggerClose;
                        // post notification so it can animate properly.
                        NotificationCenter.default.post(name: .closeDetail, object: nil)
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
            }
            if let spaceId = appState.activeSpaceId, appState.detailItem == nil, !isSearchActive, !filteredItems.isEmpty {
                // Before the switch, so that it stays under the pointer when these appear.
                if canvasToolbar.isAvailable, canvasStore.showsCanvas(spaceId) {
                    if canvasToolbar.showsShowAll {
                        ToolbarItem(placement: .primaryAction) {
                            canvasButton("Show All", action: .showAll)
                                .help("Fit every picture in the window")
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        canvasButton("Tidy Up", action: .tidyUp)
                            .help("Line up the pictures in each group")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Picker("View", selection: showsCanvas(spaceId)) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(false)
                        Label("Canvas", systemImage: "rectangle.on.rectangle.angled").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .help("Show this Space as a grid or a canvas")
                }
            }
            if let detailId = appState.detailItem {
                if allItems.first(where: { $0.id == detailId })?.isVideo == false {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            if appState.comments.isPlacing {
                                appState.comments.dismiss()
                            } else {
                                appState.comments.startPlacing()
                            }
                        } label: {
                            Label("Add Comment", systemImage: "plus.bubble")
                        }
                        .help("Comment on a part of this image (C)")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        if let anchor = shareAnchorView {
                            shareItems(Set([detailId]), anchorView: anchor)
                        }
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .background(ShareAnchorView(nsView: $shareAnchorView))
                }
            }
        }
        .onChange(of: appState.activeSpaceId) {
            canvasSwitchSpaceId = nil
            leavingCanvasSpaceId = nil
        }
        .onChange(of: isSearchActive) { canvasSwitchSpaceId = nil }
        .onChange(of: appState.detailItem == nil) { _, isClosed in
            if isClosed { appState.comments.reset() }
        }
        .imageCommentSaveAlert(appState.comments)
        .onChange(of: isDragTargeted) { _, targeted in
            if !targeted {
                appState.isDraggingFromApp = false
            }
        }
        .fileImporter(
            isPresented: $showImportPanel,
            allowedContentTypes: SupportedMedia.importableContentTypes,
            allowsMultipleSelection: true,
            onCompletion: handleFileImport
        )
        .modifier(NotificationModifier(
            onImportFiles: { showImportPanel = true },
            onImportElectron: { handleElectronImport() },
            onImportFolder: { handleFolderImport() },
            onUndo: { undoLast() },
            onRedo: { redoLast() },
            onApiKeySaved: {
                Task {
                    await importService.analyzeUnanalyzedItems(from: Array(allItems), context: modelContext)
                }
            },
            onCreateNewSpace: { createSpace() },
            onFocusSearch: {
                isSearchFieldPresented = true
                // Search can already count as presented after the field loses focus, and then
                // setting it again does nothing, so focus the field directly too.
                DispatchQueue.main.async {
                    (NSApp.keyWindow ?? NSApp.mainWindow).map(Self.focusSearchField)
                }
            },
            onSelectAll: { appState.selectAll(filteredItems.map(\.id)) },
            onSwitchToSpace: { digit in
                if digit == 1 {
                    switchToSpace(nil)
                } else {
                    let idx = digit - 2
                    if idx < spaces.count {
                        switchToSpace(spaces[idx].id)
                    }
                }
            },
            onPasteImages: { handlePaste() },
            onShowAPIKeyToast: {
                appState.showToast("Choose an AI provider in Settings to enable analysis", duration: 5)
            }
        ))
        .sheet(isPresented: Binding(
            get: { electronImportURL != nil },
            set: { if !$0 { electronImportURL = nil } }
        )) {
            if let url = electronImportURL {
                ElectronImportView(isPresented: Binding(
                    get: { electronImportURL != nil },
                    set: { if !$0 { electronImportURL = nil } }
                ), initialLibraryURL: url)
                .presentationBackground(Color.snapCard)
            }
        }
        .sheet(item: $describedSpace) { SpaceFillSheet(space: $0) }
        .alert("Analysis Failed", isPresented: Binding(
            get: { importService.analysisAlertError != nil },
            set: { if !$0 { importService.analysisAlertError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importService.analysisAlertError ?? "")
        }
        .onChange(of: electronImportURL) { old, new in
            if old != nil && new == nil {
                syncWatcher.beginLocalChange()
                syncWatcher.endLocalChange()
            }
        }
        .onChange(of: appState.searchText) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                isSearchActive = false
                searchScores = [:]
                searchGeneration += 1
            } else {
                if appState.detailItem != nil {
                    appState.detailItem = nil
                    appState.detailSourceFrame = nil
                    appState.detailOpeningImage = nil
                    appState.detailGridTarget = nil
                    appState.detailHidesSource = false
                }
                refreshSearchScores(for: trimmed)
                isSearchActive = true
                searchGeneration += 1
            }
        }
        .updatesImageLooks(for: searchService)
        .onChange(of: searchService.generation) { _, _ in
            guard isSearchActive else { return }
            refreshSearchScores(for: appState.searchText)
        }
        .task {
            // Reset any isAnalyzing flags stuck from a previous crash/kill
            if let count = try? AnalysisRecovery.clearStaleFlags(in: modelContext), count > 0 {
                modelContext.saveOrLog()
                print("[Cleanup] Reset \(count) stuck isAnalyzing flags")
            }

            MediaStorageService.shared.emptyOldTrash()
            MigrationService.migrateIfNeeded(context: modelContext)
            await MigrationService.moveLocalLibraryToiCloud()
            canvasStore.saveUnsavedEdits()
            await refreshComments()
            await DataCleanupService.migrateVideoDimensions(context: modelContext)

            // Sync items that arrived via iCloud while app was closed
            await syncWatcher.initialSync(context: modelContext)
            guard !Task.isCancelled else { return }
            LibraryBridgeService.windowSyncs[bridgeSyncID] = { await syncWatcher.resyncFromDisk() }
            backfillSpaceIcons()
            DataCleanupService.cleanOrphanedRecords(context: modelContext)
            DataCleanupService.cleanOrphanedSidecars()
            searchService.buildIndex(items: allItems)
            searchService.buildEmbeddingsInBackground(items: allItems)

            // Wire SyncWatcher callback — analyze new items arriving via iCloud in real-time
            syncWatcher.onNewUnanalyzedItems = { ids in
                Task {
                    let descriptor = FetchDescriptor<MediaItem>()
                    guard let items = try? modelContext.fetch(descriptor) else { return }
                    await importService.analyzeUnanalyzedItems(
                        from: items.filter { ids.contains($0.id) }, context: modelContext)
                }
            }

            syncWatcher.startWatching(context: modelContext)
            ImportQueue.shared.start(context: modelContext)
            // Already running unless the library was unavailable at launch.
            PageCaptureInbox.shared.start(context: modelContext)

            // Auto-download evicted iCloud files if user has opted in
            if UserDefaults.standard.bool(forKey: "keepFilesLocal") {
                iCloudDownloadManager.shared.downloadAll()
            }

            spaceFiller.changeObservers[spaceFillerObserverID] = { isStarting in
                if isStarting { syncWatcher.beginLocalChange() } else { syncWatcher.endLocalChange() }
            }
            updateFilledSpaces()

            await importService.analyzeUnanalyzedItems(from: allItems, context: modelContext)
        }
        .task {
            // Re-sync when app regains focus (picks up iCloud changes from other devices).
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                KeySyncService.syncFromiCloud()
                await syncWatcher.resyncFromDisk()
                canvasStore.saveUnsavedEdits()
                await refreshComments()
                ImportQueue.shared.scan(context: modelContext)
                PageCaptureInbox.shared.start(context: modelContext)
                PageCaptureServer.shared.update()
                backfillSpaceIcons()
                updateFilledSpaces()
                // A long backlog must not hold up the next time the app is activated.
                Task { await importService.analyzeUnanalyzedItems(from: allItems, context: modelContext) }
            }
        }
        .task {
            // iCloud doesn't say when another device adds a comment.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if NSApp.isActive { await refreshComments() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            appState.comments.dismiss()
        }
        .onChange(of: appState.selectedIds) { _, selected in
            if !selected.isEmpty { endTextEditing() }
        }
        .onChange(of: [allItems.count, commentStore.revision]) { _, _ in
            indexRebuildTask?.cancel()
            indexRebuildTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                searchService.buildIndex(items: allItems)
                searchService.buildEmbeddingsInBackground(items: allItems)
                updateFilledSpaces()
            }
        }
        .task {
            for await notification in NotificationCenter.default.notifications(named: .searchIndexItemChanged) {
                guard let itemId = notification.userInfo?["itemId"] as? String,
                      let item = allItems.first(where: { $0.id == itemId }) else { continue }
                searchService.addToIndex(item: item)
            }
        }
        .onDisappear {
            LibraryBridgeService.windowSyncs[bridgeSyncID] = nil
            spaceFiller.changeObservers[spaceFillerObserverID] = nil
            appState.comments.reset()
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryBridgeChangedSpaces)) { notification in
            handleSpacesChangedByAIApp(notification.object as? [LibraryBridgeSpaceChange] ?? [])
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryBridgeDeletedSpace)) { notification in
            if let info = notification.object as? DeletedSpaceInfo { handleSpaceDeletedByAIApp(info) }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .willResetAllData) {
                handleResetAllData()
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(named: .deleteSelected) {
                deleteSelectedItems()
            }
        }
        .onDeleteCommand {
            deleteSelectedItems()
        }
        .onExitCommand {
            if appState.detailItem != nil {
                guard !appState.comments.dismiss() else { return }
                appState.detailItem = nil
                appState.detailSourceFrame = nil
                appState.detailOpeningImage = nil
                appState.detailGridTarget = nil
                appState.detailHidesSource = false
            } else if !appState.selectedIds.isEmpty {
                appState.clearSelection()
            }
        }
        #if SNAPWELL_AUTOMATION
        .safeAreaInset(edge: .bottom) {
            if AutomationEnvironment.argument("--snapwell-fixture") != nil {
                HStack {
                    Text("\(allItems.count)").accessibilityIdentifier("automation-count")
                    Text("\(allItems.filter { $0.analysisResult != nil }.count)").accessibilityIdentifier("automation-analyzed")
                    Button("Import fixture") {
                        handleFileImport(.success([AutomationEnvironment.rootURL.appendingPathComponent("incoming/sample.png")]))
                    }.accessibilityIdentifier("automation-import")
                    Button("Import video fixture") {
                        handleFileImport(.success([AutomationEnvironment.rootURL.appendingPathComponent("incoming/clip.mp4")]))
                    }.accessibilityIdentifier("automation-import-video")
                }.padding(6)
            }
        }
        #endif
        .environment(appState)
        .environment(videoPreview)
        .environment(importService)
    }

    // MARK: - Detail Content

    @ViewBuilder
    private func detailContent(items: [MediaItem]) -> some View {
        if allItems.isEmpty || debugSimulateEmptyState {
            EmptyStateView(isDragTargeted: isDragTargeted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty && isSearchActive {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No results found")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if items.isEmpty && appState.activeSpaceId != nil {
            EmptyStateView(
                mode: .spaceLevel, isDragTargeted: isDragTargeted,
                fillAutomatically: { describedSpace = spaces.first { $0.id == appState.activeSpaceId } },
                fillState: appState.activeSpaceId.flatMap { SpaceFillEmptyState($0, filler: spaceFiller) }
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let spaceId = appState.activeSpaceId, !isSearchActive,
                  canvasStore.showsCanvas(spaceId) || leavingCanvasSpaceId == spaceId {
            SpaceCanvasView(
                spaceId: spaceId,
                items: items,
                spaces: spaces,
                preferredColumnCount: gridColumns.preferredColumnCount,
                entersFromGrid: canvasSwitchSpaceId == spaceId,
                toolbar: canvasToolbar,
                isLeaving: leavingCanvasSpaceId == spaceId,
                onLeft: { if leavingCanvasSpaceId == spaceId { leavingCanvasSpaceId = nil } },
                onSelect: openDetail,
                onDelete: deleteItems,
                onChangeSpaceMembership: updateSpaceMembership,
                onRetryAnalysis: retryAnalysis,
                onShare: { ids, frame in shareItems(ids, sourceFrame: frame) }
            )
            .id(spaceId)
        } else {
            MasonryGridView(
                items: items,
                preferredColumnCount: gridColumns.preferredColumnCount,
                spaces: spaces,
                activeSpaceId: appState.activeSpaceId,
                onSelect: openDetail,
                onToggleSelect: { id in appState.toggleSelection(id) },
                onShiftSelect: { id in
                    appState.rangeSelect(
                        targetId: id,
                        orderedIds: items.map(\.id)
                    )
                },
                onDelete: deleteItems,
                onChangeSpaceMembership: updateSpaceMembership,
                onRetryAnalysis: retryAnalysis,
                onShare: { ids, frame in shareItems(ids, sourceFrame: frame) },
                onSetSelection: { ids in appState.selectedIds = ids },
                coordinateSpaceName: "gridContent",
                scrollResetToken: searchGeneration
            )
        }
    }

    private func openDetail(_ id: String, from frame: CGRect, image: NSImage?) {
        videoPreview.stopPreview()
        // A search that found a comment shows it.
        appState.comments.reset(
            openID: isSearchActive ? commentStore.match(on: id, query: appState.searchText)?.id : nil
        )
        appState.detailSourceFrame = frame
        appState.detailOpeningImage = image
        appState.detailGridTarget = DetailGridTarget(itemID: id, frame: frame)
        appState.detailHidesSource = true
        appState.detailItem = id
    }

    private func canvasButton(_ title: String, action: CanvasToolbarState.Action) -> some View {
        Button { canvasToolbar.requested = action } label: {
            // The toolbar leaves too little room beside a text label.
            Text(title).padding(.horizontal, 8)
        }
    }

    private func showsCanvas(_ spaceId: String) -> Binding<Bool> {
        Binding {
            canvasStore.showsCanvas(spaceId)
        } set: { shows in
            guard shows != canvasStore.showsCanvas(spaceId), leavingCanvasSpaceId == nil else { return }
            videoPreview.stopPreview()
            appState.clearSelection()
            canvasSwitchSpaceId = spaceId
            // The canvas stays until its pictures are back in the grid.
            leavingCanvasSpaceId = shows ? nil : spaceId
            canvasStore.setShowsCanvas(shows, for: spaceId)
        }
    }

    // MARK: - Space Navigation

    private func switchToSpace(_ newId: String?) {
        appState.sidebarSelection = newId.map { .space($0) } ?? .all
    }

    private func refreshSearchScores(for query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchScoresQuery = trimmed.lowercased()
        guard !trimmed.isEmpty, !["video", "image"].contains(trimmed.lowercased()) else {
            searchScores = [:]
            return
        }
        searchScores = searchService.scores(for: trimmed)
    }

    // MARK: - Actions

    private func handleFileImport(_ result: Result<[URL], Error>) {
        if case .success(let urls) = result {
            syncWatcher.beginLocalChange()
            Task {
                let result = await importService.importFiles(urls, into: modelContext, spaceId: appState.activeSpaceId)
                syncWatcher.endLocalChange()
                showImportResult(success: result.successCount, failed: result.failureCount)
                showAPIKeyNudgeIfNeeded(success: result.successCount)
            }
        }
    }

    private func handleElectronImport() {
        let service = ElectronImportService()
        if let detected = service.detectElectronLibrary() {
            electronImportURL = detected
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Select a folder with your media"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if service.validateLibraryFolder(url) {
            electronImportURL = url
        } else {
            importFolderContents(url)
        }
    }

    private func handleFolderImport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a folder to import media from"
        panel.prompt = "Import"

        guard panel.runModal() == .OK, let folderURL = panel.url else { return }
        importFolderContents(folderURL)
    }

    private func importFolderContents(_ folderURL: URL) {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var mediaURLs: [URL] = []
        for case let fileURL as URL in enumerator {
            if SupportedMedia.isSupported(fileURL.pathExtension) {
                mediaURLs.append(fileURL)
            }
        }

        guard !mediaURLs.isEmpty else { return }

        syncWatcher.beginLocalChange()
        Task {
            let result = await importService.importFiles(mediaURLs, into: modelContext, spaceId: appState.activeSpaceId)
            syncWatcher.endLocalChange()
            showImportResult(success: result.successCount, failed: result.failureCount)
            showAPIKeyNudgeIfNeeded(success: result.successCount)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        Task {
            var urls: [URL] = []
            var images: [(NSImage, Data?)] = []
            let storagePath = MediaStorageService.shared.mediaDir.path

            for provider in providers {
                // Try file URL first (local file drags from Finder)
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
                   let item = try? await provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                   let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil),
                   url.isFileURL {
                    // Skip internal drags (grid items already in our storage)
                    if url.path.hasPrefix(storagePath) { continue }
                    urls.append(url)
                }
                else if provider.hasItemConformingToTypeIdentifier(UTType.gif.identifier),
                        let data = await provider.loadGIFData(),
                        let image = NSImage(data: data) {
                    images.append((image, data))
                }
                // Fall back to image data (browser drags)
                else if provider.canLoadObject(ofClass: NSImage.self),
                        let image = try? await loadImageFromProvider(provider) {
                    images.append((image, nil))
                }
            }

            if !urls.isEmpty || !images.isEmpty {
                syncWatcher.beginLocalChange()
                let result = await importService.importFiles(urls, into: modelContext, spaceId: appState.activeSpaceId)
                var success = result.successCount
                var failed = result.failureCount
                for (image, gifData) in images {
                    if await importService.importImage(image, gifData: gifData, into: modelContext, spaceId: appState.activeSpaceId) {
                        success += 1
                    } else {
                        failed += 1
                    }
                }
                syncWatcher.endLocalChange()
                showImportResult(success: success, failed: failed)
                showAPIKeyNudgeIfNeeded(success: success)
            }
        }
    }

    private func loadImageFromProvider(_ provider: NSItemProvider) async throws -> NSImage {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadObject(ofClass: NSImage.self) { object, error in
                if let image = object as? NSImage {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? NSError(domain: "Snapwell", code: -1))
                }
            }
        }
    }

    private func handlePaste() {
        let pasteboard = NSPasteboard.general
        var unsupportedFileCount = 0

        // Try file URLs first (e.g. copied files from Finder)
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let validURLs = urls.filter { SupportedMedia.isSupported($0.pathExtension) }
            unsupportedFileCount = urls.count - validURLs.count
            if !validURLs.isEmpty {
                let skippedCount = unsupportedFileCount
                syncWatcher.beginLocalChange()
                Task {
                    let result = await importService.importFiles(validURLs, into: modelContext, spaceId: appState.activeSpaceId)
                    syncWatcher.endLocalChange()
                    showImportResult(success: result.successCount, failed: result.failureCount + skippedCount)
                    showAPIKeyNudgeIfNeeded(success: result.successCount)
                }
                return
            }
        }

        // Fall back to image data (e.g. copied from browser, Preview, screenshot)
        let gifType = NSPasteboard.PasteboardType(UTType.gif.identifier)
        let items = pasteboard.pasteboardItems ?? []
        let images: [(NSImage, Data?)]
        if items.contains(where: { $0.types.contains(gifType) }) {
            images = items.compactMap { item in
                if let data = item.data(forType: gifType), data.isGIF, let image = NSImage(data: data) {
                    return (image, data)
                }
                for type in item.types where NSImage.imageTypes.contains(type.rawValue) {
                    if let data = item.data(forType: type), let image = NSImage(data: data) {
                        return (image, nil)
                    }
                }
                return nil
            }
        } else {
            images = (pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage] ?? []).map { ($0, nil) }
        }
        if !images.isEmpty {
            syncWatcher.beginLocalChange()
            Task {
                var success = 0
                for (image, gifData) in images {
                    if await importService.importImage(image, gifData: gifData, into: modelContext, spaceId: appState.activeSpaceId) {
                        success += 1
                    }
                }
                syncWatcher.endLocalChange()
                showImportResult(success: success, failed: images.count - success)
                showAPIKeyNudgeIfNeeded(success: success)
            }
            return
        }

        // Fall back to text URL (e.g. copied URL from browser address bar)
        if let strings = pasteboard.readObjects(forClasses: [NSString.self]) as? [String] {
            let urls = strings.compactMap { str -> URL? in
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: trimmed),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https" else { return nil }
                return url
            }
            if !urls.isEmpty {
                syncWatcher.beginLocalChange()
                Task {
                    let hasTwitterURL = urls.contains(where: { TwitterVideoService.isTwitterURL($0) })
                    appState.showToast(hasTwitterURL ? "Downloading from X..." : "Downloading\(urls.count == 1 ? "" : " \(urls.count) items")...")
                    var successCount = 0
                    for url in urls {
                        do {
                            if TwitterVideoService.isTwitterURL(url) {
                                try await importService.importFromTwitterURL(url, into: modelContext, spaceId: appState.activeSpaceId)
                            } else {
                                try await importService.importFromURL(url, into: modelContext, spaceId: appState.activeSpaceId)
                            }
                            successCount += 1
                        } catch {
                            print("[Paste] Failed to import URL \(url): \(error)")
                            if TwitterVideoService.isTwitterURL(url) {
                                appState.showToast(error.localizedDescription)
                            }
                        }
                    }
                    syncWatcher.endLocalChange()
                    if successCount > 0 {
                        showImportResult(success: successCount, failed: urls.count - successCount)
                        showAPIKeyNudgeIfNeeded(success: successCount)
                    } else if !hasTwitterURL {
                        appState.showToast("URL doesn't point to a supported image or video")
                    }
                }
            }
        }
        if unsupportedFileCount > 0 {
            showImportResult(success: 0, failed: unsupportedFileCount)
        }
    }

    private func showImportResult(success: Int, failed: Int) {
        guard success > 0 || failed > 0 else { return }
        apiKeyNudgeTask?.cancel()
        let message: String
        if failed == 0 {
            message = "Imported \(success) item\(success == 1 ? "" : "s")"
        } else if success == 0 {
            message = "Couldn't import \(failed) item\(failed == 1 ? "" : "s")"
        } else {
            message = "Imported \(success); \(failed) failed"
        }
        appState.showToast(message, duration: failed > 0 ? 5 : 3)
    }

    private func showAPIKeyNudgeIfNeeded(success: Int) {
        guard !AutomationEnvironment.isEnabled else { return }
        guard success > 0, !AIProvider.hasAnyAIConfiguration else { return }
        apiKeyNudgeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5.2))
            guard !Task.isCancelled, !AIProvider.hasAnyAIConfiguration else { return }
            let count = UserDefaults.standard.integer(forKey: "apiKeyToastCount")
            guard count < 3 else { return }
            UserDefaults.standard.set(count + 1, forKey: "apiKeyToastCount")
            appState.showToast("Choose an AI provider in Settings to enable analysis", duration: 5)
        }
    }

    // MARK: - Duplicates

    /// Waits while full screen is open.
    private var duplicateNotice: (matches: [DuplicateCheck.Match], existing: MediaItem)? {
        guard appState.detailItem == nil, !duplicateCheck.matches.isEmpty else { return nil }
        let matches = duplicateCheck.current(in: Set(allItems.map(\.id)))
        guard let first = matches.first, let existing = allItems.first(where: { $0.id == first.existingID }) else { return nil }
        return (matches, existing)
    }

    private var duplicateNoticeOverlay: some View {
        let notice = duplicateNotice
        // Animates only the notice, because Show also opens full screen.
        return ZStack {
            if let notice {
                VStack {
                    Spacer()
                    DuplicateNotice(
                        matches: notice.matches, existing: notice.existing,
                        thumbnails: MediaStorageService.shared.thumbnailDir,
                        onShow: { frame, picture in showExisting(notice.existing, from: frame, picture: picture) },
                        onRemoveNew: { removeNewDuplicates(notice.matches) },
                        onDismiss: { duplicateCheck.dismiss(notice.matches) }
                    )
                    .padding(.bottom, 20)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(SnapSpring.standard(reduced: reduceMotion), value: notice?.matches)
    }

    private func showExisting(_ item: MediaItem, from frame: CGRect, picture: CGImage?) {
        openDetail(item.id, from: frame, image: picture.map { NSImage(cgImage: $0, size: .zero) })
        // It opens from the notice, so the grid keeps showing its cell.
        appState.detailGridTarget = nil
        appState.detailHidesSource = false
    }

    /// Moves only the ones that were just added to the trash.
    private func removeNewDuplicates(_ matches: [DuplicateCheck.Match]) {
        do {
            try DuplicateRemoval.checkComments(on: matches.map(\.newID), in: commentStore)
        } catch {
            appState.showToast(error.localizedDescription, duration: 5)
            return
        }
        duplicateCheck.dismiss(matches)
        deleteItems(
            Set(matches.map(\.newID)), keeping: DuplicateCheck.kept(for: matches))
    }

    private func takeOver(from item: MediaItem, by existingID: String) throws -> DuplicateRemoval.Takeover {
        let storage = MediaStorageService.shared
        let existing = allItems.first { $0.id == existingID }
        let previous = existing?.orderedSpaceIDs ?? []
        let takeover = try DuplicateRemoval.takeOver(
            from: item, by: existing, comments: commentStore, context: modelContext, rootURL: storage.baseURL,
            isUsingiCloud: storage.isUsingiCloud)
        spaceFiller.membershipEdited(existingID, from: previous, to: existing?.orderedSpaceIDs ?? [])
        return takeover
    }

    private func undo(_ takeover: DuplicateRemoval.Takeover) {
        let storage = MediaStorageService.shared
        let existing = allItems.first { $0.id == takeover.existingID }
        let previous = existing?.orderedSpaceIDs ?? []
        do {
            try DuplicateRemoval.undo(
                takeover, on: existing, comments: commentStore, context: modelContext, rootURL: storage.baseURL,
                isUsingiCloud: storage.isUsingiCloud)
        } catch {
            appState.showToast(error.localizedDescription, duration: 5)
        }
        // Spaces are put back even when the comments couldn't be.
        spaceFiller.membershipEdited(takeover.existingID, from: previous, to: existing?.orderedSpaceIDs ?? [])
    }

    /// - Parameter existing: For duplicates, the item that stays in the library for each deleted one.
    private func deleteItems(_ ids: Set<String>, keeping existing: [String: String]) {
        let items = allItems.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }

        appState.clearSelection()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let anim = reduceMotion ? DeleteAnim.reducedMotionFade : DeleteAnim.shrinkFade

        withAnimation(anim) {
            for id in ids { appState.deletingItemStages[id] = 1 }
        }

        let delay = reduceMotion ? DeleteAnim.reducedMotionDelay : DeleteAnim.commitDelay
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            commitDeletion(ids, keeping: existing)
        }
    }

    private func deleteItems(_ ids: Set<String>) { deleteItems(ids, keeping: [:]) }

    private func commitDeletion(_ ids: Set<String>, keeping existing: [String: String]) {
        guard ids.contains(where: { appState.deletingItemStages[$0] != nil }) else { return }

        let items = allItems.filter { ids.contains($0.id) }

        syncWatcher.beginLocalChange()
        var trashed: [DeletedItemInfo] = []
        var refused = 0
        for item in items {
            do {
                trashed.append(try trash(item, keeping: existing[item.id]))
            } catch let error as DuplicateRemoval.Failure {
                refused += 1
                appState.showToast(error.localizedDescription, duration: 5)
            } catch {
                print("[Delete] Failed to trash \(item.id): \(error)")
            }
        }
        withAnimation(SnapSpring.standard) {
            modelContext.saveOrLog()
        }
        syncWatcher.endLocalChange()
        if !trashed.isEmpty {
            endTextEditing()
            appState.pushDeleteBatch(trashed)
        }
        let trashedCount = trashed.count

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            for id in ids { appState.deletingItemStages.removeValue(forKey: id) }
        }

        if trashedCount > 0 {
            appState.showToast("Moved \(trashedCount) item\(trashedCount == 1 ? "" : "s") to trash")
        }
        let failedCount = items.count - trashedCount - refused
        if failedCount > 0 {
            appState.showToast("Couldn't move \(failedCount) item\(failedCount == 1 ? "" : "s") to trash")
        }
    }

    /// Moves the files to the trash and takes the item out of the store. When it throws, nothing has changed.
    private func trash(_ item: MediaItem, keeping existingID: String?) throws -> DeletedItemInfo {
        let takeover = try existingID.map { try takeOver(from: item, by: $0) }
        do {
            try MediaStorageService.shared.moveToTrash(filename: item.filename, id: item.id)
        } catch {
            if let takeover { undo(takeover) }
            throw error
        }
        ImportService.cancelAnalysis(of: item.id)
        var info = DeletedItemInfo.snapshot(of: item)
        info.takeover = takeover
        MetadataSidecarService.shared.discardPendingEdit(id: item.id)
        modelContext.delete(item)
        return info
    }

    /// Clicking the grid leaves the search field focused, and it would then receive the
    /// Delete and Undo that are meant for the items.
    private func endTextEditing() {
        guard let window = NSApp.keyWindow, window.firstResponder is NSText else { return }
        window.makeFirstResponder(nil)
    }

    private func deleteSelectedItems() {
        guard !appState.selectedIds.isEmpty else { return }
        deleteItems(appState.selectedIds)
    }

    private func refreshComments() async {
        await commentStore.refresh()
        appState.comments.retryUnsaved()
    }

    private func undoLast() {
        guard let batch = appState.popUndoBatch() else { return }
        switch batch {
        case .deletion(let items):
            let restored = restoreDeletedItems(items)
            if !restored.isEmpty { appState.pushRedoBatch(.deletion(restored)) }
            let failed = items.filter { info in !restored.contains(where: { $0.id == info.id }) }
            if !failed.isEmpty { appState.pushUndoBatch(.deletion(failed)) }
        case .spaceChange(let changes):
            let reverseSnapshot = changes.compactMap { change -> SpaceChangeInfo? in
                guard let item = allItems.first(where: { $0.id == change.itemId }) else { return nil }
                return SpaceChangeInfo(itemId: item.id, previousSpaceIds: item.orderedSpaceIDs)
            }
            appState.pushRedoBatch(.spaceChange(reverseSnapshot))
            applySpaceChange(changes, toast: "Undid space change")
        case .spaceDeletion(let info):
            appState.pushRedoBatch(.spaceDeletion(info))
            restoreDeletedSpace(info)
        case .canvas(let spaceId, let placements):
            let replaced = restoreCanvas(placements, spaceId: spaceId)
            appState.pushRedoBatch(.canvas(spaceId: spaceId, placements: replaced))
            if !isShowingCanvas(spaceId) { appState.showToast("Undid canvas change") }
        case .comment(let change):
            if let inverse = applyCommentChange(change) {
                appState.pushRedoBatch(.comment(inverse))
                if appState.detailItem != change.itemId { appState.showToast("Undid comment change") }
            } else {
                appState.pushUndoBatch(batch)
            }
        }
    }

    /// Returns the change that takes it back, or nil when it couldn't be saved.
    private func applyCommentChange(_ change: ImageCommentChange) -> ImageCommentChange? {
        appState.comments.dismiss()
        guard let inverse = try? commentStore.apply(change) else {
            appState.comments.saveFailed = true
            return nil
        }
        return inverse
    }

    private func isShowingCanvas(_ spaceId: String) -> Bool {
        appState.activeSpaceId == spaceId && !isSearchActive && canvasStore.showsCanvas(spaceId)
    }

    private func restoreCanvas(_ placements: CanvasPlacements, spaceId: String) -> CanvasPlacements {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return withAnimation(CanvasMotion.rearrange(reduced: reduceMotion)) {
            canvasStore.apply(placements, to: spaceId)
        }
    }

    private func redoLast() {
        guard let batch = appState.popRedoBatch() else { return }
        switch batch {
        case .deletion(let infos):
            redoDeletion(infos)
        case .spaceChange(let changes):
            let reverseSnapshot = changes.compactMap { change -> SpaceChangeInfo? in
                guard let item = allItems.first(where: { $0.id == change.itemId }) else { return nil }
                return SpaceChangeInfo(itemId: item.id, previousSpaceIds: item.orderedSpaceIDs)
            }
            appState.pushUndoBatch(.spaceChange(reverseSnapshot))
            applySpaceChange(changes, toast: "Redid space change")
        case .spaceDeletion(let info):
            reDeleteSpace(info)
        case .canvas(let spaceId, let placements):
            let replaced = restoreCanvas(placements, spaceId: spaceId)
            appState.pushUndoBatch(.canvas(spaceId: spaceId, placements: replaced))
            if !isShowingCanvas(spaceId) { appState.showToast("Redid canvas change") }
        case .comment(let change):
            if let inverse = applyCommentChange(change) {
                appState.pushUndoBatch(.comment(inverse))
                if appState.detailItem != change.itemId { appState.showToast("Redid comment change") }
            } else {
                appState.pushRedoBatch(batch)
            }
        }
    }

    private func restoreDeletedItems(_ batch: [DeletedItemInfo]) -> [DeletedItemInfo] {
        syncWatcher.beginLocalChange()
        var restored: [DeletedItemInfo] = []
        for info in batch {
            do {
                try MediaStorageService.shared.restoreFromTrash(filename: info.filename, id: info.id)
            } catch {
                print("[Undo] Failed to restore \(info.id): \(error)")
                continue
            }

            let item = MediaItem(
                id: info.id,
                mediaType: info.mediaType,
                filename: info.filename,
                width: info.width,
                height: info.height,
                createdAt: info.createdAt,
                duration: info.duration
            )
            item.sourceId = info.sourceId
            item.sourceURL = info.sourceURL
            item.embeddedVideoMetadata = info.embeddedVideoMetadata
            if let ctx = info.imageContext, let summary = info.imageSummary,
               let patterns = info.patterns, let provider = info.analysisProvider,
               let model = info.analysisModel {
                item.analysisResult = AnalysisResult(
                    imageContext: ctx,
                    imageSummary: summary,
                    patterns: patterns,
                    moments: info.moments,
                    analyzedAt: info.analyzedAt ?? .now,
                    provider: provider,
                    model: model
                )
            }

            if !info.spaceIds.isEmpty {
                let idSet = Set(info.spaceIds)
                item.setMembership(spaces.filter { idSet.contains($0.id) })
            }

            modelContext.insert(item)
            let sidecar = MediaStorageService.shared.metadataDir.appendingPathComponent("\(info.id).json")
            if ICloudFile.entryURL(for: sidecar) == nil {
                MetadataSidecarService.shared.writeSidecar(for: item)
            } else if !info.spaceIds.isEmpty {
                // The restored file is newer than the snapshot, except for edits that never reached it.
                MetadataSidecarService.shared.writeSpaceMembership(for: item, previous: [])
            }
            if let takeover = info.takeover { undo(takeover) }
            restored.append(info)
        }
        modelContext.saveOrLog()
        syncWatcher.endLocalChange()
        if !restored.isEmpty {
            appState.showToast("Restored \(restored.count) item\(restored.count == 1 ? "" : "s")")
        }
        if restored.count < batch.count {
            appState.showToast("Couldn't restore \(batch.count - restored.count) item\(batch.count - restored.count == 1 ? "" : "s")")
        }
        return restored
    }

    private func redoDeletion(_ infos: [DeletedItemInfo]) {
        let items = infos.compactMap { info in allItems.first(where: { $0.id == info.id }) }
        guard !items.isEmpty else { return }

        syncWatcher.beginLocalChange()
        var trashed: [DeletedItemInfo] = []
        for item in items {
            do {
                let existingID = infos.first { $0.id == item.id }?.takeover?.existingID
                trashed.append(try trash(item, keeping: existingID))
            } catch {
                print("[Redo] Failed to trash \(item.id): \(error)")
            }
        }
        modelContext.saveOrLog()
        syncWatcher.endLocalChange()
        if !trashed.isEmpty {
            appState.pushUndoBatch(.deletion(trashed))
            appState.showToast("Moved \(trashed.count) item\(trashed.count == 1 ? "" : "s") to trash")
        }
        let failed = infos.filter { info in !trashed.contains(where: { $0.id == info.id }) }
        if !failed.isEmpty {
            appState.pushRedoBatch(.deletion(failed))
            appState.showToast("Couldn't move \(failed.count) item\(failed.count == 1 ? "" : "s") to trash")
        }
    }

    private func applySpaceChange(_ changes: [SpaceChangeInfo], toast: String) {
        syncWatcher.beginLocalChange()
        for change in changes {
            guard let item = allItems.first(where: { $0.id == change.itemId }) else { continue }
            let targetSpaces = spaces.filter { change.previousSpaceIds.contains($0.id) }
            let previous = item.orderedSpaceIDs
            item.setMembership(targetSpaces)
            MetadataSidecarService.shared.writeSpaceMembership(for: item, previous: previous)
            spaceFiller.membershipEdited(item.id, from: previous, to: item.orderedSpaceIDs)
        }
        modelContext.saveOrLog()
        syncWatcher.endLocalChange()
        let count = changes.count
        appState.showToast("\(toast) for \(count) item\(count == 1 ? "" : "s")")
    }

    private func restoreDeletedSpace(_ info: DeletedSpaceInfo) {
        syncWatcher.beginLocalChange()
        let space = Space(id: info.id, name: info.name, order: info.order, createdAt: info.createdAt)
        space.customPrompt = info.customPrompt
        space.useCustomPrompt = info.useCustomPrompt
        space.hideFromAllMedia = info.hideFromAllMedia
        space.symbolName = info.symbolName
        space.isSymbolManuallySelected = info.isSymbolManuallySelected
        modelContext.insert(space)

        let memberItems = allItems.filter { info.itemIds.contains($0.id) }
        for item in memberItems {
            let previous = item.orderedSpaceIDs
            item.addSpace(space)
            MetadataSidecarService.shared.writeSpaceMembership(for: item, previous: previous)
        }
        modelContext.saveOrLog()
        MetadataSidecarService.shared.upsertSpace(space)
        syncWatcher.endLocalChange()
        appState.showToast("Restored space \"\(info.name)\"")
    }

    private func reDeleteSpace(_ info: DeletedSpaceInfo) {
        guard let space = spaces.first(where: { $0.id == info.id }) else { return }
        spaceIconCoordinator.cancel(spaceID: info.id)

        let freshSnapshot = DeletedSpaceInfo(space)
        appState.pushUndoBatch(.spaceDeletion(freshSnapshot))

        if appState.activeSpaceId == space.id {
            appState.sidebarSelection = .all
        }

        syncWatcher.beginLocalChange()
        removeSpace(space)
        syncWatcher.endLocalChange()
        appState.showToast("Deleted space \"\(info.name)\"")
    }

    private func createSpace() {
        syncWatcher.beginLocalChange()
        let space = Space(name: "New Space", order: (spaces.map(\.order).max() ?? -1) + 1)
        modelContext.insert(space)
        modelContext.saveOrLog()
        MetadataSidecarService.shared.upsertSpace(space)
        syncWatcher.endLocalChange()
        switchToSpace(space.id)
        withAnimation { columnVisibility = .all }
        pendingEditSpaceId = space.id
    }

    private func deleteSpace(_ id: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        spaceIconCoordinator.cancel(spaceID: id)

        let snapshot = DeletedSpaceInfo(space)
        appState.pushUndoBatch(.spaceDeletion(snapshot))
        appState.clearRedoStack()

        if appState.activeSpaceId == id {
            appState.sidebarSelection = .all
        }

        syncWatcher.beginLocalChange()
        removeSpace(space)
        syncWatcher.endLocalChange()
    }

    private func removeSpace(_ space: Space) {
        MetadataSidecarService.shared.removeSpace(space, from: modelContext) { modelContext.saveOrLog() }
    }

    private func toggleHideFromAllMedia(_ id: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        syncWatcher.beginLocalChange()
        space.hideFromAllMedia.toggle()
        modelContext.saveOrLog()
        MetadataSidecarService.shared.upsertSpace(space, fields: [.visibility])
        syncWatcher.endLocalChange()
    }

    private func renameSpace(_ id: String, _ newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let space = spaces.first(where: { $0.id == id }) else { return }
        let titleChanged = space.name != trimmed
        syncWatcher.beginLocalChange()
        space.name = trimmed
        modelContext.saveOrLog()
        MetadataSidecarService.shared.upsertSpace(space, fields: [.name])
        syncWatcher.endLocalChange()
        if titleChanged, !space.isSymbolManuallySelected {
            requestSpaceIcon(for: space)
        }
    }

    private func setSpaceSymbol(_ id: String, _ symbolName: String) {
        guard SpaceIconSuggestionCoordinator.isAvailable(symbolName),
              let space = spaces.first(where: { $0.id == id }) else { return }
        spaceIconCoordinator.cancel(spaceID: id)
        persistSpaceSymbol(symbolName, isManual: true, for: space)
    }

    /// Only after the first sync, because before it the store can be out of date.
    private func updateFilledSpaces() {
        guard spaceFiller.changeObservers[spaceFillerObserverID] != nil else { return }
        spaceFiller.update(.current(context: modelContext))
    }

    private func backfillSpaceIcons() {
        let descriptor = FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)])
        let missing = ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.symbolName == nil }
        guard !missing.isEmpty else { return }
        requestSpaceIcons(for: missing)
    }

    private func requestSpaceIcon(for space: Space) {
        requestSpaceIcons(for: [space])
    }

    private func requestSpaceIcons(for requestedSpaces: [Space]) {
        let candidates = requestedSpaces.map { SpaceIconCandidate(id: $0.id, title: $0.name) }
        spaceIconCoordinator.suggest(candidates) { candidate, symbolName in
            let candidateID = candidate.id
            let descriptor = FetchDescriptor<Space>(predicate: #Predicate { $0.id == candidateID })
            guard let current = try? modelContext.fetch(descriptor).first,
                  current.name == candidate.title,
                  !current.isSymbolManuallySelected else { return }
            persistSpaceSymbol(symbolName, isManual: false, for: current)
        }
    }

    private func persistSpaceSymbol(_ symbolName: String?, isManual: Bool, for space: Space) {
        syncWatcher.beginLocalChange()
        space.symbolName = symbolName
        space.isSymbolManuallySelected = isManual
        modelContext.saveOrLog()
        MetadataSidecarService.shared.upsertSpace(space, fields: [.symbol])
        syncWatcher.endLocalChange()
    }

    private func reorderSpaces(from fromIndex: Int, to toIndex: Int) {
        guard fromIndex != toIndex,
              fromIndex >= 0, fromIndex < spaces.count,
              toIndex >= 0, toIndex < spaces.count else { return }

        syncWatcher.beginLocalChange()
        var ordered = spaces.sorted(by: { $0.order < $1.order })
        let moved = ordered.remove(at: fromIndex)
        ordered.insert(moved, at: toIndex)

        for (i, space) in ordered.enumerated() {
            space.order = i
        }
        modelContext.saveOrLog()
        MetadataSidecarService.shared.writeSpaces(ordered, fields: [.order])
        syncWatcher.endLocalChange()
    }

    private func updateSpaceMembership(itemIds: Set<String>, action: SpaceMembershipAction) {
        let itemsToUpdate = allItems.filter { itemIds.contains($0.id) }
        guard !itemsToUpdate.isEmpty else { return }
        var reanalyzeItems: [MediaItem] = []

        let snapshot = itemsToUpdate.map { SpaceChangeInfo(itemId: $0.id, previousSpaceIds: $0.orderedSpaceIDs) }
        appState.pushSpaceChangeBatch(snapshot)

        syncWatcher.beginLocalChange()
        for item in itemsToUpdate {
            switch action {
            case .toggle(let spaceId):
                guard let space = spaces.first(where: { $0.id == spaceId }) else { continue }
                let added = item.toggleSpace(space)
                if added, space.useCustomPrompt, space.customPrompt != nil {
                    reanalyzeItems.append(item)
                }
            case .add(let spaceId):
                guard let space = spaces.first(where: { $0.id == spaceId }) else { continue }
                let added = item.addSpace(space)
                if added, space.useCustomPrompt, space.customPrompt != nil {
                    reanalyzeItems.append(item)
                }
            case .remove(let spaceId):
                _ = item.removeSpace(id: spaceId)
            case .clearAll:
                _ = item.clearSpaces()
            }
        }
        modelContext.saveOrLog()

        for (item, previous) in zip(itemsToUpdate, snapshot) {
            MetadataSidecarService.shared.writeSpaceMembership(for: item, previous: previous.previousSpaceIds)
            spaceFiller.membershipEdited(item.id, from: previous.previousSpaceIds, to: item.orderedSpaceIDs)
        }
        syncWatcher.endLocalChange()

        for item in reanalyzeItems {
            Task {
                await importService.analyzeItem(
                    item, context: modelContext,
                    downloadIfNeeded: MediaStorageService.shared.keepsOriginalsDownloaded,
                    repeatIfBusy: true
                )
            }
        }
    }

    /// The Space is already gone. Add Undo and leave it if it was open.
    private func handleSpaceDeletedByAIApp(_ info: DeletedSpaceInfo) {
        syncWatcher.beginLocalChange()
        syncWatcher.endLocalChange()
        spaceIconCoordinator.cancel(spaceID: info.id)
        // Every window receives Undo, so only one may hold this deletion or it is restored twice.
        if LibraryBridgeService.windowSyncs.keys.first == bridgeSyncID {
            appState.pushUndoBatch(.spaceDeletion(info))
            appState.clearRedoStack()
        }
        if appState.activeSpaceId == info.id {
            appState.sidebarSelection = .all
        }
        appState.showToast("Deleted space \"\(info.name)\"")
    }

    /// The change is already saved. Match what the same edit in this window does: Undo,
    /// icons for new Spaces, and new analysis for Spaces with custom guidance.
    private func handleSpacesChangedByAIApp(_ changes: [LibraryBridgeSpaceChange]) {
        syncWatcher.beginLocalChange()
        syncWatcher.endLocalChange()
        guard !changes.isEmpty else {
            backfillSpaceIcons()
            return
        }
        appState.pushSpaceChangeBatch(changes.map {
            SpaceChangeInfo(itemId: $0.itemId, previousSpaceIds: $0.previousSpaceIds)
        })
        for change in changes {
            guard let item = allItems.first(where: { $0.id == change.itemId }) else { continue }
            spaceFiller.membershipEdited(item.id, from: change.previousSpaceIds, to: item.orderedSpaceIDs)
        }
        let guided = Set(spaces.filter { $0.useCustomPrompt && $0.customPrompt != nil }.map(\.id))
        let ids = Set(changes.filter { $0.addedSpaceId.map(guided.contains) ?? false }.map(\.itemId))
        let items = allItems.filter { ids.contains($0.id) }
        guard !items.isEmpty else { return }
        Task {
            for item in items {
                let success = await importService.analyzeItem(
                    item, context: modelContext,
                    downloadIfNeeded: MediaStorageService.shared.keepsOriginalsDownloaded,
                    repeatIfBusy: true
                )
                if !success { break }
            }
        }
    }

    private func handleResetAllData() {
        appState.detailItem = nil
        appState.detailSourceFrame = nil
        appState.detailOpeningImage = nil
        appState.detailGridTarget = nil
        appState.detailHidesSource = false
        appState.clearSelection()
        appState.sidebarSelection = .all
    }

    private func retryAnalysis(_ ids: Set<String>) {
        let items = allItems.filter { ids.contains($0.id) }
        Task {
            await importService.retryFailedItems(
                items,
                continuingWith: Array(allItems),
                context: modelContext
            )
        }
    }

    private func shareItems(_ ids: Set<String>, sourceFrame: CGRect) {
        let window = NSApp.keyWindow
        Task {
            let tempURLs = await prepareShareURLs(for: ids)
            guard !tempURLs.isEmpty, NSApp.keyWindow === window else { return }
            showPicker(items: tempURLs, sourceFrame: sourceFrame)
        }
    }

    private func shareItems(_ ids: Set<String>, anchorView: NSView) {
        Task {
            let tempURLs = await prepareShareURLs(for: ids)
            guard !tempURLs.isEmpty, anchorView.window?.isKeyWindow == true else { return }
            let picker = NSSharingServicePicker(items: tempURLs)
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        }
    }

    private func prepareShareURLs(for ids: Set<String>) async -> [URL] {
        let filenames = allItems.filter { ids.contains($0.id) }.map(\.filename)
        let storage = MediaStorageService.shared
        if storage.isUsingiCloud, !storage.keepsOriginalsDownloaded,
           filenames.contains(where: { storage.mediaDownloadState(filename: $0) == .downloading }) {
            appState.showToast("Open online-only items in fullscreen before sharing")
            return []
        }
        let urls = await withTaskGroup(of: (Int, URL?).self) { group in
            for (index, filename) in filenames.enumerated() {
                group.addTask { (index, await storage.localMediaURL(filename: filename)) }
            }
            var results = [URL?](repeating: nil, count: filenames.count)
            for await (index, url) in group {
                results[index] = url
            }
            return results.compactMap { $0 }
        }
        guard !urls.isEmpty else { return [] }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("SnapwellShare")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return urls.compactMap { url -> URL? in
            let dest = tempDir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            do {
                try FileManager.default.copyItem(at: url, to: dest)
                return dest
            } catch {
                return nil
            }
        }
    }

    private func showPicker(items: [URL], sourceFrame: CGRect) {
        let picker = NSSharingServicePicker(items: items)
        if let window = NSApp.keyWindow,
           let contentView = window.contentView {
            let rect = contentView.convert(sourceFrame, from: nil)
            picker.show(relativeTo: rect, of: contentView, preferredEdge: .minY)
        }
    }

    /// The field is in the toolbar, which AppKit keeps outside the window's content view.
    private static func focusSearchField(in window: NSWindow) {
        if let item = window.toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first {
            // Expands the field first if a narrow window collapsed it to a button.
            item.beginSearchInteraction()
            window.makeFirstResponder(item.searchField)
        } else if let root = window.contentView?.superview, let field = firstSearchField(in: root) {
            window.makeFirstResponder(field)
        }
    }

    private static func firstSearchField(in view: NSView) -> NSSearchField? {
        if let sf = view as? NSSearchField { return sf }
        for sub in view.subviews {
            if let found = firstSearchField(in: sub) { return found }
        }
        return nil
    }
}


// MARK: - Share Anchor

/// Invisible NSViewRepresentable that captures the underlying NSView so we can
/// anchor an NSSharingServicePicker to the exact toolbar button position.
private struct ShareAnchorView: NSViewRepresentable {
    @Binding var nsView: NSView?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { self.nsView = view }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Notification Modifier
// Extracted to reduce body complexity and avoid Swift type-checker timeouts.

private struct NotificationModifier: ViewModifier {
    let onImportFiles: () -> Void
    let onImportElectron: () -> Void
    let onImportFolder: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onApiKeySaved: () -> Void
    let onCreateNewSpace: () -> Void
    let onFocusSearch: () -> Void
    let onSelectAll: () -> Void
    let onSwitchToSpace: (Int) -> Void
    let onPasteImages: () -> Void
    let onShowAPIKeyToast: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .importFiles)) { _ in
                onImportFiles()
            }
            .onReceive(NotificationCenter.default.publisher(for: .importElectronLibrary)) { _ in
                onImportElectron()
            }
            .onReceive(NotificationCenter.default.publisher(for: .importFolder)) { _ in
                onImportFolder()
            }
            .onReceive(NotificationCenter.default.publisher(for: .undo)) { _ in
                onUndo()
            }
            .onReceive(NotificationCenter.default.publisher(for: .redo)) { _ in
                onRedo()
            }
            .onReceive(NotificationCenter.default.publisher(for: .apiKeySaved)) { _ in
                onApiKeySaved()
            }
            .onReceive(NotificationCenter.default.publisher(for: .createNewSpace)) { _ in
                onCreateNewSpace()
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
                onFocusSearch()
            }
            .onReceive(NotificationCenter.default.publisher(for: .selectAll)) { _ in
                onSelectAll()
            }
            .onReceive(NotificationCenter.default.publisher(for: .switchToSpaceByIndex)) { notification in
                guard let digit = notification.userInfo?["digit"] as? Int else { return }
                onSwitchToSpace(digit)
            }
            .onReceive(NotificationCenter.default.publisher(for: .pasteImages)) { _ in
                onPasteImages()
            }
            .onReceive(NotificationCenter.default.publisher(for: .showAPIKeyToast)) { _ in
                onShowAPIKeyToast()
            }
    }
}
