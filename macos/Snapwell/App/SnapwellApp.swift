import SwiftUI
import SwiftData

@main
struct SnapwellApp: App {
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system.rawValue
    @State private var gridColumns: GridColumnPreferences
    @State private var libraryShuffle: LibraryShufflePreferences
    /// Shared with AI apps, so lookups use the same index as the library window.
    @State private var searchService: SearchIndexService
    @State private var libraryBridge: LibraryBridgeServer
    @State private var availability: LibraryAvailability
    /// The canvas in the front window, if it shows one.
    @FocusedValue(\.canvasCamera) private var canvasCamera
    let container: ModelContainer
    private static let multiSpaceStoreResetKey = "multiSpaceStoreReset_v1"

    private var appearanceColorScheme: ColorScheme? {
        AppearanceMode.colorScheme(for: appearanceMode)
    }

    init() {
        NSWindow.allowsAutomaticWindowTabbing = false

        // Before the key and the database below exist for a new user too.
        let previousStore = URL.applicationSupportDirectory.appending(path: "Snapwell/default.store")
        WhatsNewStore().recordLaunch(
            isExistingUser: UserDefaults.standard.object(forKey: Self.multiSpaceStoreResetKey) != nil
                || FileManager.default.fileExists(atPath: previousStore.path))

        #if SNAPWELL_AUTOMATION
        do {
            try AutomationFixtures.prepare()
            if AutomationEnvironment.argument("--snapwell-whats-new") != nil { WhatsNewStore().showAgain() }
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            container = try ModelContainer(for: MediaItem.self, Space.self, AnalysisResult.self, configurations: config)
        } catch { fatalError("Automation setup failed: \(error)") }
        #else
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let snapwellDir = appSupport.appendingPathComponent("Snapwell", isDirectory: true)
        try? FileManager.default.createDirectory(at: snapwellDir, withIntermediateDirectories: true)
        let storeURL = snapwellDir.appendingPathComponent("default.store")

        if !UserDefaults.standard.bool(forKey: Self.multiSpaceStoreResetKey) {
            Self.deleteStoreFiles(at: storeURL)
            UserDefaults.standard.set(true, forKey: Self.multiSpaceStoreResetKey)
        }

        do {
            let config = ModelConfiguration("Snapwell", url: storeURL)
            container = try ModelContainer(for: MediaItem.self, Space.self, AnalysisResult.self, configurations: config)
        } catch {
            // Store is corrupted — delete and recreate
            print("[SnapwellApp] Store corrupted, recreating: \(error)")
            _ = DataCleanupService.deleteCorruptedStore()
            do {
                let config = ModelConfiguration("Snapwell", url: storeURL)
                container = try ModelContainer(for: MediaItem.self, Space.self, AnalysisResult.self, configurations: config)
            } catch {
                fatalError("Failed to create ModelContainer after recovery: \(error)")
            }
        }
        #endif
        _gridColumns = State(initialValue: GridColumnPreferences(device: .mac))
        _libraryShuffle = State(initialValue: LibraryShufflePreferences())

        let searchService = SearchIndexService()
        searchService.commentTexts = { ImageCommentStore.shared.comments(on: $0).map(\.text) }
        let context = container.mainContext
        // `MediaStorageService.shared` creates folders, so nothing may use it before this check.
        let availability = LibraryAvailability {
            (try? context.fetchCount(FetchDescriptor<MediaItem>())) ?? 0
        }
        if availability.state == .available, KeySyncService.resolveImmediatelyAvailableInitialSettings() {
            AIProvider.initializeDefaultIfNeeded()
        }
        let bridgeHost = LibraryBridgeHost(context: context, search: searchService, availability: availability)
        // Automation builds have no app group and must stay isolated from the real channel.
        let libraryBridge = LibraryBridgeServer(
            socketURL: AutomationEnvironment.isEnabled ? nil : LibraryBridge.socketURL
        ) { await bridgeHost.respond(to: $0) }
        if UserDefaults.standard.bool(forKey: LibraryBridgeServer.enabledKey) {
            libraryBridge.setEnabled(true)
        }
        // Captures arrive even when no library window is open.
        if availability.state == .available {
            PageCaptureInbox.shared.start(context: context)
        }
        PageCaptureServer.shared.update()
        _searchService = State(initialValue: searchService)
        _libraryBridge = State(initialValue: libraryBridge)
        _availability = State(initialValue: availability)
    }

