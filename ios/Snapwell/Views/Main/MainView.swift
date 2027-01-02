import SwiftUI
import SwiftData

struct MainView: View {
    @EnvironmentObject var fileSystem: FileSystemManager
    @EnvironmentObject var keySyncService: KeySyncService
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ICloudDownloadPreferences.keepThumbnailsKey) private var keepThumbnailsLocal = true
    @AppStorage(ICloudDownloadPreferences.keepFilesKey) private var keepFilesLocal = false
    @Query(sort: \MediaItem.createdAt, order: .reverse) private var allItems: [MediaItem]
    @Query(sort: \Space.order) private var spaces: [Space]
    @State private var appState = AppState()
    @State private var isLoading = true
    @State private var deleteError: String?
    @State private var restoreError: String?
    @State private var shareError: String?
    @State private var hasAttemptedRescan = false
    @State private var missingMediaAttempts = 0
    @State private var rescannedMissingMedia = Set<String>()
    @State private var syncService = SyncService()
    @State private var searchService = SearchIndexService()
    @State private var analysisCoordinator = AnalysisCoordinator()
    @State private var contentLoadID = UUID()
    @State private var indexedRoot: URL?
    @State private var indexedSyncRevision: Int?
    @State private var indexRebuildTask: Task<Void, Never>?
    @State private var showNewSpaceAlert = false
    @State private var newSpaceName = ""
    @State private var showRenameSpaceAlert = false
    @State private var renameSpaceName = ""
    @State private var renameSpaceId: String?
    @State private var nudgeMetrics = NudgeSheetMetrics()
    @State private var savingCanvases: Task<Void, Never>?
    @State private var commentStore = ImageCommentStore.shared
    private let nudges = NudgeStore()
    private let duplicateCheck = DuplicateCheck.shared

    // MARK: - Filtering

    private var searchBaseItems: [MediaItem] {
        if let spaceId = appState.searchSpaceId {
            return allItems.filter { $0.belongs(to: spaceId) }
        }
        return allItems.filter { !$0.spaces.contains(where: { $0.hideFromAllMedia }) }
    }

    private var searchResultItems: [MediaItem] {
        let scores = appState.searchScores
        let query = appState.searchText.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let base = searchBaseItems

        guard !query.isEmpty else { return [] }

        if query == "video" { return base.filter { $0.isVideo } }
        if query == "image" { return base.filter { !$0.isVideo } }

        guard query == appState.searchScoresQuery, !scores.isEmpty else { return [] }

        return base
            .filter { scores[$0.id] != nil }
            .sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
    }

    private var searchContentItems: [MediaItem] {
        let query = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return searchBaseItems }
        return searchResultItems
    }

    private var libraryContentItems: [MediaItem] {
        let base = allItems.filter { !$0.spaces.contains(where: { $0.hideFromAllMedia }) }
        if #available(iOS 26, *) {
            return appState.libraryShuffle.ordered(base)
        }
        let query = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Before iOS 26, search is embedded in the All tab.
        guard query.isEmpty else { return searchResultItems }
        return appState.libraryShuffle.ordered(base)
    }

    private var detailOverlayItems: [MediaItem] {
        guard let host = appState.detailHost else { return [] }

        switch host {
        case .all:
            return libraryContentItems
        case .search:
            return searchContentItems
        case .space(let spaceId):
            return appState.libraryShuffle.ordered(allItems.filter { $0.belongs(to: spaceId) })
        }
    }

    /// A similar item opened from full screen can be outside the Space or search it was opened from.
    private func detailItems(including id: String?) -> [MediaItem] {
        let items = detailOverlayItems
        guard appState.showOverlay, let id, !items.contains(where: { $0.id == id }) else { return items }
        return appState.libraryShuffle.ordered(allItems)
    }

    private var detailOverlayTitle: String {
        guard let host = appState.detailHost else { return "Snapwell" }

        switch host {
        case .all:
            return "All media"
        case .search:
            return "Snapwell"
        case .space(let spaceId):
            return spaces.first(where: { $0.id == spaceId })?.name ?? "Space"
        }
    }

    // MARK: - Body

    var body: some View {
        presentationContent
        // Its button would cover part of the screen in interface tests.
        #if DEBUG && !SNAPWELL_AUTOMATION
        .overlay {
            DebugDialOverlay(
                metrics: $nudgeMetrics,
                onShowNudge: { appState.activeNudge = $0 },
                onResetNudges: {
                    nudges.resetAll()
                    WhatsNewStore().showAgain()
                }
            )
        }
        #endif
    }

    @ViewBuilder
    private var presentationContent: some View {
        @Bindable var appState = appState

        observedContent
        .sheet(isPresented: $appState.showPhotosPicker) {
            PhotosPickerWrapper(onItemsPicked: handlePickedMedia, onPreparing: updatePickerProgress)
        }
        .sheet(isPresented: $appState.showFilesPicker) {
            DocumentPickerWrapper(onItemsPicked: handlePickedMedia, onPreparing: updatePickerProgress)
        }
        .sheet(isPresented: $appState.isRestoringBackup) {
            RestoreBackupView(controller: .shared)
        }
        .sheet(isPresented: $appState.showAISettings) {
            AISettingsView()
                .environment(appState)
                .presentationDetents([.large])
        }
        .sheet(isPresented: Binding(
            get: { appState.shareItem != nil },
            set: { if !$0 { appState.shareItem = nil } }
        )) {
            if let url = appState.shareItem {
                ActivityView(activityItems: [url])
                    .presentationDetents([.medium, .large])
            }
        }
        .sheet(isPresented: $appState.isShowingWhatsNew) { WhatsNewView() }
        .sheet(item: $appState.activeNudge, onDismiss: handleNudgeDismissed) { nudge in
            NudgeSheetView(
                nudge: nudge,
                metrics: nudgeMetrics,
                onOpenAISettings: {
                    appState.opensAISettingsAfterNudge = true
                }
            )
        }
        .alert("Delete this item?", isPresented: Binding(
            get: { appState.itemToDelete != nil },
            set: { if !$0 { appState.itemToDelete = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let item = appState.itemToDelete {
                    _ = handleItemDeleted(item)
                    appState.itemToDelete = nil
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("New Space", isPresented: $showNewSpaceAlert) {
            TextField("Space name", text: $newSpaceName)
            Button("Create") {
                let name = newSpaceName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                commitNewSpace(name: name)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename Space", isPresented: $showRenameSpaceAlert) {
            TextField("Space name", text: $renameSpaceName)
            Button("Rename") {
                let name = renameSpaceName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, let id = renameSpaceId else { return }
                renameSpace(id, name)
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(analysisCoordinator.analysisAlert?.title ?? "Couldn’t analyze media", isPresented: Binding(
            get: { analysisCoordinator.analysisAlert != nil },
            set: { if !$0 { analysisCoordinator.analysisAlert = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(analysisCoordinator.analysisAlert?.message ?? "")
        }
        .alert("Couldn't delete item", isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteError ?? "The media file could not be moved to Trash.")
        }
        .alert("Couldn’t restore item", isPresented: Binding(
            get: { restoreError != nil },
            set: { if !$0 { restoreError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(restoreError ?? "")
        }
        .alert("Couldn’t share item", isPresented: Binding(
            get: { shareError != nil },
            set: { if !$0 { shareError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareError ?? "")
        }
    }

    private var observedContent: some View {
        libraryContent
        .imageCommentSaveAlert(appState.comments)
        .task {
            searchService.commentTexts = { ImageCommentStore.shared.comments(on: $0).map(\.text) }
            await loadContent()
        }
        .onChange(of: appState.searchText) { _, newValue in
            refreshSearchScores(for: newValue)
        }
        .updatesImageLooks(for: searchService)
        .onChange(of: searchService.generation) { _, _ in
            refreshSearchScores(for: appState.searchText)
        }
        .onChange(of: [allItems.count, commentStore.revision]) { _, _ in
            indexRebuildTask?.cancel()
            indexRebuildTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                searchService.buildIndex(items: allItems)
                searchService.buildEmbeddingsInBackground(items: allItems)
            }
        }
        .onChange(of: keySyncService.isConfigured) { _, isConfigured in
            appState.dismissAPIKeyNudgeIfConfigured(isConfigured: isConfigured)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                savingCanvases?.cancel()
                Task { await loadContent() }
            } else if newPhase == .background {
                appState.comments.dismiss()
                finishSavingCanvases()
            }
        }
        .onChange(of: fileSystem.rootURL) { _, _ in
            Task { await loadContent() }
        }
        .onChange(of: fileSystem.migrationCount) { _, _ in
            Task { await loadContent() }
        }
        .onChange(of: LibraryBackupController.shared.restoreCount) { _, _ in
            Task { await loadContent() }
        }
        .onChange(of: keepThumbnailsLocal) { _, _ in
            Task { await loadContent() }
        }
        .onChange(of: keepFilesLocal) { _, _ in
            Task { await loadContent() }
        }
        .onChange(of: appState.selectedTab) { _, newTab in
            if newTab == .search {
                if appState.pendingGlobalSearch {
                    appState.searchSpaceId = nil
                    appState.pendingGlobalSearch = false
                } else {
                    appState.searchSpaceId = appState.activeSpaceId
                }
            } else {
                appState.searchSpaceId = nil
            }
        }
    }

    private var libraryContent: some View {
        Group {
            if appState.isLibraryUnavailable {
                ZStack {
                    Color.snapBackground.ignoresSafeArea()
                    ErrorStateView(
                        title: "Snapwell can’t access your library",
                        message: "Check that your Snapwell folder is available in Files, then try again.",
                        retry: loadContent,
                        restore: { appState.isRestoringBackup = true }
                    )
                }
            } else {
                mainContent
            }
        }
        #if SNAPWELL_AUTOMATION
        .safeAreaInset(edge: .top) { automationControls }
        #endif
    }

    @ViewBuilder
    private var mainContent: some View {
        @Bindable var appState = appState

        GeometryReader { geo in
            let gridWidth = geo.size.width - 24
            // Keep the detail toolbar clearance in the same global space as grid cells.
            let screenTop = geo.frame(in: .global).minY - geo.safeAreaInsets.top
            let detailTopGlobalY = screenTop + DetailChrome.reservedTopInset(safeAreaTop: geo.safeAreaInsets.top)
            // Computed once per pass. Each access filters `allItems` (faulting every item's
            // `spaces` relationship) and re-sorts, and body reached it four times.
            let searchItems = searchContentItems
            let overlayItems = detailItems(including: appState.selectedItemId)

            ZStack {
                tabContent(gridWidth: gridWidth, searchItems: searchItems)
                    .allowsHitTesting(!appState.showOverlay)
                    .environment(appState)

                if appState.showOverlay, appState.selectedIndex != nil, !overlayItems.isEmpty {
                    MediaDetailModal(
                        items: overlayItems,
                        orderingGeneration: appState.libraryShuffle.generation,
                        title: detailOverlayTitle,
                        showOverlay: $appState.showOverlay,
                        selectedItemId: $appState.selectedItemId,
                        selectedIndex: $appState.selectedIndex,
                        sourceRect: appState.sourceRect,
                        topReservedGlobalY: detailTopGlobalY,
                        thumbnailImage: $appState.thumbnailImage,
                        detailGridTarget: $appState.detailGridTarget,
                        comments: appState.comments,
                        onSearchPattern: handleSearchPattern,
                        onRetryAnalysis: handleRetryAnalysis,
                        onDelete: handleItemDeleted,
                        onOverlayClosed: handleOverlayClosed
                    )
                    .environment(appState)
                    .environment(searchService)
                    .environment(appState.gridColumns)
                    .zIndex(1)
                }
            }
            .onChange(of: appState.showOverlay && overlayItems.isEmpty) { _, isEmpty in
                // The whole library was deleted elsewhere. An overlay without items would keep blocking the grid.
                guard isEmpty else { return }
                appState.showOverlay = false
                appState.selectedIndex = nil
                appState.selectedItemId = nil
                appState.thumbnailImage = nil
                handleOverlayClosed()
            }
        }
        .overlay(alignment: .bottom) {
            if appState.isImporting {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("\(appState.importStage) \(appState.importCompletedCount)/\(appState.importTotalCount)")
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 70)
                .accessibilityLabel("\(appState.importStage) \(appState.importCompletedCount) of \(appState.importTotalCount)")
            } else if let deletion = appState.undoableDeletion {
                HStack(spacing: 16) {
                    Text("Deleted")
                    Button("Undo") { undoDeletion(deletion) }
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityIdentifier("undo-delete")
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 70)
                .transition(.opacity)
            } else if let notice = duplicateNotice, let thumbnails = fileSystem.thumbnailsDir {
                VStack(spacing: 8) {
                    if let message = appState.importMessage { importToast(message) }
                    DuplicateNotice(
                        matches: notice.matches, existing: notice.existing, thumbnails: thumbnails,
                        onShow: { frame, picture in showExisting(notice.existing, from: frame, picture: picture) },
                        onRemoveNew: { removeNewDuplicates(notice.matches) },
                        onDismiss: { withAnimation(SnapSpring.resolvedStandard) { duplicateCheck.dismiss(notice.matches) } }
                    )
                }
                .padding(.bottom, 70)
                .transition(.opacity)
            } else if let message = appState.importMessage {
                importToast(message)
                    .padding(.bottom, 70)
            }
        }
    }

    private func importToast(_ message: String) -> some View {
        Text(message)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
    }

    #if SNAPWELL_AUTOMATION
    @ViewBuilder
    private var automationControls: some View {
        if AutomationEnvironment.argument("--snapwell-fixture") != nil {
            HStack {
                Text("\(allItems.count)").accessibilityIdentifier("automation-count")
                Text("\(allItems.filter { $0.analysisResult != nil }.count)").accessibilityIdentifier("automation-analyzed")
                if AutomationEnvironment.argument("--snapwell-test-library-recovery") != nil {
                    Button("Move library folder") {
                        let root = AutomationEnvironment.rootURL
                        let metadata = root.appendingPathComponent("metadata")
                        let backup = root.appendingPathComponent("metadata.unavailable")
                        let restoring = appState.isLibraryUnavailable
                        do {
                            try FileManager.default.moveItem(
                                at: restoring ? backup : metadata,
                                to: restoring ? metadata : backup
                            )
                        } catch {
                            assertionFailure("Could not move fixture library folder: \(error)")
                        }
                    }.accessibilityIdentifier("automation-move-library")
                }
                Button("Import fixture") {
                    Task {
                        let root = AutomationEnvironment.rootURL
                        if let image = UIImage(contentsOfFile: root.appendingPathComponent("incoming/sample.png").path) {
                            let result = await ImageImportService.importImages([image], to: root)
                            await loadContent()
                            checkForDuplicates(result.importedIDs, rootURL: root)
                        }
                    }
                }.accessibilityIdentifier("automation-import")
                Button("Import video fixture") {
                    Task {
                        let root = AutomationEnvironment.rootURL
                        _ = await ImageImportService.importItems([.video(root.appendingPathComponent("incoming/clip.mp4"))], to: root)
                        await loadContent()
                    }
                }.accessibilityIdentifier("automation-import-video")
            }.padding(6)
        }
    }
    #endif

    // MARK: - Tab Content

    @ViewBuilder
    private func tabContent(gridWidth: CGFloat, searchItems: [MediaItem]) -> some View {
        if #available(iOS 26, *) {
            TabView(selection: $appState.selectedTab) {
                Tab("All", systemImage: "square.grid.2x2", value: AppTab.all) {
                    allItemsContent(gridWidth: gridWidth, items: libraryContentItems)
                }
                Tab("Spaces", systemImage: "folder", value: AppTab.spaces) {
                    spacesContent(gridWidth: gridWidth)
                }
                Tab(value: AppTab.search, role: .search) {
                    searchContent(gridWidth: gridWidth, items: searchItems)
                }
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewSearchActivation(.searchTabSelection)
        } else {
            TabView(selection: $appState.selectedTab) {
                allItemsContent(gridWidth: gridWidth, items: libraryContentItems)
                    .tabItem { Label("All", systemImage: "square.grid.2x2") }
                    .tag(AppTab.all)
                spacesContent(gridWidth: gridWidth)
                    .tabItem { Label("Spaces", systemImage: "folder") }
                    .tag(AppTab.spaces)
            }
        }
    }

    @ViewBuilder
    private func allItemsContent(gridWidth: CGFloat, items: [MediaItem]) -> some View {
        @Bindable var appState = appState

        AllItemsTab(
            items: items,
            spaces: spaces,
            gridWidth: gridWidth,
            isLoading: isLoading,
            selectedItemId: appState.selectedItemId,
            showOverlay: appState.showOverlay,
            searchText: $appState.searchText,
            onItemSelected: { item, rect, thumbnail in
                handleItemSelected(item, rect, thumbnail, host: .all)
            },
            onRetryAnalysis: handleRetryAnalysis,
            onShareItem: handleShareItem,
            onDeleteItem: { item in appState.itemToDelete = item },
            onAssignToSpace: handleAssignToSpace,
            onLoadContent: loadContent,
            onShowAISettings: { appState.showAISettings = true },
            addImagesMenu: addImagesMenu
        )
    }

    @ViewBuilder
    private func spacesContent(gridWidth: CGFloat) -> some View {
        @Bindable var appState = appState

        SpacesTab(
            spaces: spaces,
            allItems: appState.libraryShuffle.ordered(allItems),
            selectedItemId: appState.selectedItemId,
            showOverlay: appState.showOverlay,
            setActiveSpaceId: { appState.activeSpaceId = $0 },
            onItemSelected: handleItemSelected,
            onRetryAnalysis: handleRetryAnalysis,
            onShareItem: handleShareItem,
            onDeleteItem: { item in appState.itemToDelete = item },
            onAssignToSpace: handleAssignToSpace,
            onLoadContent: loadContent,
            onCreateSpace: createSpace,
            onRenameSpace: beginRenameSpace,
            onDeleteSpace: deleteSpace,
            onToggleHideFromAllMedia: toggleHideFromAllMedia,
            addImagesMenu: addImagesMenu
        )
    }

    @ViewBuilder
    private func searchContent(gridWidth: CGFloat, items: [MediaItem]) -> some View {
        @Bindable var appState = appState
        let scopedSpaceName = appState.searchSpaceId.flatMap { id in spaces.first { $0.id == id }?.name }

        NavigationStack {
            ZStack {
                Color.snapBackground
                    .ignoresSafeArea()

                if items.isEmpty && !appState.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    SearchEmptyStateView()
                } else if items.isEmpty {
                    EmptyStateView()
                } else {
                    ScrollView {
                        MasonryGrid(
                            items: items,
                            spaces: spaces,
                            availableWidth: gridWidth,
                            detailHost: .search,
                            selectedItemId: appState.showOverlay ? appState.selectedItemId : nil,
                            onItemSelected: { item, rect, thumbnail in
                                handleItemSelected(item, rect, thumbnail, host: .search)
                            },
                            onRetryAnalysis: handleRetryAnalysis,
                            onShareItem: handleShareItem,
                            onDeleteItem: { item in appState.itemToDelete = item },
                            onAssignToSpace: handleAssignToSpace
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 70)
                    }
                    .modifier(DetailGridViewportReporter(host: .search))
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle(scopedSpaceName ?? "Snapwell")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $appState.searchText,
                prompt: "Search..."
            )
        }
    }

    // MARK: - Add Images Menu

    private var addImagesMenu: some View {
        Menu {
            Button {
                appState.showPhotosPicker = true
            } label: {
                Label("Choose from Photos", systemImage: "photo.on.rectangle")
            }
            Button {
                appState.showFilesPicker = true
            } label: {
                Label("Choose from Files", systemImage: "folder")
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .disabled(appState.isImporting || fileSystem.rootURL == nil)
    }

    // MARK: - Item Selection

    private func handleItemSelected(_ item: MediaItem, _ rect: CGRect, _ thumb: UIImage?, host: DetailHost) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // The keyboard of a search would cover the image and its comments.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        appState.detailHost = host
        // A search that found a comment shows it.
        let query = appState.searchQuery(for: host, usesSearchTab: supportsDedicatedSearchTab)
        appState.comments.reset(openID: commentStore.match(on: item.id, query: query)?.id)
        let visibleItems = detailOverlayItems
        appState.selectedIndex = visibleItems.firstIndex(where: { $0.id == item.id }) ?? 0
        appState.selectedItemId = item.id
        appState.sourceRect = rect
        appState.thumbnailImage = thumb
        appState.detailGridTarget = DetailGridTarget(itemID: item.id, host: host, frame: rect)
        appState.detailGridViewport = .zero
        appState.showOverlay = true
    }

    private func handleOverlayClosed() {
        appState.comments.reset()
        appState.detailHost = nil
        appState.detailGridTarget = nil
        appState.detailGridViewport = .zero
        appState.applyPendingSearchIfNeeded(prefersDedicatedSearchTab: supportsDedicatedSearchTab)
    }

    private func handleSearchPattern(_ pattern: String) {
        appState.queuePatternSearch(pattern)
    }

    private var supportsDedicatedSearchTab: Bool {
        if #available(iOS 26, *) {
            return true
        }
        return false
    }

    private func refreshSearchScores(for query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.searchScoresQuery = trimmed.lowercased()
        guard !trimmed.isEmpty, !["video", "image"].contains(trimmed.lowercased()) else {
            appState.searchScores = [:]
            return
        }
        appState.searchScores = searchService.scores(for: trimmed)
    }

    // MARK: - Space Creation

    private func createSpace() {
        newSpaceName = ""
        showNewSpaceAlert = true
    }

    private func commitNewSpace(name: String) {
        let space = Space(name: name, order: (spaces.map(\.order).max() ?? -1) + 1)
        modelContext.insert(space)
        modelContext.saveOrLog()

        saveSpace(space)

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func saveSpace(_ space: Space, fields: Set<SidecarWriteService.SpaceField>? = nil) {
        guard let rootURL = fileSystem.rootURL else { return }
        SidecarWriteService.upsertSpace(space, fields: fields, rootURL: rootURL)
        retryPendingSpaceEdits(rootURL: rootURL)
    }

    /// The first Spaces list in iCloud waits a while, and no sync may be due after that.
    private func retryPendingSpaceEdits(rootURL: URL) {
        guard SidecarWriteService.hasPendingSpaceEdits(rootURL: rootURL) else { return }
        Task {
            try? await Task.sleep(for: .seconds(SidecarWriteService.unlistedSpacesGracePeriod + 1))
            SidecarWriteService.flushPending(rootURL: rootURL)
        }
    }

    /// A Space's first canvas also waits for iCloud. Uses the time iOS gives a closed app, and what
    /// can't be saved in it is saved when the app is next opened.
    private func finishSavingCanvases() {
        let store = SpaceCanvasStore.shared
        savingCanvases?.cancel()
        guard store.hasUnsavedChanges else { return }
        var task = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Save canvas") { end() }
        savingCanvases = Task { @MainActor in
            while store.hasUnsavedChanges, task != .invalid, !Task.isCancelled {
                store.saveUnsavedEdits()
                guard store.hasUnsavedChanges else { break }
                try? await Task.sleep(for: .seconds(3))
            }
            end()
        }
    }

    private func beginRenameSpace(_ id: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        renameSpaceName = space.name
        renameSpaceId = id
        showRenameSpaceAlert = true
    }

    private func toggleHideFromAllMedia(_ id: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        space.hideFromAllMedia.toggle()
        modelContext.saveOrLog()

        saveSpace(space, fields: [.visibility])

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func renameSpace(_ id: String, _ newName: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }
        space.name = newName
        modelContext.saveOrLog()

        saveSpace(space, fields: [.name])

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func deleteSpace(_ id: String) {
        guard let space = spaces.first(where: { $0.id == id }) else { return }

        if appState.activeSpaceId == id {
            appState.activeSpaceId = nil
        }

        let changes = space.items.map { (item: $0, previous: $0.orderedSpaceIDs) }
        for change in changes { change.item.removeSpace(id: id) }
        modelContext.delete(space)
        modelContext.saveOrLog()

        if let rootURL = fileSystem.rootURL {
            SidecarWriteService.deleteSpace(id: id, from: modelContext, rootURL: rootURL)
            retryPendingSpaceEdits(rootURL: rootURL)
            for change in changes {
                SidecarWriteService.writeSpaceMembership(for: change.item, previous: change.previous, rootURL: rootURL)
            }
        }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Space Assignment

    private func handleAssignToSpace(itemId: String, spaceId: String?) {
        guard let item = allItems.first(where: { $0.id == itemId }) else { return }
        var shouldReanalyze = false
        let previousSpaceIDs = item.orderedSpaceIDs

        if let spaceId {
            guard let space = spaces.first(where: { $0.id == spaceId }) else { return }
            let added = item.toggleSpace(space)
            shouldReanalyze = added && space.useCustomPrompt && space.customPrompt != nil
        } else {
            guard item.clearSpaces() else { return }
        }

        modelContext.saveOrLog()

        if let rootURL = fileSystem.rootURL {
            SidecarWriteService.writeSpaceMembership(for: item, previous: previousSpaceIDs, rootURL: rootURL)
        }

        if shouldReanalyze {
            analysisCoordinator.analyzeItems([item], allItems: allItems)
        }

        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - Item Deletion

    @discardableResult
    private func handleItemDeleted(_ item: MediaItem) -> Bool {
        guard let rootURL = fileSystem.rootURL else {
            deleteError = "The Snapwell folder is unavailable. Try again when access returns."
            return false
        }
        do {
            offerUndo(of: [try trash(item, keeping: nil, rootURL: rootURL)])
        } catch {
            deleteError = error.localizedDescription
            return false
        }
        return true
    }

    /// Moves the files to the trash and takes the item out of the store. When it throws, nothing has changed.
    /// - Parameter existing: For a duplicate, the item that stays in the library.
    private func trash(_ item: MediaItem, keeping existing: MediaItem?, rootURL: URL) throws -> UndoableDeletion.Item {
        var deleted = UndoableDeletion.Item(id: item.id, filename: item.filename)
        if let existing {
            deleted.takeover = try DuplicateRemoval.takeOver(
                from: item, by: existing, comments: commentStore, context: modelContext, rootURL: rootURL,
                isUsingiCloud: fileSystem.isUsingiCloud)
        }
        do {
            try MediaDeleteService.moveToTrash(filename: item.filename, id: item.id, rootURL: rootURL)
        } catch {
            undoTakeover(of: deleted, rootURL: rootURL)
            throw error
        }
        SidecarWriteService.discardItemEdit(id: item.id, rootURL: rootURL)
        modelContext.delete(item)
        return deleted
    }

    private func undoTakeover(of deleted: UndoableDeletion.Item, rootURL: URL) {
        guard let takeover = deleted.takeover else { return }
        do {
            try DuplicateRemoval.undo(
                takeover, on: allItems.first { $0.id == takeover.existingID }, comments: commentStore,
                context: modelContext, rootURL: rootURL, isUsingiCloud: fileSystem.isUsingiCloud)
        } catch {
            restoreError = error.localizedDescription
        }
    }

    private func offerUndo(of items: [UndoableDeletion.Item]) {
        let deletion = UndoableDeletion(items: items)
        withAnimation(SnapSpring.resolvedStandard) {
            modelContext.saveOrLog()
            appState.undoableDeletion = deletion
        }
        AccessibilityNotification.Announcement("Deleted. Undo is available.").post()
        Task { @MainActor in
            // VoiceOver needs longer to reach the button.
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 20 : 6))
            guard appState.undoableDeletion == deletion else { return }
            withAnimation(SnapSpring.resolvedStandard) { appState.undoableDeletion = nil }
        }
    }

    private func undoDeletion(_ deletion: UndoableDeletion) {
        withAnimation(SnapSpring.resolvedStandard) { appState.undoableDeletion = nil }
        guard let rootURL = fileSystem.rootURL else {
            restoreError = "The Snapwell folder is unavailable. Try again when access returns."
            return
        }
        for item in deletion.items {
            do {
                try MediaDeleteService.restoreFromTrash(filename: item.filename, id: item.id, rootURL: rootURL)
                undoTakeover(of: item, rootURL: rootURL)
            } catch {
                restoreError = error.localizedDescription
            }
        }
        Task { await loadContent() }
    }

    // MARK: - Duplicates

    /// Waits while full screen is open.
    private var duplicateNotice: (matches: [DuplicateCheck.Match], existing: MediaItem)? {
        guard !appState.showOverlay, !duplicateCheck.matches.isEmpty else { return nil }
        let matches = duplicateCheck.current(in: Set(allItems.map(\.id)))
        guard let first = matches.first, let existing = allItems.first(where: { $0.id == first.existingID }) else { return nil }
        return (matches, existing)
    }

    private func checkForDuplicates(_ ids: [String], rootURL: URL) {
        guard !ids.isEmpty else { return }
        duplicateCheck.check(ids, in: modelContext, folders: .init(
            originals: rootURL.appendingPathComponent("images"), thumbnails: rootURL.appendingPathComponent("thumbnails")))
    }

    private func showExisting(_ item: MediaItem, from frame: CGRect, picture: CGImage?) {
        let host: DetailHost = switch appState.selectedTab {
        case .spaces: appState.activeSpaceId.map(DetailHost.space) ?? .all
        case .all, .search: .all
        }
        handleItemSelected(item, frame, picture.map { UIImage(cgImage: $0) }, host: host)
        // It opens from the notice, not from a cell in the grid.
        appState.detailGridTarget = nil
    }

    /// Moves only the ones that were just added to the trash.
    private func removeNewDuplicates(_ matches: [DuplicateCheck.Match]) {
        guard let rootURL = fileSystem.rootURL else {
            deleteError = "The Snapwell folder is unavailable. Try again when access returns."
            return
        }
        do {
            try DuplicateRemoval.checkComments(on: matches.map(\.newID), in: commentStore)
        } catch {
            deleteError = error.localizedDescription
            return
        }
        let items = Dictionary(allItems.map { ($0.id, $0) }) { first, _ in first }
        var deleted: [UndoableDeletion.Item] = []
        for (newID, existingID) in DuplicateCheck.kept(for: matches) {
            guard let new = items[newID], let existing = items[existingID] else { continue }
            do {
                deleted.append(try trash(new, keeping: existing, rootURL: rootURL))
            } catch {
                deleteError = error.localizedDescription
            }
        }
        duplicateCheck.dismiss(matches)
        if !deleted.isEmpty { offerUndo(of: deleted) }
    }

    // MARK: - Item Sharing

    private func handleShareItem(_ item: MediaItem) {
        guard let url = item.mediaURL else { return }
        let monitor = iCloudDownloadMonitor.shared
        guard monitor.isDownloaded(url) else {
            if keepFilesLocal {
                Task {
                    await monitor.waitForDownload(of: url)
                    if monitor.isDownloaded(url) {
                        shareLocalItem(at: url)
                    } else {
                        shareError = "Couldn’t download the original from iCloud."
                    }
                }
            } else {
                shareError = "Open the online-only item in fullscreen before sharing."
            }
            return
        }
        shareLocalItem(at: url)
    }

    private func shareLocalItem(at url: URL) {
        let tempDir = FileManager.default.temporaryDirectory
        let tempURL = tempDir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: tempURL)
        do {
            try FileManager.default.copyItem(at: url, to: tempURL)
            appState.shareItem = tempURL
        } catch {
            shareError = "Couldn’t prepare the original for sharing."
        }
    }

    // MARK: - Image Import

    private func updatePickerProgress(completed: Int, total: Int) {
        guard total > 0 else { return }
        appState.isImporting = true
        appState.importStage = "Preparing"
        appState.importCompletedCount = completed
        appState.importTotalCount = total
        appState.importMessage = nil
    }

    private func handlePickedMedia(_ picked: PickerLoadResult) {
        guard picked.selectedCount > 0 else {
            appState.isImporting = false
            return
        }
        guard let rootURL = fileSystem.rootURL else {
            appState.isImporting = false
            appState.importMessage = "Snapwell folder unavailable; import cancelled"
            for item in picked.items { try? FileManager.default.removeItem(at: item.stagedURL) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if appState.importMessage == "Snapwell folder unavailable; import cancelled" {
                    appState.importMessage = nil
                }
            }
            return
        }
        appState.isImporting = true
        appState.importStage = "Importing"
        appState.importCompletedCount = picked.failureCount
        appState.importTotalCount = picked.selectedCount
        UIImpactFeedbackGenerator(style: .light).impactOccurred()

        Task {
            let result = await ImageImportService.importItems(
                picked.items, to: rootURL, spaceId: appState.activeSpaceId
            ) { completed, _ in
                appState.importCompletedCount = picked.failureCount + completed
            }
            appState.isImporting = false
            let failed = picked.failureCount + result.failureCount
            if failed > 0 {
                appState.importMessage = result.successCount > 0
                    ? "Imported \(result.successCount); \(failed) failed"
                    : "Couldn't import \(failed) item\(failed == 1 ? "" : "s")"
            } else {
                appState.importMessage = "Imported \(result.successCount) item\(result.successCount == 1 ? "" : "s")"
            }
            let completedMessage = appState.importMessage
            if result.successCount > 0 {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                await loadContent()
                checkForDuplicates(result.importedIDs, rootURL: rootURL)
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            try? await Task.sleep(for: .seconds(5))
            if appState.importMessage == completedMessage {
                appState.importMessage = nil
            }
        }
    }

    // MARK: - Data Loading

    private func loadContent() async {
        let isInitialLoad = isLoading
        let loadID = UUID()
        contentLoadID = loadID
        guard let rootURL = fileSystem.rootURL else {
            appState.isLibraryUnavailable = true
            return
        }

        let skipped = await syncService.sync(
            rootURL: rootURL, context: modelContext, importPendingShares: true, searchService: searchService
        )
        guard !Task.isCancelled, contentLoadID == loadID, rootURL == fileSystem.rootURL else { return }
        guard let skipped else {
            appState.isLibraryUnavailable = true
            appState.showOverlay = false
            handleOverlayClosed()
            return
        }
        appState.isLibraryUnavailable = false
        isLoading = false
        checkForDuplicates(syncService.takeImportedShareIDs(), rootURL: rootURL)

        if isInitialLoad {
            MediaDeleteService.emptyOldTrash(rootURL: rootURL)
        }
        if fileSystem.isUsingiCloud {
            SpaceCanvasStore.shared.adoptLayouts(from: fileSystem.localStorageURL)
            commentStore.adoptComments(from: fileSystem.localStorageURL)
        }
        await commentStore.refresh()
        appState.comments.retryUnsaved()
        guard !Task.isCancelled, contentLoadID == loadID, rootURL == fileSystem.rootURL else { return }
        SpaceCanvasStore.shared.saveUnsavedEdits()

        let ownedIDs = analysisCoordinator.activeAndPendingIDs
        if let count = try? AnalysisRecovery.clearStaleFlags(in: modelContext, ownedIDs: ownedIDs), count > 0 {
            modelContext.saveOrLog()
            print("[Cleanup] Reset \(count) stale isAnalyzing flags")
        }

        if (indexedRoot != rootURL || indexedSyncRevision != syncService.searchRevision),
           let items = try? modelContext.fetch(FetchDescriptor<MediaItem>()) {
            searchService.buildIndex(items: items, resetEmbeddings: indexedRoot != rootURL)
            searchService.buildEmbeddingsInBackground(items: items)
            indexedRoot = rootURL
            indexedSyncRevision = syncService.searchRevision
        }

        analysisCoordinator.configure(
            keySyncService: keySyncService,
            fileSystem: fileSystem,
            modelContext: modelContext,
            searchService: searchService
        )

        analysisCoordinator.analyzeUnanalyzed(allItems: allItems)

        Task { await evaluateNudges() }

        if skipped > 0 && !hasAttemptedRescan && (FileSystemManager.shared?.isUsingiCloud ?? false),
           let delay = rescanDelay(pendingFiles: skipped) {
            hasAttemptedRescan = true
            print("[MainView] \(skipped) files pending iCloud download, will re-scan in \(delay)s")
            Task {
                try? await Task.sleep(for: .seconds(delay))
                hasAttemptedRescan = false
                await loadContent()
            }
        }
    }

    /// Downloads are checked every 15 seconds. A sidecar whose original isn't in the library may be
    /// left over, so when nothing else is pending, checks slow down and then wait for the next foreground.
    private func rescanDelay(pendingFiles: Int) -> Int? {
        let missing = syncService.missingMediaIDs
        guard pendingFiles <= missing.count else {
            missingMediaAttempts = 0
            return 15
        }
        if !missing.isSubset(of: rescannedMissingMedia) { missingMediaAttempts = 0 }
        rescannedMissingMedia = missing
        let delays = [15, 60, 300]
        guard missingMediaAttempts < delays.count else { return nil }
        defer { missingMediaAttempts += 1 }
        return delays[missingMediaAttempts]
    }

    // MARK: - Nudges

    private func handleNudgeDismissed() {
        guard appState.opensAISettingsAfterNudge else { return }
        appState.opensAISettingsAfterNudge = false
        Task { @MainActor in
            await Task.yield()
            appState.showAISettings = true
        }
    }

    /// Offers at most one one-time prompt, if the library is idle enough to
    /// interrupt. Runs after every load, which covers launch, returning to the
    /// foreground, and finishing an import.
    private func evaluateNudges() async {
        let whatsNew = WhatsNewStore()
        guard !AutomationEnvironment.isEnabled || whatsNew.isPending else { return }
        // SwiftUI drops a sheet presented in the same run loop as another one is
        // tearing down, and the API key nudge lands right as the picker closes.
        try? await Task.sleep(for: .milliseconds(500))

        guard !isLoading,
              !appState.isLibraryUnavailable,
              appState.activeNudge == nil,
              !appState.isShowingWhatsNew,
              appState.itemToDelete == nil,
              appState.shareItem == nil,
              !appState.showOverlay,
              !appState.showPhotosPicker,
              !appState.showFilesPicker,
              !appState.showAISettings,
              !appState.isRestoringBackup,
              !appState.isImporting
        else { return }

        // After an update, the tour comes before the other prompts.
        if whatsNew.isPending {
            whatsNew.markShown()
            appState.isShowingWhatsNew = true
            return
        }
        guard !AutomationEnvironment.isEnabled else { return }

        guard let nudge = nudges.nextNudge(
            now: Date(),
            hasMedia: !allItems.isEmpty,
            hasAIConfiguration: keySyncService.isConfigured
        ) else { return }

        // Marked on present, not on dismiss, so a force-quit can't resurface it.
        nudges.markSeen(nudge)
        appState.activeNudge = nudge
        print("[Nudge] Showing \(nudge.rawValue)")
    }

    private func handleRetryAnalysis(_ item: MediaItem) {
        if fileSystem.isUsingiCloud, !keepFilesLocal, let url = item.mediaURL,
           !iCloudDownloadMonitor.shared.isDownloaded(url) {
            analysisCoordinator.analysisAlert = AnalysisAlertState(
                title: "Couldn’t analyze media",
                message: "Open the online-only item in fullscreen before running analysis."
            )
            return
        }
        item.analysisError = nil
        modelContext.saveOrLog()
        analysisCoordinator.analyzeItems([item], allItems: allItems, userInitiated: true)
    }
}
