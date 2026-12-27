import Foundation
import Testing
@testable import Snapwell

@Suite("Library backup and restore")
struct LibraryBackupTests {
    private struct Fixture {
        let root: URL
        let library: URL
        let drive: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)")
            library = root.appendingPathComponent("Library")
            drive = root.appendingPathComponent("Drive")
            for folder in ["Library/images", "Library/metadata", "Library/thumbnails", "Drive"] {
                try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
            }
        }

        var backups: BackupFolder { BackupFolder.locate(in: drive) }

        func write(_ text: String, to path: String, in folder: URL? = nil) throws {
            let url = (folder ?? library).appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: .atomic)
        }

        func read(_ path: String, in folder: URL? = nil) -> String? {
            try? String(contentsOf: (folder ?? library).appendingPathComponent(path), encoding: .utf8)
        }

        func json(_ path: String) -> [String: Any]? {
            (try? Data(contentsOf: library.appendingPathComponent(path)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        func remove(_ path: String) throws {
            try FileManager.default.removeItem(at: library.appendingPathComponent(path))
        }

        func addItem(_ id: String, spaces: [String] = [], extra: String = "") throws {
            try write("original \(id)", to: "images/\(id).png")
            try write("thumbnail \(id)", to: "thumbnails/\(id).jpg")
            let list = spaces.map { "\"\($0)\"" }.joined(separator: ",")
            try write("""
            {"id":"\(id)","type":"image","width":10,"height":20,"createdAt":"2026-01-02T03:04:05Z",
             "imageContext":"About \(id)","imageSummary":"Summary","spaceIds":[\(list)]\(extra)}
            """, to: "metadata/\(id).json")
        }

        func writeSpaces(_ ids: [String]) throws {
            let spaces = ids.enumerated().map {
                """
                {"id":"\($1)","name":"Name \($1)","order":\($0),"createdAt":"2026-01-02T03:04:05Z",
                 "useCustomPrompt":true,"customPrompt":"Guidance \($1)"}
                """
            }
            try write("""
            {"spaces":[\(spaces.joined(separator: ","))],"allSpaceGuidance":"Everywhere","useAllSpaceGuidance":true}
            """, to: "spaces.json")
        }

        func backup(access: LibraryFileAccess? = nil, owner: String = "this") -> LibraryBackup {
            LibraryBackup(
                library: library, isUsingiCloud: false, destination: backups, device: "Test", owner: owner, access: access)
        }

        func restore() -> LibraryRestore {
            LibraryRestore(library: library, isUsingiCloud: false, source: backups)
        }

        @discardableResult
        func restoreAll(_ summary: BackupSummary) async throws -> RestoreResult {
            let plan = try await restore().plan(for: summary)
            return try await restore().restore(
                plan, itemIDs: Set(plan.items.map(\.id)), spaceIDs: Set(plan.spaces.map(\.id)), includesDetails: true)
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    private static func day(_ offset: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + offset * 86_400) }

    private func fullLibrary() throws -> Fixture {
        let fixture = try Fixture()
        try fixture.addItem("a", spaces: ["kitchen"], extra: #","futureField":{"kept":true}"#)
        try fixture.addItem("b", spaces: ["kitchen", "hall"])
        try fixture.writeSpaces(["kitchen", "hall"])
        try fixture.write(#"{"items":{"a":{"x":5}}}"#, to: "canvas/kitchen.json")
        try fixture.write(#"{"id":"c1","itemId":"a","text":"Nice"}"#, to: "comments/a_c1.json")
        try fixture.write(#"{"rule":"wood"}"#, to: "space-rules/kitchen.json")
        try fixture.write("secret", to: ".apikeys.encrypted")
        return fixture
    }

    @Test("An emptied library comes back complete")
    func restoresEverything() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        #expect(summary.itemCount == 2)
        #expect(summary.spaceCount == 2)
        #expect(summary.incompleteCount == 0)

        let folders = ["images", "metadata", "thumbnails", "canvas", "comments", "space-rules"]
        for name in folders + ["spaces.json"] { try fixture.remove(name) }
        let result = try await fixture.restoreAll(summary)

        #expect(result == RestoreResult(restoredItems: 2))
        #expect(fixture.read("images/a.png") == "original a")
        #expect(fixture.read("thumbnails/b.jpg") == "thumbnail b")
        let sidecar = try #require(fixture.json("metadata/a.json"))
        #expect(sidecar["imageContext"] as? String == "About a")
        #expect(sidecar["spaceIds"] as? [String] == ["kitchen"])
        #expect((sidecar["futureField"] as? [String: Bool])?["kept"] == true)
        #expect(fixture.read("canvas/kitchen.json") == #"{"items":{"a":{"x":5}}}"#)
        #expect(fixture.read("comments/a_c1.json")?.contains("Nice") == true)
        #expect(fixture.read("space-rules/kitchen.json")?.contains("wood") == true)
        let spaces = try #require(fixture.json("spaces.json"))
        #expect((spaces["spaces"] as? [[String: Any]])?.compactMap { $0["id"] as? String } == ["kitchen", "hall"])
        #expect((spaces["spaces"] as? [[String: Any]])?.first?["customPrompt"] as? String == "Guidance kitchen")
        #expect(spaces["allSpaceGuidance"] as? String == "Everywhere")
        // Nothing half-finished is left behind, and keys never leave the library.
        let left = try FileManager.default.contentsOfDirectory(atPath: fixture.library.appendingPathComponent("images").path)
        #expect(Set(left) == ["a.png", "b.png"])
        #expect(fixture.read(".apikeys.encrypted", in: fixture.backups.root) == nil)
        #expect(try await fixture.restore().plan(for: summary).isEmpty)
    }

    @Test("Restoring keeps newer edits of items that are still there")
    func keepsCurrentItems() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.addItem("a", spaces: ["hall"], extra: #","sourceURL":"https://example.com/new""#)
        try fixture.write(#"{"items":{"a":{"x":99}}}"#, to: "canvas/kitchen.json")
        try fixture.addItem("new")
        try fixture.remove("images/b.png")
        try fixture.remove("metadata/b.json")

        let plan = try await fixture.restore().plan(for: summary)
        #expect(plan.items.map(\.id) == ["b"])
        #expect(plan.spaces.isEmpty)
        #expect(plan.details.isEmpty)
        try await fixture.restoreAll(summary)

        #expect(fixture.json("metadata/a.json")?["sourceURL"] as? String == "https://example.com/new")
        #expect(fixture.json("metadata/a.json")?["spaceIds"] as? [String] == ["hall"])
        #expect(fixture.read("canvas/kitchen.json")?.contains("99") == true)
        #expect(fixture.read("images/new.png") == "original new")
        #expect(fixture.read("images/b.png") == "original b")
    }

    @Test("A deleted Space comes back with its items")
    func restoresSpaceMembership() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.addItem("a")
        try fixture.addItem("b", spaces: ["hall"])
        try fixture.writeSpaces(["hall"])

        let plan = try await fixture.restore().plan(for: summary)
        #expect(plan.items.isEmpty)
        #expect(plan.spaces.map(\.id) == ["kitchen"])
        #expect(plan.spaces.first?.itemIDs == ["a", "b"])
        try await fixture.restoreAll(summary)

        #expect(fixture.json("metadata/a.json")?["spaceIds"] as? [String] == ["kitchen"])
        #expect(Set(fixture.json("metadata/b.json")?["spaceIds"] as? [String] ?? []) == ["hall", "kitchen"])
    }

    @Test("Only what was chosen comes back")
    func restoresSelection() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        for name in ["images", "metadata", "comments", "canvas"] { try fixture.remove(name) }
        try fixture.writeSpaces(["hall"])

        let plan = try await fixture.restore().plan(for: summary)
        let result = try await fixture.restore().restore(plan, itemIDs: ["b"], spaceIDs: [], includesDetails: true)

        #expect(result.restoredItems == 1)
        #expect(fixture.read("images/a.png") == nil)
        #expect(fixture.read("comments/a_c1.json") == nil)
        #expect(fixture.read("canvas/kitchen.json") == nil)
        // The Space that stays gone isn't named any more.
        #expect(fixture.json("metadata/b.json")?["spaceIds"] as? [String] == ["hall"])
    }

    @Test("Each backup keeps its own version of a changed file")
    func keepsVersions() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let first = try await fixture.backup().run(now: Self.day(0))
        try fixture.addItem("a", spaces: ["hall"], extra: #","sourceURL":"https://example.com/a-changed-link""#)
        let second = try await fixture.backup().run(now: Self.day(1))
        #expect(try fixture.backups.summaries() == [second, first])

        try fixture.remove("metadata/a.json")
        try await fixture.restoreAll(first)
        #expect(fixture.json("metadata/a.json")?["sourceURL"] == nil)
        try fixture.remove("metadata/a.json")
        try await fixture.restoreAll(second)
        #expect(fixture.json("metadata/a.json")?["sourceURL"] as? String == "https://example.com/a-changed-link")
    }

    @Test("An unchanged library adds no new backup")
    func skipsUnchanged() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let first = try await fixture.backup().run(now: Self.day(0))
        let again = try await fixture.backup().run(now: Self.day(1))
        #expect(again.id == first.id)
        #expect(again.checkedAt == Self.day(1))
        #expect(try fixture.backups.summaries() == [again])
    }

    @Test("A copy that is lost or cut short is made again")
    func repairsCopies() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        _ = try await fixture.backup().run(now: Self.day(0))
        try fixture.write("orig", to: "images/a.png", in: fixture.backups.root)
        let second = try await fixture.backup().run(now: Self.day(1))
        try fixture.remove("images/a.png")
        try await fixture.restoreAll(second)
        #expect(fixture.read("images/a.png") == "original a")
    }

    @Test("A damaged copy isn't restored")
    func refusesDamagedCopy() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        // The same size, so only the checksum tells.
        try fixture.write("ORIGINAL a", to: "images/a.png", in: fixture.backups.root)
        try fixture.remove("images/a.png")
        try fixture.remove("metadata/a.json")
        let result = try await fixture.restoreAll(summary)
        #expect(result.restoredItems == 0)
        #expect(result.failedItems == 1)
        #expect(fixture.read("images/a.png") == nil)
        #expect(fixture.read("metadata/a.json") == nil)
    }

    @Test("Damaged descriptions and Spaces are reported and not restored")
    func refusesDamagedDetails() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        let backup = fixture.backups.root
        let sidecar = try #require(fixture.read("metadata/a.json", in: backup))
        try fixture.write(sidecar.replacingOccurrences(of: "About a", with: "Abuot a"), to: "metadata/a.json", in: backup)
        let spaces = try #require(fixture.read("spaces.json", in: backup))
        try fixture.write(spaces.replacingOccurrences(of: "Name hall", with: "Name hlal"), to: "spaces.json", in: backup)
        for name in ["images", "metadata", "spaces.json"] { try fixture.remove(name) }
        let plan = try await fixture.restore().plan(for: summary)
        #expect(plan.items.map(\.id) == ["b"])
        #expect(plan.damagedCount == 1)
        #expect(plan.hasDamagedSpaces)
        #expect(plan.spaces.isEmpty)
        // Another backup can still bring back the Spaces it was in.
        try await fixture.restoreAll(summary)
        #expect(fixture.json("metadata/b.json")?["spaceIds"] as? [String] == ["kitchen", "hall"])
    }

    @Test("A changed name in a backup's list makes that backup unreadable and stops the removal of copies")
    func noticesDamagedList() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let first = try await fixture.backup().run(now: Self.day(-500))
        let list = "Backups/\(first.id).files.json"
        let text = try #require(fixture.read(list, in: fixture.backups.root))
        try fixture.write(text.replacingOccurrences(of: "images/a.png", with: "images/e.png"), to: list, in: fixture.backups.root)
        await #expect(throws: LibraryBackupError.unreadableBackup) { try await fixture.restore().plan(for: first) }

        try fixture.remove("images/a.png")
        try fixture.remove("metadata/a.json")
        _ = try await fixture.backup().run(now: Self.day(-1))
        try fixture.addItem("c")
        let latest = try await fixture.backup().run(now: Self.day(0))
        #expect(fixture.read("images/a.png", in: fixture.backups.root) == "original a")
        // It is gone by now, so that later backups can remove copies again.
        #expect(fixture.read(list, in: fixture.backups.root) == nil)
        try fixture.remove("images/b.png")
        #expect(try await fixture.restoreAll(latest).restoredItems == 1)
    }

    @Test("Notes about an unfinished backup are only used when they are intact")
    func ignoresDamagedNotes() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        let entries = try fixture.backups.entries(of: summary)
        fixture.backups.saveUnfinished(entries)
        #expect(fixture.backups.unfinishedEntries() == entries)
        let path = "Backups/.unfinished"
        let text = try #require(fixture.read(path, in: fixture.backups.root))
        try fixture.write(text.replacingOccurrences(of: "images/a.png", with: "images/e.png"), to: path, in: fixture.backups.root)
        #expect(fixture.backups.unfinishedEntries().isEmpty)
    }

    @Test("A file that arrives at the last moment isn't replaced")
    func movesWithoutReplacing() throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        try fixture.write("backup", to: "copy.json")
        let copy = fixture.library.appendingPathComponent("copy.json")
        #expect(try !FileManager.default.moveWithoutReplacing(copy, to: fixture.library.appendingPathComponent("spaces.json")))
        #expect(fixture.read("spaces.json")?.contains("kitchen") == true)
        #expect(try FileManager.default.moveWithoutReplacing(copy, to: fixture.library.appendingPathComponent("new.json")))
        #expect(fixture.read("new.json") == "backup")
    }

    @Test("A place in a Space that can't be read is reported")
    func reportsUnknownMemberships() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.write("{ broken", to: "metadata/a.json", in: fixture.backups.root)
        try fixture.addItem("a")
        try fixture.addItem("b", spaces: ["hall"])
        try fixture.writeSpaces(["hall"])
        let result = try await fixture.restoreAll(summary)
        #expect(result.failedDetails == 1)
        #expect(fixture.json("metadata/b.json")?["spaceIds"] as? [String] == ["hall", "kitchen"])
        #expect(fixture.json("metadata/a.json")?["spaceIds"] as? [String] == [])
    }

    /// A Space that is back isn't missing the next time, so an interruption must not leave it without its items.
    @Test("A Space comes back whole, even when the restore stops", arguments: [0, 1])
    func restoresWholeSpaces(stopAfter: Int) async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        try fixture.addItem("c", spaces: ["kitchen"])
        try fixture.addItem("d", spaces: ["kitchen"])
        let summary = try await fixture.backup().run()
        try fixture.addItem("a")
        try fixture.addItem("b", spaces: ["hall"])
        for id in ["c", "d"] {
            try fixture.remove("images/\(id).png")
            try fixture.remove("metadata/\(id).json")
        }
        for path in ["canvas/kitchen.json", "space-rules/kitchen.json"] { try fixture.remove(path) }
        try fixture.writeSpaces(["hall"])

        let plan = try await fixture.restore().plan(for: summary)
        let restore = fixture.restore()
        // Its own task, because stopping would also cancel the test.
        let stopped = Task {
            try await restore.restore(plan, itemIDs: ["c", "d"], spaceIDs: ["kitchen"], includesDetails: false) {
                if $0.completed == stopAfter { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await stopped.value }
        let isBack = fixture.read("spaces.json")?.contains("kitchen") == true
        #expect(isBack == (stopAfter > 0))
        #expect((fixture.json("metadata/a.json")?["spaceIds"] as? [String] == ["kitchen"]) == isBack)
        #expect((fixture.read("canvas/kitchen.json") != nil) == isBack)
        #expect((fixture.read("space-rules/kitchen.json") != nil) == isBack)

        let rest = try await fixture.restore().plan(for: summary)
        #expect(rest.items.count == 2 - stopAfter)
        try await fixture.restoreAll(summary)
        for id in ["a", "b", "c", "d"] {
            #expect((fixture.json("metadata/\(id).json")?["spaceIds"] as? [String])?.contains("kitchen") == true)
        }
        #expect(fixture.read("canvas/kitchen.json") != nil)
    }

    @Test("An item whose original is gone gets its place in a restored Space back")
    func restoresPlaceOfIncompleteItem() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.addItem("a")
        try fixture.remove("images/a.png")
        try fixture.writeSpaces(["hall"])
        try await fixture.restoreAll(summary)
        #expect(fixture.read("images/a.png") == "original a")
        #expect(fixture.json("metadata/a.json")?["spaceIds"] as? [String] == ["kitchen"])
    }

    @Test("A Space waits for items that are still arriving")
    func waitsForArrivingMembers() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.writeSpaces(["hall"])
        try fixture.remove("metadata/a.json")
        var access = LibraryFileAccess.library(isUsingiCloud: false)
        access.cloudPaths = { ["metadata/a.json"] }
        let restore = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        let plan = try await restore.plan(for: summary)
        #expect(plan.spaces.map(\.id) == ["kitchen"])
        await #expect(throws: LibraryBackupError.iCloudNotReady) {
            try await restore.restore(plan, itemIDs: [], spaceIDs: ["kitchen"], includesDetails: false)
        }
        #expect(fixture.read("spaces.json")?.contains("kitchen") == false)
    }

    @Test("A Spaces file with a damaged key is set aside")
    func setsAsideUndecodableSpaces() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        let text = try #require(fixture.read("spaces.json"))
        try fixture.write(text.replacingOccurrences(of: #""name":"Name hall""#, with: #""nbme":"Name hall""#), to: "spaces.json")
        try await fixture.restoreAll(summary)
        #expect(try await fixture.restore().plan(for: summary).isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: fixture.library.path)
        #expect(names.contains { $0.hasPrefix("spaces damaged") })
    }

    @Test("Spaces that are intact in a damaged list are kept")
    func keepsReadableSpaces() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        // "new" was added on another device after the backup, and "hall" was renamed.
        try fixture.writeSpaces(["kitchen", "hall", "new"])
        let text = try #require(fixture.read("spaces.json"))
        try fixture.write(
            text.replacingOccurrences(of: #""name":"Name kitchen""#, with: #""nbme":"Name kitchen""#)
                .replacingOccurrences(of: "Name hall", with: "Corridor"),
            to: "spaces.json")
        let plan = try await fixture.restore().plan(for: summary)
        _ = try await fixture.restore().restore(plan, itemIDs: [], spaceIDs: ["kitchen"], includesDetails: false)
        let spaces = fixture.json("spaces.json")?["spaces"] as? [[String: Any]]
        #expect(Set((spaces ?? []).compactMap { $0["name"] as? String }) == ["Name kitchen", "Corridor", "Name new"])
    }

    @Test("A damaged item leaves no comments behind")
    func leavesNoCommentsOfDamagedItem() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.write("ORIGINAL a", to: "images/a.png", in: fixture.backups.root)
        for path in ["images/a.png", "metadata/a.json", "comments/a_c1.json"] { try fixture.remove(path) }
        #expect(try await fixture.restoreAll(summary).failedItems == 1)
        #expect(fixture.read("comments/a_c1.json") == nil)
    }

    @Test("A damaged list doesn't make the next backup start over")
    func continuesFromOlderList() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        _ = try await fixture.backup().run(now: Self.day(0))
        try fixture.addItem("c")
        let second = try await fixture.backup().run(now: Self.day(1))
        try fixture.write("{ broken", to: "Backups/\(second.id).files.json", in: fixture.backups.root)
        let offline = CloudFiles(onlineOnly: ["a.png"], unreachable: ["a.png"])
        #expect(try await fixture.backup(access: offline.access).run(now: Self.day(2)).incompleteCount == 0)
    }

    @Test("A sidecar that can't be read is replaced")
    func replacesDamagedSidecar() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        try fixture.write("{ broken", to: "metadata/a.json")
        try await fixture.restoreAll(summary)
        #expect(fixture.json("metadata/a.json")?["imageContext"] as? String == "About a")
    }

    @Test("A library that can't be read isn't backed up as an empty one")
    func refusesUnavailableLibrary() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let first = try await fixture.backup().run(now: Self.day(0))
        try fixture.remove("images")
        await #expect(throws: LibraryBackupError.libraryUnavailable) {
            try await fixture.backup().run(now: Self.day(1))
        }
        try fixture.remove("metadata")
        try fixture.remove("spaces.json")
        await #expect(throws: LibraryBackupError.emptyLibrary) {
            try await fixture.backup().run(now: Self.day(1))
        }
        #expect(try fixture.backups.summaries() == [first])
        // Originals without their details aren't a library either.
        try fixture.write("original", to: "images/a.png")
        await #expect(throws: LibraryBackupError.libraryUnavailable) {
            try await fixture.backup().run(now: Self.day(1))
        }
    }

    @Test("Online-only originals are fetched, copied and made online-only again")
    func fetchesOnlineOnlyOriginals() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let cloud = CloudFiles(onlineOnly: ["a.png"], unreachable: [])
        let summary = try await fixture.backup(access: cloud.access).run()
        #expect(summary.itemCount == 2)
        // Twice, because iCloud often brings it back the first time.
        #expect(cloud.evicted == ["a.png", "a.png"])
        // The next backup has a copy already, so nothing is downloaded.
        _ = try await fixture.backup(access: cloud.access).run()
        #expect(cloud.downloads == ["a.png"])
    }

    @Test("An original that arrives while the backup is being stopped becomes online-only again")
    func evictsAfterStopping() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let cloud = CloudFiles(onlineOnly: ["a.png"], unreachable: ["a.png"])
        var access = cloud.access
        access.patience = { _ in .seconds(60) }
        access.download = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        let backup = fixture.backup(access: access)
        await #expect(throws: CancellationError.self) { try await Task { try await backup.run() }.value }
        #expect(cloud.evicted.first == "a.png")
    }

    @Test("An original that can't be fetched is reported and added next time")
    func reportsUnreachableOriginals() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let offline = CloudFiles(onlineOnly: ["a.png"], unreachable: ["a.png"])
        let first = try await fixture.backup(access: offline.access).run(now: Self.day(0))
        #expect(first.itemCount == 1)
        #expect(first.incompleteCount == 1)
        #expect(try await fixture.restore().plan(for: first).damagedCount == 0)
        let second = try await fixture.backup().run(now: Self.day(1))
        #expect(second.itemCount == 2)
        #expect(second.incompleteCount == 0)
    }

    @Test("Another device's backup in progress blocks this one until it expires")
    func respectsLock() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        try fixture.backups.prepare()
        try fixture.backups.lock(owner: "other", now: .now)
        await #expect(throws: LibraryBackupError.inUse) { try await fixture.backup().run() }
        try fixture.backups.lock(owner: "other", now: .now.addingTimeInterval(-BackupFolder.lockLifetime - 1))
        _ = try await fixture.backup().run()
    }

    @Test("A location inside the library is refused")
    func refusesLibraryAsLocation() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let backup = LibraryBackup(
            library: fixture.library, isUsingiCloud: false,
            destination: .locate(in: fixture.library), device: "Test", owner: "this")
        await #expect(throws: LibraryBackupError.locationInLibrary) { try await backup.run() }
    }

    @Test("Old backups thin out to the latest and the fullest of each month")
    func expiresOldBackups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12))!
        func backup(_ daysAgo: Double, items: Int = 5, owner: String = "a") -> BackupSummary {
            let date = now.addingTimeInterval(-daysAgo * 86_400)
            return BackupSummary(id: "\(owner)\(Int(daysAgo * 10))", createdAt: date, checkedAt: date, device: "",
                                 owner: owner, itemCount: items, spaceCount: 0, incompleteCount: 0)
        }
        // 40, 45 and 50 days ago are in November. 45 has the most items.
        let backups = [backup(0), backup(0.1), backup(1), backup(40), backup(45, items: 9), backup(50), backup(80), backup(400)]
        #expect(Set(BackupFolder.expired(backups, now: now, calendar: calendar).map(\.id)) == ["a500", "a4000"])
        // The last two stay, however old they are, for each device.
        let old = [backup(900), backup(901), backup(1300), backup(900, owner: "b"), backup(901, owner: "b")]
        #expect(BackupFolder.expired(old, now: now, calendar: calendar).map(\.id) == ["a13000"])
        // One backup made with a clock that was years ahead doesn't expire the others.
        let ahead = now.addingTimeInterval(900 * 86_400)
        var wrong = backup(-900)
        wrong.checkedAt = ahead
        #expect(BackupFolder.expired([wrong, backup(0), backup(1), backup(2)], now: ahead, calendar: calendar).isEmpty)
        // One that still matched the library yesterday isn't old.
        var checked = backup(500)
        checked.checkedAt = now.addingTimeInterval(-86_400)
        #expect(BackupFolder.expired([backup(0), backup(0.1), checked], now: now, calendar: calendar).isEmpty)
    }

    @Test("Removing an old backup keeps copies that others need and files that aren't Snapwell's")
    func prunesOnlyUnneededCopies() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        _ = try await fixture.backup().run(now: Self.day(-500))
        try fixture.write("mine", to: "images/holiday.png", in: fixture.backups.root)
        try fixture.remove("images/a.png")
        try fixture.remove("metadata/a.json")
        let second = try await fixture.backup().run(now: Self.day(-1))
        // The last two backups always stay.
        #expect(fixture.read("images/a.png", in: fixture.backups.root) == "original a")
        try fixture.addItem("c")
        let latest = try await fixture.backup().run(now: Self.day(0))
        #expect(try fixture.backups.summaries() == [latest, second])
        #expect(fixture.read("images/a.png", in: fixture.backups.root) == nil)
        #expect(fixture.read("images/b.png", in: fixture.backups.root) == "original b")
        #expect(fixture.read("images/holiday.png", in: fixture.backups.root) == "mine")
    }

    @Test("Another device's library in the same folder doesn't remove this one's backup")
    func sharesFolder() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let mine = try await fixture.backup().run(now: Self.day(0))
        for name in ["images", "metadata", "thumbnails"] { try fixture.remove(name) }
        try fixture.addItem("theirs")
        for day in 1...3 {
            try fixture.addItem("theirs\(day)")
            _ = try await fixture.backup(owner: "other").run(now: Self.day(Double(day) * 200))
        }
        #expect(try fixture.backups.summaries().contains(mine))
        let result = try await fixture.restoreAll(mine)
        #expect(result == RestoreResult(restoredItems: 2))
    }

    @Test("A library that disappears during a backup isn't saved as a smaller one")
    func noticesDisappearingLibrary() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let library = fixture.library
        var access = LibraryFileAccess.library(isUsingiCloud: false)
        access.state = { url in
            if url.lastPathComponent == "a.png" { try? FileManager.default.removeItem(at: library) }
            return ICloudFile.downloadState(of: url, isUsingiCloud: false)
        }
        let backup = fixture.backup(access: access)
        await #expect(throws: LibraryBackupError.libraryUnavailable) { try await backup.run() }
        #expect(try fixture.backups.summaries().isEmpty)
    }

    @Test("Items that iCloud knows but hasn't listed yet aren't restored over")
    func leavesArrivingItems() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        for name in ["images", "metadata", "comments"] { try fixture.remove(name) }
        var access = LibraryFileAccess.library(isUsingiCloud: false)
        access.cloudPaths = { ["images/a.png", "metadata/a.json", "comments/a_c1.json"] }
        let restore = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        let plan = try await restore.plan(for: summary)
        #expect(plan.items.map(\.id) == ["b"])
        #expect(plan.details.isEmpty)
        // They are also left alone when they show up after the list was made.
        let earlier = try await fixture.restore().plan(for: summary)
        #expect(earlier.items.count == 2)
        let result = try await restore.restore(earlier, itemIDs: ["a", "b"], spaceIDs: [], includesDetails: true)
        #expect(result.restoredItems == 1)
        #expect(fixture.read("metadata/a.json") == nil)

        // Details that are on their way count, even if the original isn't known yet.
        access.cloudPaths = { ["metadata/a.json"] }
        let partly = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        #expect(try await !partly.plan(for: summary).items.map(\.id).contains("a"))
        access.cloudPaths = { nil }
        let unanswered = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        await #expect(throws: LibraryBackupError.iCloudNotReady) { try await unanswered.plan(for: summary) }

        access.cloudPaths = { ["spaces.json"] }
        try fixture.remove("spaces.json")
        let waiting = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        await #expect(throws: LibraryBackupError.spacesNotDownloaded) { try await waiting.plan(for: summary) }
    }

    @Test("An empty iCloud list needs an empty library and the user's agreement")
    func handlesEmptyICloudList() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        var access = LibraryFileAccess.library(isUsingiCloud: false)
        access.cloudPaths = { [] }
        let restore = LibraryRestore(library: fixture.library, isUsingiCloud: true, source: fixture.backups, access: access)
        await #expect(throws: LibraryBackupError.iCloudNotReady) { try await restore.plan(for: summary) }
        try fixture.remove("metadata")
        await #expect(throws: LibraryBackupError.iCloudNotReady) { try await restore.plan(for: summary) }

        for name in ["images", "thumbnails", "comments", "canvas", "space-rules", "spaces.json"] { try fixture.remove(name) }
        let plan = try await restore.plan(for: summary)
        #expect(plan.isLibraryEmpty)
        #expect(plan.items.count == 2)
        // It wasn't empty when this list was made, so nobody was asked.
        let earlier = try await fixture.restore().plan(for: summary)
        #expect(!earlier.isLibraryEmpty)
        await #expect(throws: LibraryBackupError.iCloudNotReady) {
            try await restore.restore(earlier, itemIDs: ["a"], spaceIDs: [], includesDetails: false)
        }
        #expect(try await restore.restore(plan, itemIDs: ["a", "b"], spaceIDs: [], includesDetails: false).restoredItems == 2)

        // Only the originals are left, for example after a restore that stopped at the first item.
        try fixture.remove("metadata")
        access.cloudPaths = { ["images/a.png", "images/b.png"] }
        let rest = LibraryRestore(library: fixture.library, isUsingiCloud: true, source: fixture.backups, access: access)
        #expect(try await rest.plan(for: summary).items.count == 2)
    }

    @Test("A backup whose summary hasn't arrived yet keeps its copies")
    func keepsArrivingBackup() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let theirs = try await fixture.backup(owner: "other").run(now: Self.day(0))
        let summary = fixture.backups.indexFolder.appendingPathComponent("\(theirs.id).json")
        try FileManager.default.removeItem(at: summary)
        try fixture.remove("images/a.png")
        try fixture.remove("metadata/a.json")
        _ = try await fixture.backup().run(now: Self.day(1))
        #expect(fixture.read("images/a.png", in: fixture.backups.root) == "original a")
        try fixture.backups.save(theirs)
        #expect(try await fixture.restoreAll(theirs).restoredItems == 1)
    }

    @Test("A damaged copy is noticed within 30 days and repaired for every backup", arguments: [1, 7])
    func repairsSilentDamage(interval: Int) async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let first = try await fixture.backup().run(now: Self.day(0))
        try fixture.write("ORIGINAL a", to: "images/a.png", in: fixture.backups.root)
        for day in stride(from: interval, through: 35, by: interval) { _ = try await fixture.backup().run(now: Self.day(Double(day))) }
        #expect(fixture.read("images/a.png", in: fixture.backups.root) == "original a")
        try fixture.remove("images/a.png")
        #expect(try await fixture.restoreAll(first).restoredItems == 1)
    }

    @Test("A device doesn't remove another one's lock")
    func keepsOthersLock() throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        try fixture.backups.prepare()
        try fixture.backups.lock(owner: "other", now: .now)
        fixture.backups.unlock(owner: "this")
        #expect(throws: LibraryBackupError.inUse) { try fixture.backups.lock(owner: "this", now: .now) }
    }

    @Test("An unplugged drive isn't reported as damaged copies")
    func noticesUnpluggedDrive() async throws {
        let fixture = try fullLibrary()
        defer { fixture.clean() }
        let summary = try await fixture.backup().run()
        for name in ["images", "metadata"] { try fixture.remove(name) }
        var access = LibraryFileAccess.library(isUsingiCloud: false)
        let drive = fixture.drive, unplugged = fixture.root.appendingPathComponent("Unplugged")
        access.cloudPaths = {
            // Right after the backup's list was read.
            try? FileManager.default.moveItem(at: drive, to: unplugged)
            return []
        }
        let interrupted = LibraryRestore(
            library: fixture.library, isUsingiCloud: false, source: fixture.backups, access: access)
        await #expect(throws: LibraryBackupError.locationUnavailable) { try await interrupted.plan(for: summary) }
        try FileManager.default.moveItem(at: unplugged, to: drive)
        let plan = try await fixture.restore().plan(for: summary)
        try FileManager.default.removeItem(at: fixture.drive)
        await #expect(throws: LibraryBackupError.locationUnavailable) {
            try await fixture.restore().restore(plan, itemIDs: ["a", "b"], spaceIDs: [], includesDetails: false)
        }
    }

    @Test("Paths that lead out of the folder are ignored")
    func refusesUnsafePaths() {
        for path in ["../a.png", "images/../../a", "/etc/passwd", "images/.hidden", "a/b/c", ""] {
            #expect(!BackupFolder.isSafe(path))
        }
        #expect(BackupFolder.isSafe("images/a.png"))
        #expect(BackupFolder.isSafe("spaces.json"))
    }
}

/// Files that pretend to be only in iCloud until they are asked for.
private final class CloudFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var onlineOnly: Set<String>
    private let unreachable: Set<String>
    private(set) var downloads: [String] = []
    private(set) var evicted: [String] = []

    init(onlineOnly: Set<String>, unreachable: Set<String>) {
        self.onlineOnly = onlineOnly
        self.unreachable = unreachable
    }

    var access: LibraryFileAccess {
        LibraryFileAccess(
            state: { url in self.lock.withLock { self.onlineOnly.contains(url.lastPathComponent) } ? .downloading
                : ICloudFile.downloadState(of: url, isUsingiCloud: false) },
            download: { url in
                self.lock.withLock {
                    let name = url.lastPathComponent
                    guard !self.unreachable.contains(name), self.onlineOnly.remove(name) != nil else { return }
                    self.downloads.append(name)
                }
            },
            evict: { url in
                self.lock.withLock {
                    self.onlineOnly.insert(url.lastPathComponent)
                    self.evicted.append(url.lastPathComponent)
                }
            },
            evictsAgainAfter: .milliseconds(20),
            pollInterval: .milliseconds(5), patience: { _ in .milliseconds(20) }
        )
    }
}