    private static func deleteStoreFiles(at storeURL: URL) {
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: storeURL.path + suffix)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
    }

    private var libraryContent: some View {
        Group {
            if availability.state == .available {
                ContentView()
                    .environment(gridColumns)
                    .environment(libraryShuffle)
                    .environment(searchService)
                    .task {
                        // Import an existing cross-device choice before creating and
                        // publishing the no-configuration default.
                        guard await KeySyncService.resolveInitialSettingsFromiCloud() else { return }
                        AIProvider.initializeDefaultIfNeeded()
                        KeySyncService.syncToiCloud()
                    }
                    .task { LibraryBackupController.shared.startAutomaticBackups() }
            } else {
                LibraryUnavailableView()
                    .environment(availability)
            }
        }
        .preferredColorScheme(appearanceColorScheme)
    }

    @SceneBuilder private var libraryWindow: some Scene {
        #if SNAPWELL_AUTOMATION
        WindowGroup("Snapwell", id: "automation-library") {
            libraryContent
        }
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
        #else
        WindowGroup("Snapwell") {
            libraryContent
        }
        #endif
    }

    /// The text being edited, such as a search or a Space name. Editing commands act on it first.
    private var focusedText: NSText? { NSApp.keyWindow?.firstResponder as? NSText }

    var body: some Scene {
        libraryWindow
        .modelContainer(container)
        .defaultSize(width: 1280, height: 800)
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {
                #if SNAPWELL_AUTOMATION
                AutomationLibraryButton()
                #endif
                Button("Import Images...") {
                    NotificationCenter.default.post(name: .importFiles, object: nil)
                }
                .keyboardShortcut("o")

                Button("Import Folder...") {
                    NotificationCenter.default.post(name: .importElectronLibrary, object: nil)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Open Storage Location") {
                    NSWorkspace.shared.open(MediaStorageService.shared.baseURL)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(availability.state != .available)
            }

            CommandMenu("Spaces") {
                SpacesMenuContent()
                    .modelContainer(container)

                Divider()

                Button("New Space") {
                    NotificationCenter.default.post(name: .createNewSpace, object: nil)
                }
                .keyboardShortcut("n")
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Cut") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x")

                Button("Copy") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c")

                Button("Paste") {
                    if let text = focusedText {
                        text.tryToPerform(#selector(NSText.paste(_:)), with: nil)
                    } else {
                        NotificationCenter.default.post(name: .pasteImages, object: nil)
                    }
                }
                .keyboardShortcut("v")

                Divider()

                Button("Find") {
                    NotificationCenter.default.post(name: .focusSearch, object: nil)
                }
                .keyboardShortcut("f")

                Button("Select All") {
                    // If a text field is focused (e.g. search), do standard text select all;
                    // otherwise select all grid images
                    if let text = focusedText {
                        text.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
                    } else {
                        NotificationCenter.default.post(name: .selectAll, object: nil)
                    }
                }
                .keyboardShortcut("a")
            }

            CommandGroup(replacing: .toolbar) {
                Button {
                    if let canvasCamera {
                        withAnimation(SnapSpring.standard) { canvasCamera.zoom(by: 1.25) }
                    } else {
                        gridColumns.zoomIn()
                    }
                } label: {
                    Label("Zoom In", systemImage: "plus.magnifyingglass")
                }
                .keyboardShortcut("+")

                Button {
                    if let canvasCamera {
                        withAnimation(SnapSpring.standard) { canvasCamera.zoom(by: 1 / 1.25) }
                    } else {
                        gridColumns.zoomOut()
                    }
                } label: {
                    Label("Zoom Out", systemImage: "minus.magnifyingglass")
                }
                .keyboardShortcut("-")
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    if let text = focusedText {
                        if text.undoManager?.canUndo == true { text.undoManager?.undo() }
                    } else {
                        NotificationCenter.default.post(name: .undo, object: nil)
                    }
                }
                .keyboardShortcut("z")

                Button("Redo") {
                    if let text = focusedText {
                        if text.undoManager?.canRedo == true { text.undoManager?.redo() }
                    } else {
                        NotificationCenter.default.post(name: .redo, object: nil)
                    }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])

                Divider()

                Button("Delete") {
                    if let text = focusedText {
                        text.tryToPerform(#selector(NSResponder.deleteToBeginningOfLine(_:)), with: nil)
                    } else {
                        NotificationCenter.default.post(name: .deleteSelected, object: nil)
                    }
                }
                .keyboardShortcut(.delete)
            }
        }

        Settings {
            Group {
                if availability.state == .available {
                    SettingsView()
                        .environment(gridColumns)
                        .environment(libraryShuffle)
                        .environment(libraryBridge)
                } else {
                    LibraryUnavailableView()
                        .environment(availability)
                        .frame(width: 520, height: 460)
                }
            }
            .preferredColorScheme(appearanceColorScheme)
        }
        .modelContainer(container)
    }
}

