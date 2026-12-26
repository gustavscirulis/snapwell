import Foundation

/// Decides whether the library can be opened, before anything creates folders or compares the
/// store with them. Without this check, being signed out of iCloud looks like an emptied library,
/// and the next sync would remove every item from the store.
@MainActor
@Observable
final class LibraryAvailability {
    enum State: Equatable {
        case available
        case iCloudUnavailable
        case foldersMissing
    }

    private(set) var state: State = .available

    private static let usesICloudKey = "libraryUsesICloud"
    private let storedItemCount: () -> Int
    private let defaults: UserDefaults
    private let location: () -> LibraryLocation
    private let localFileCount: () -> Int

    init(
        defaults: UserDefaults = .standard,
        location: @escaping () -> LibraryLocation = LibraryLocation.current,
        localFileCount: @escaping () -> Int = { LibraryLocation.local.mediaCount },
        storedItemCount: @escaping () -> Int
    ) {
        self.defaults = defaults
        self.location = location
        self.localFileCount = localFileCount
        self.storedItemCount = storedItemCount
        check()
    }

    func check() {
        guard !AutomationEnvironment.isEnabled else { return }
        update(for: location())
    }

    func update(for location: LibraryLocation) {
        let itemCount = storedItemCount()
        state = Self.state(
            of: location, usedICloud: defaults.object(forKey: Self.usesICloudKey) as? Bool,
            hasStoredItems: itemCount > 0,
            // A few leftover files don't mean that the library is still local.
            hasLocalFiles: location.isICloud && itemCount > 0 && localFileCount() >= itemCount
        )
        if state == .available { defaults.set(location.isICloud, forKey: Self.usesICloudKey) }
    }

    /// Opens whatever is at the current location. Files in iCloud are not touched.
    func openAnyway() {
        defaults.set(location().isICloud, forKey: Self.usesICloudKey)
        state = .available
    }

    /// `usedICloud` is nil until this version has opened the library once.
    static func state(
        of location: LibraryLocation, usedICloud: Bool?, hasStoredItems: Bool, hasLocalFiles: Bool = false
    ) -> State {
        if !location.isICloud, usedICloud == true { return .iCloudUnavailable }
        // Moving from a local library to iCloud starts with folders that don't exist yet.
        if location.isICloud, usedICloud == nil, hasLocalFiles { return .available }
        guard hasStoredItems, location.isICloud == (usedICloud ?? location.isICloud) else { return .available }

        let folders = ["images", "metadata"].map { location.url.appendingPathComponent($0, isDirectory: true) }
        let contents = folders.map { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
        if contents.contains(where: { $0 == nil }) {
            return location.isICloud || usedICloud == false ? .foldersMissing : .iCloudUnavailable
        }
        // Earlier versions created empty local folders when iCloud was unavailable.
        if !location.isICloud, usedICloud == nil, contents.allSatisfy({ $0?.isEmpty == true }) {
            return .iCloudUnavailable
        }
        return .available
    }
}

/// Where the library lives right now: the iCloud container, or Application Support without iCloud.
struct LibraryLocation: Equatable, Sendable {
    let url: URL
    let isICloud: Bool

    static func current() -> LibraryLocation {
        let fm = FileManager.default
        if let container = fm.url(forUbiquityContainerIdentifier: "iCloud.co.SnapWell") {
            return LibraryLocation(url: container.appendingPathComponent("Documents", isDirectory: true), isICloud: true)
        }
        return local
    }

    static var local: LibraryLocation {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return LibraryLocation(url: appSupport.appendingPathComponent("Snapwell", isDirectory: true), isICloud: false)
    }

    /// How many originals are here, in the current folder or the one used before iCloud support.
    var mediaCount: Int {
        ["images", "media"].reduce(0) { count, folder in
            let files = try? FileManager.default.contentsOfDirectory(
                at: url.appendingPathComponent(folder, isDirectory: true),
                includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            return count + (files?.count ?? 0)
        }
    }
}
