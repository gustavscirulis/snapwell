import Foundation
import Testing
@testable import Snapwell

@Suite(.tags(.integration, .filesystem))
@MainActor
struct LibraryAvailabilityTests {
    private func withFolder(_ files: [String]?, body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapwellTests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        if let files {
            for folder in ["images", "metadata"] {
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
            for file in files { try Data().write(to: root.appendingPathComponent(file)) }
        }
        try body(root)
    }

    @Test("Being signed out of iCloud never opens an empty local library")
    func signedOut() throws {
        try withFolder([]) { root in
            let local = LibraryLocation(url: root, isICloud: false)
            #expect(LibraryAvailability.state(of: local, usedICloud: true, hasStoredItems: true) == .iCloudUnavailable)
            #expect(LibraryAvailability.state(of: local, usedICloud: true, hasStoredItems: false) == .iCloudUnavailable)
            // The first launch after updating doesn't know where the library was.
            #expect(LibraryAvailability.state(of: local, usedICloud: nil, hasStoredItems: true) == .iCloudUnavailable)
            #expect(LibraryAvailability.state(of: local, usedICloud: nil, hasStoredItems: false) == .available)
        }
    }

    @Test("Missing folders are reported only when the store has items")
    func missingFolders() throws {
        try withFolder(nil) { root in
            for isICloud in [true, false] {
                let location = LibraryLocation(url: root, isICloud: isICloud)
                #expect(LibraryAvailability.state(of: location, usedICloud: isICloud, hasStoredItems: true) == .foldersMissing)
                #expect(LibraryAvailability.state(of: location, usedICloud: isICloud, hasStoredItems: false) == .available)
            }
            #expect(!FileManager.default.fileExists(atPath: root.path))
        }
    }

    @Test("Existing libraries and the move to iCloud open normally")
    func available() throws {
        try withFolder(["images/a.png", "metadata/a.json"]) { root in
            let local = LibraryLocation(url: root, isICloud: false)
            let cloud = LibraryLocation(url: root, isICloud: true)
            #expect(LibraryAvailability.state(of: local, usedICloud: nil, hasStoredItems: true) == .available)
            #expect(LibraryAvailability.state(of: local, usedICloud: false, hasStoredItems: true) == .available)
            #expect(LibraryAvailability.state(of: cloud, usedICloud: nil, hasStoredItems: true) == .available)
        }
        try withFolder(nil) { root in
            let cloud = LibraryLocation(url: root, isICloud: true)
            #expect(LibraryAvailability.state(of: cloud, usedICloud: false, hasStoredItems: true) == .available)
            // iCloud can be new on the first launch after updating too, with everything still local.
            #expect(LibraryAvailability.state(
                of: cloud, usedICloud: nil, hasStoredItems: true, hasLocalFiles: true) == .available)
        }
        try withFolder(["images/a.png"]) { #expect(LibraryLocation(url: $0, isICloud: false).mediaCount == 1) }
    }

    @Test("Leftover local files don't hide a missing iCloud library", arguments: [1, 3])
    func leftoverLocalFiles(count: Int) throws {
        try withFolder(nil) { root in
            let suite = "LibraryAvailabilityTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let cloud = LibraryLocation(url: root, isICloud: true)
            let availability = LibraryAvailability(
                defaults: defaults, location: { cloud }, localFileCount: { count }, storedItemCount: { 3 })
            availability.update(for: cloud)
            #expect(availability.state == (count == 3 ? .available : .foldersMissing))
        }
    }

    @Test("iCloud coming back opens the library, and a local library needs a choice")
    func recovery() throws {
        try withFolder([]) { root in
            let suite = "LibraryAvailabilityTests.\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let local = LibraryLocation(url: root, isICloud: false)
            let availability = LibraryAvailability(defaults: defaults, location: { local }, localFileCount: { 0 }, storedItemCount: { 3 })
            availability.update(for: LibraryLocation(url: root, isICloud: true))
            #expect(availability.state == .available)
            availability.update(for: local)
            #expect(availability.state == .iCloudUnavailable)
            availability.update(for: LibraryLocation(url: root, isICloud: true))
            #expect(availability.state == .available)

            availability.update(for: local)
            availability.openAnyway()
            availability.update(for: local)
            #expect(availability.state == .available)
        }
    }
}