/// Answers AI apps, and opens the library's storage only once the library is available.
@MainActor
private final class LibraryBridgeHost {
    private let context: ModelContext
    private let search: SearchIndexService
    private let availability: LibraryAvailability
    private lazy var service: LibraryBridgeService = {
        let importService = ImportService()
        let context = context
        return LibraryBridgeService(
            context: context, search: search, storage: .shared
        ) { try await importService.importPublicLink($0, into: context, spaceId: $1) }
    }()

    init(context: ModelContext, search: SearchIndexService, availability: LibraryAvailability) {
        self.context = context
        self.search = search
        self.availability = availability
    }

    func respond(to request: LibraryBridgeRequest) async -> LibraryBridgeResponse {
        guard availability.state == .available else {
            return .failure("Snapwell can't reach its library. Open Snapwell and try again.")
        }
        // Without a library window, nothing else keeps comments up to date.
        let comments = ImageCommentStore.shared
        let revision = comments.revision
        await comments.refresh()
        if comments.revision != revision, !search.isEmpty, let items = try? context.fetch(FetchDescriptor<MediaItem>()) {
            search.buildIndex(items: items)
        }
        return await service.respond(to: request)
    }
}

#if SNAPWELL_AUTOMATION
private struct AutomationLibraryButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Open Test Library") {
            openWindow(id: "automation-library")
        }
    }
}
#endif

private struct SpacesMenuContent: View {
    @Query(sort: \Space.order) private var spaces: [Space]

    var body: some View {
        Button("All") {
            NotificationCenter.default.post(name: .switchToSpaceByIndex, object: nil, userInfo: ["digit": 1])
        }
        .keyboardShortcut("1")

        ForEach(Array(spaces.prefix(8).enumerated()), id: \.element.id) { index, space in
            Button(space.name) {
                NotificationCenter.default.post(name: .switchToSpaceByIndex, object: nil, userInfo: ["digit": index + 2])
            }
            .keyboardShortcut(KeyEquivalent(Character(String(index + 2))))
        }
    }
}

extension Notification.Name {
    static let importFiles = Notification.Name("importFiles")
    static let undo = Notification.Name("undo")
    static let redo = Notification.Name("redo")
    static let apiKeySaved = Notification.Name("apiKeySaved")
    static let restoreBackup = Notification.Name("restoreBackup")
    static let importElectronLibrary = Notification.Name("importElectronLibrary")
    static let willResetAllData = Notification.Name("willResetAllData")
    static let switchToSpaceByIndex = Notification.Name("switchToSpaceByIndex")
    static let createNewSpace = Notification.Name("createNewSpace")
    static let focusSearch = Notification.Name("focusSearch")
    static let selectAll = Notification.Name("selectAll")
    static let pasteImages = Notification.Name("pasteImages")
    static let importFolder = Notification.Name("importFolder")
    static let deleteSelected = Notification.Name("deleteSelected")
    static let searchIndexItemChanged = Notification.Name("searchIndexItemChanged")
    static let closeDetail = Notification.Name("closeDetail")
    static let showAPIKeyToast = Notification.Name("showAPIKeyToast")
}
