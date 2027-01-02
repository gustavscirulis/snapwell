import SwiftUI
import SwiftData

@main
struct SnapwellApp: App {
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system.rawValue
    @StateObject private var fileSystem = FileSystemManager()
    @StateObject private var keySyncService = KeySyncService.shared
    let container: ModelContainer
    private static let multiSpaceStoreResetKey = "multiSpaceStoreReset_v1"

    init() {
        let defaults = UserDefaults.standard

        // Must run before the flags below are written — their presence is what
        // tells us someone was already using the app before this build.
        let isReturningUser = defaults.object(forKey: Self.multiSpaceStoreResetKey) != nil
            || defaults.object(forKey: "settings_defaults_v2") != nil
        NudgeStore(defaults: defaults).stampFirstLaunchIfNeeded(now: Date(), isReturningUser: isReturningUser)
        let previousStore = URL.applicationSupportDirectory.appending(path: "Snapwell/default.store")
        WhatsNewStore(defaults: defaults).recordLaunch(
            isExistingUser: isReturningUser || FileManager.default.fileExists(atPath: previousStore.path))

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
            print("[SnapwellApp] Store corrupted, recreating: \(error)")
            Self.deleteStoreFiles(at: storeURL)
            do {
                let config = ModelConfiguration("Snapwell", url: storeURL)
                container = try ModelContainer(for: MediaItem.self, Space.self, AnalysisResult.self, configurations: config)
            } catch {
                fatalError("Failed to create ModelContainer after recovery: \(error)")
            }
        }
        #endif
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

    private var appearanceColorScheme: ColorScheme? {
        AppearanceMode.colorScheme(for: appearanceMode)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(fileSystem)
                .environmentObject(keySyncService)
                .preferredColorScheme(appearanceColorScheme)
                .onAppear {
                    FileSystemManager.shared = fileSystem
                }
        }
        .modelContainer(container)
    }
}
