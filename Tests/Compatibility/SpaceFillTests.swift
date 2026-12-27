import Foundation
import SwiftData
import Testing
@testable import Snapwell

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let analyzed = Date(timeIntervalSince1970: 1_700_000_000)

private func entry(
    _ status: SpaceFillEntry.Status, _ revision: String? = nil, at: TimeInterval = 1_700_000_100
) -> SpaceFillEntry {
    SpaceFillEntry(status: status, revision: revision, at: at)
}

private func item(_ id: String = "a", isMember: Bool, analyzedAt: Date? = analyzed) -> SpaceFillPlan.Item {
    SpaceFillPlan.Item(id: id, isMember: isMember, analyzedAt: analyzedAt)
}

struct SpaceFillPlanTests {
    @Test("Only undecided items and Snapwell's own additions are checked")
    func needsCheck() {
        func check(_ isMember: Bool, _ entry: SpaceFillEntry?) -> Bool {
            SpaceFillPlan.needsCheck(item(isMember: isMember), entry: entry, revision: "new")
        }
        #expect(check(false, nil))
        #expect(!check(true, nil), "Someone put it there")
        #expect(check(true, entry(.added, "old")))
        #expect(!check(true, entry(.added, "new")))
        #expect(!check(false, entry(.added, "old")), "Someone took it out")
        #expect(check(false, entry(.noMatch, "old")))
        #expect(!check(false, entry(.noMatch, "new")))
        #expect(!check(true, entry(.noMatch, "old")))
        #expect(check(false, entry(.possible, "old")))
        #expect(!check(false, entry(.possible, "new")))
        #expect(!check(true, entry(.possible, "old")), "Someone put it there")
        #expect(!check(true, entry(.kept)))
        #expect(!check(false, entry(.removed)))
        #expect(!SpaceFillPlan.needsCheck(item(isMember: false, analyzedAt: nil), entry: nil, revision: "new"))
    }

    @Test("A new analysis gets another check")
    func analyzedAgain() {
        let again = item(isMember: false, analyzedAt: start)
        #expect(SpaceFillPlan.needsCheck(again, entry: entry(.noMatch, "new"), revision: "new"))
    }

    @Test("Another device gets time to do its own work, unless its clock is far ahead")
    func dueDate() {
        func due(_ analyzedAt: Date) -> Date {
            SpaceFillPlan.dueDate(
                for: item(isMember: false, analyzedAt: analyzedAt), rule: SpaceFillRule(),
                lastDecisionElsewhere: nil, now: start
            )
        }
        #expect(due(analyzed) < start)
        #expect(due(start) == start.addingTimeInterval(600))
        #expect(due(start.addingTimeInterval(100_000)) == start)
    }

    @Test("A person's choice wins over a later decision, and the latest choice wins")
    func newest() {
        let removed = entry(.removed, at: 10)
        #expect(SpaceFillRecord.newest(entry(.noMatch, at: 20), removed) == removed)
        #expect(SpaceFillRecord.newest(removed, entry(.added, at: 20)) == removed)
        #expect(SpaceFillRecord.newest(removed, entry(.kept, at: 20)).status == .kept)
        #expect(SpaceFillRecord.newest(entry(.added, at: 10), entry(.noMatch, at: 20)).status == .noMatch)
    }
}

struct SpaceFillFileTests {
    @Test("Merging keeps the newest rule, the newest entries and unknown fields")
    func merge() throws {
        let saved = Data("""
        {"version":1,"text":"new","isOn":true,"editedAt":20,"future":"x",
         "items":{"a":{"status":"added","rule":"r","at":10,"extra":1},"b":{"status":"removed","at":30}}}
        """.utf8)
        let mine = SpaceFillRecord(
            rule: SpaceFillRule(text: "old", isOn: false, editedAt: 10),
            entries: ["a": entry(.noMatch, "s", at: 15), "b": entry(.kept, at: 5), "c": entry(.kept, at: 1)]
        )
        let data = try SpaceFillFile.merging(mine, into: saved)
        let merged = try #require(SpaceFillFile.decode(data))
        #expect(merged.rule == SpaceFillRule(text: "new", isOn: true, editedAt: 20))
        #expect(merged.entries["a"] == entry(.noMatch, "s", at: 15))
        #expect(merged.entries["b"]?.status == .removed)
        #expect(merged.entries["c"]?.status == .kept)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["future"] as? String == "x")
        #expect((json["items"] as? [String: [String: Any]])?["a"]?["extra"] as? Int == 1)
    }

    @Test("A damaged file is never replaced")
    @MainActor func damaged() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("space-rules/s.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("oops".utf8).write(to: file)
        let files = SpaceFillFiles(root: root, isUsingiCloud: false)
        #expect(files.read(spaceId: "s") == .unreadable)
        #expect(!files.write(SpaceFillRecord(), spaceId: "s", queuedAt: .distantPast))
        #expect(try Data(contentsOf: file) == Data("oops".utf8))
    }

    @Test("A rule changed while its file is only in iCloud is kept and merged later")
    @MainActor func placeholder() throws {
        let root = try temporaryRoot()
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: root.lastPathComponent)
        }
        let folder = root.appendingPathComponent("space-rules")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let placeholder = folder.appendingPathComponent(".s.json.icloud")
        try Data().write(to: placeholder)
        let library = { @MainActor in SpaceFillFiles(root: root, isUsingiCloud: true, downloadRequester: NoDownloads()) }

        let store = SpaceFillStore(library: library, defaults: defaults)
        store.load("s")
        #expect(!store.readable.contains("s"))
        store.setRule(text: "Cats", isOn: true, for: "s")
        #expect(store.hasUnsavedChanges)

        // The app quits, and the file arrives with a decision from another device.
        try FileManager.default.removeItem(at: placeholder)
        let theirs = SpaceFillRecord(entries: ["a": entry(.removed)])
        try SpaceFillFile.merging(theirs, into: nil).write(to: folder.appendingPathComponent("s.json"))
        let relaunched = SpaceFillStore(library: library, defaults: defaults)
        relaunched.saveUnsavedChanges()
        #expect(!relaunched.hasUnsavedChanges)
        #expect(relaunched.rule(for: "s").text == "Cats")
        #expect(relaunched.records["s"]?.entries["a"]?.status == .removed)
    }

    @Test("A first file waits, in case iCloud hasn't listed an existing one")
    @MainActor func unlisted() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = SpaceFillFiles(root: root, isUsingiCloud: true, downloadRequester: NoDownloads())
        #expect(!files.write(SpaceFillRecord(), spaceId: "s", queuedAt: start, now: start + 10))
        #expect(files.write(SpaceFillRecord(), spaceId: "s", queuedAt: start, now: start + 61))
    }
}

struct SpaceFillComparisonTests {
    private func library(_ extra: [SpaceFillComparison.Item]) -> [SpaceFillComparison.Item] {
        extra + (0..<120).map { SpaceFillComparison.Item(id: "\($0)", summary: "Chart", tags: ["Dashboard"], description: "") }
    }

    @Test("An item with the description's own words needs no comparison, unless it has something that's ruled out")
    func trustedItems() {
        let library = library([
            .init(id: "cat", summary: "Cat", tags: ["Animal"], description: "A sleeping cat"),
            .init(id: "dark", summary: "Cat", tags: ["Animal"], description: "A cat app in dark mode"),
        ])
        func trusted(_ description: String) -> Set<String> {
            SpaceFillComparison.trusted(SpaceFillComparison.wordScores(description: description, library: library))
        }
        #expect(trusted("Cats") == ["cat", "dark"])
        #expect(trusted("Cats, no dark mode") == ["cat"])
        #expect(trusted("").isEmpty)
    }

    @Test("A library that is still syncing doesn't let more items in")
    func partialLibrary() {
        let houses = (0..<12).map {
            SpaceFillComparison.Item(id: "house-\($0)", summary: "House", tags: ["Facade"], description: "")
        }
        let odd = (0..<2).map {
            SpaceFillComparison.Item(id: "odd-\($0)", summary: "Console", tags: ["Knobs", "Dials", "Metal"], description: "")
        }
        let accepted = Set((houses + odd).map(\.id))
        func keep(_ items: [SpaceFillComparison.Item]) -> Set<String> {
            SpaceFillComparison.keep(accepted: accepted, description: "Qwxz", library: items)
        }
        #expect(keep(library(houses + odd)) == Set(houses.map(\.id)))
        #expect(keep(library(odd)).isEmpty)
        #expect(keep(odd).isEmpty)
        #expect(keep(houses + odd) == accepted, "A small library takes everything the AI accepts")
    }

    @Test("A few accepted items are all kept")
    func fewAccepted() {
        let library = library([.init(id: "map", summary: "Map", tags: [], description: "")])
        #expect(SpaceFillComparison.keep(accepted: ["map"], description: "Qwxz", library: library) == ["map"])
    }
}

struct SpaceMatcherTests {
    private func candidate(_ id: String, length: Int = 100) -> SpaceMatchCandidate {
        SpaceMatchCandidate(
            id: id, isVideo: false, summary: "Room", patterns: ["Wood"], description: String(repeating: "x", count: length)
        )
    }

    @Test("Requests stay within both limits and keep every item")
    func batches() {
        let limits = SpaceMatcher.Limits(items: 3, characters: 1000, descriptionCharacters: 500, ruleCharacters: 100)
        let candidates = [100, 100, 100, 100, 480, 480, 5000].enumerated().map { candidate("\($0)", length: $1) }
        let batches = SpaceMatcher.batches(candidates, limits: limits)
        #expect(batches.map(\.count) == [3, 2, 1, 1])
        #expect(batches.flatMap { $0 } == candidates)
        #expect(SpaceMatcher.batches([], limits: limits).isEmpty)
    }

    @Test("Unknown, missing and contradicting decisions are left out")
    func parse() {
        let candidates = ["a", "b", "c"].map { candidate($0) }
        let answer = """
        ```json
        {"decisions":[{"item":1,"fits":true},{"item":2,"fits":true},{"item":2,"fits":false},{"item":9,"fits":true}]}
        ```
        """
        #expect(SpaceMatcher.parse(answer, candidates: candidates) == ["a": true])
        #expect(SpaceMatcher.parse("I can't do that", candidates: candidates) == nil)
        #expect(SpaceMatcher.parse(#"{"decisions":[]}"#, candidates: candidates) == nil)
    }

    @Test("Each provider gets the rule and the analysis, with the key only in a header", arguments: [
        AIProvider.openai, .anthropic, .gemini, .openrouter,
    ])
    func request(provider: AIProvider) throws {
        let prompt = try SpaceMatcher.userPrompt(rule: "Warm rooms", candidates: [candidate("secret-id")], limits: .cloud)
        #expect(prompt.contains("Warm rooms"))
        #expect(!prompt.contains("secret-id"))
        let request = try SpaceMatcher.request(provider: provider, model: "test-model", apiKey: "fake-test-key", prompt: prompt)
        let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
        #expect(body.contains("Warm rooms"))
        #expect(!body.contains("fake-test-key"))
        #expect(!body.contains(#"\"fits\": true"#), "Small models copy an example answer")
        #expect(request.url?.absoluteString.contains("fake-test-key") == false)
        #expect(request.allHTTPHeaderFields?.values.contains { $0.contains("fake-test-key") } == true)
    }
}

@MainActor
struct SpaceFillerTests {
    /// Stands in for the AI, the clock and the library.
    @MainActor
    private final class Fixture {
        let root: URL
        let context: ModelContext
        let space = Space(id: "space", name: "Cats", order: 0)
        let defaults: UserDefaults
        var now = start
        var fits: Set<String> = []
        var asked: [[String]] = []
        var failure: Error?
        /// Items that the provider refuses to answer for.
        var refused: Set<String> = []
        var isUsingiCloud = false
        var provider = AIProvider.openai
        var isProviderReady = true
        var whileAsking: () -> Void = {}
        private(set) var filler: SpaceFiller!

        init() throws {
            root = try temporaryRoot()
            defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
            context = ModelContext(try TestContainer.create())
            context.insert(space)
            relaunch()
        }

        func relaunch() {
            let root = root
            let isUsingiCloud = isUsingiCloud
            filler = SpaceFiller(
                store: SpaceFillStore(
                    library: {
                        SpaceFillFiles(root: root, isUsingiCloud: isUsingiCloud, downloadRequester: NoDownloads())
                    }, defaults: defaults
                ),
                defaults: defaults, delay: .zero, now: { [unowned self] in now },
                matcher: { [unowned self] _, candidates, _ in
                    if let failure { throw failure }
                    asked.append(candidates.map(\.id))
                    whileAsking()
                    if candidates.contains(where: { refused.contains($0.id) }) {
                        throw AIAnalysisService.AnalysisError.invalidResponse
                    }
                    return Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, fits.contains($0.id)) })
                }
            )
        }

        @discardableResult
        func add(
            _ id: String, inSpace: Bool = false, analyzedAt: Date? = analyzed, tags: [String] = []
        ) -> MediaItem {
            // Edits to an item without files are dropped, because another device deleted it.
            try? Data().write(to: root.appendingPathComponent("images/\(id).png"))
            let item = MediaItem(id: id, mediaType: .image, filename: "\(id).png", width: 1, height: 1)
            context.insert(item)
            if let analyzedAt {
                item.analysisResult = AnalysisResult(
                    imageContext: "About \(id)", imageSummary: id,
                    patterns: tags.map { PatternTag(name: $0, confidence: 1) }, analyzedAt: analyzedAt,
                    provider: "test", model: "test"
                )
            }
            if inSpace { item.addSpace(space) }
            return item
        }

        /// Houses that have words in common, and other items that don't.
        func addLibrary() {
            for index in 0..<6 { add("house-\(index)", tags: ["House", "Facade", "Brick"]) }
            for index in 0..<114 { add("screen-\(index)", tags: ["Dashboard"]) }
        }

        func run() async {
            let root = root
            let provider = provider
            let isProviderReady = isProviderReady
            filler.update(SpaceFiller.Library(
                context: context,
                provider: {
                    isProviderReady ? SpaceMatchProvider(provider: provider, storedModel: "test", apiKey: "") : nil
                },
                providerAdvice: { "Turn it on" },
                saveMembership: {
                    SidecarWriteService.writeSpaceMembership(for: $0, previous: $1, rootURL: root, isUsingiCloud: false)
                }
            ))
            await filler.waitUntilIdle()
        }

        func describe(_ text: String, isOn: Bool = true) async {
            filler.setRule(text: text, isOn: isOn, for: space.id)
            await run()
        }

        var members: Set<String> { Set(space.items.map(\.id)) }

        func close() {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: root.lastPathComponent)
        }
    }

    @Test("A Space without a description is never touched")
    func offByDefault() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("a")
        fixture.fits = ["a"]
        await fixture.run()
        #expect(fixture.asked.isEmpty)
        #expect(fixture.members.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("space-rules").path))
    }

    @Test("A description fills the Space from the library and saves both files")
    func fillsFromLibrary() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for id in ["cat", "dog", "mine"] { fixture.add(id, inSpace: id == "mine") }
        fixture.add("new", analyzedAt: nil)
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        #expect(fixture.members == ["cat", "mine"])
        #expect(Set(fixture.asked.flatMap { $0 }) == ["cat", "dog"])
        let sidecar = try Data(contentsOf: fixture.root.appendingPathComponent("metadata/cat.json"))
        #expect(String(decoding: sidecar, as: UTF8.self).contains(fixture.space.id))
        let saved = try Data(contentsOf: fixture.root.appendingPathComponent("space-rules/space.json"))
        #expect(SpaceFillFile.decode(saved)?.entries["cat"]?.status == .added)

        await fixture.run()
        #expect(fixture.asked.count == 1, "Nothing is checked twice")
    }

    @Test("An import is checked as soon as this device has analyzed it")
    func newImport() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await fixture.describe("Cats")
        fixture.fits = ["cat"]
        fixture.add("cat", analyzedAt: fixture.now)
        await fixture.run()
        #expect(fixture.asked.isEmpty, "Another device may be checking it")
        fixture.filler.itemAnalyzed("cat")
        await fixture.filler.waitUntilIdle()
        #expect(fixture.members == ["cat"])
    }

    @Test("Another device's import is checked if that device doesn't")
    func abandonedImport() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        await fixture.describe("Cats")
        fixture.fits = ["cat"]
        fixture.add("cat", analyzedAt: fixture.now)
        await fixture.run()
        #expect(fixture.members.isEmpty)
        fixture.now += 601
        await fixture.run()
        #expect(fixture.members == ["cat"])
    }

    @Test("A new description takes out only what Snapwell added")
    func newDescription() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        for id in ["cat", "dog", "mine"] { fixture.add(id, inSpace: id == "mine") }
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        fixture.fits = ["dog"]
        fixture.now += 60
        await fixture.describe("Dogs")
        #expect(fixture.members == ["dog", "mine"])
    }

    @Test("An item someone removes stays out, also after a new description")
    func removedStaysOut() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cat = fixture.add("cat")
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        cat.removeSpace(id: fixture.space.id)
        fixture.filler.membershipEdited("cat", from: ["space"], to: [])
        #expect(fixture.filler.store.records["space"]?.entries["cat"]?.status == .removed)
        await fixture.describe("All cats")
        #expect(fixture.members.isEmpty)
    }

    @Test("An item that was there first and is removed stays out after a relaunch")
    func removedEarlierItem() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cat = fixture.add("cat", inSpace: true)
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        cat.removeSpace(id: fixture.space.id)
        fixture.filler.membershipEdited("cat", from: ["space"], to: [])
        fixture.relaunch()
        await fixture.describe("All cats")
        #expect(fixture.members.isEmpty)
        #expect(fixture.asked.isEmpty)
    }

    @Test("An item someone adds again is theirs, so a new description leaves it")
    func addedAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("cat")
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        fixture.filler.membershipEdited("cat", from: ["space"], to: [])
        fixture.filler.membershipEdited("cat", from: [], to: ["space"])
        fixture.fits = []
        await fixture.describe("Dogs")
        #expect(fixture.members == ["cat"])
    }

    @Test("Item files that arrive after the rule file don't count as edits")
    func lateItemFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cat = fixture.add("cat")
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        // As on another device that has the rule file, but not yet the item's.
        cat.removeSpace(id: fixture.space.id)
        fixture.now += 100_000
        await fixture.run()
        #expect(fixture.filler.store.records["space"]?.entries["cat"]?.status == .added)
        cat.addSpace(fixture.space)
        fixture.fits = []
        await fixture.describe("Dogs")
        #expect(fixture.members.isEmpty)
    }

    @Test("One item that the provider can't answer for doesn't hold up the others, and isn't asked about forever")
    func refusedItem() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let ids = (0..<8).map { "item-\($0)" }
        for id in ids { fixture.add(id) }
        fixture.fits = Set(ids)
        fixture.refused = ["item-3", "item-4"]
        await fixture.describe("Everything")
        #expect(fixture.members == Set(ids).subtracting(["item-3", "item-4"]))
        #expect(fixture.filler.problem == nil)
        let requests = fixture.asked.count
        fixture.now += 100_000
        await fixture.run()
        #expect(fixture.asked.count == requests)
    }

    @Test("A provider that never answers is given up on after a few requests")
    func nothingWorks() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let ids = (0..<100).map { "item-\($0)" }
        for id in ids { fixture.add(id) }
        fixture.refused = Set(ids)
        await fixture.describe("Everything")
        #expect(fixture.asked.count <= 30)
        #expect(fixture.filler.problem != nil)
    }

    @Test("A cloud provider gets several requests at once, the likeliest items first")
    func likeliestFirst() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.addLibrary()
        let houses = Set((0..<6).map { "house-\($0)" })
        fixture.fits = houses
        await fixture.describe("House")
        #expect(fixture.asked.count == 6)
        #expect(fixture.asked.first.map { houses.isSubset(of: $0) } == true)
        #expect(fixture.members == houses)
    }

    @Test("On the device, accepted items with nothing in common with the others stay out")
    func onDevice() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.provider = .ollama
        fixture.addLibrary()
        let houses = Set((0..<6).map { "house-\($0)" })
        fixture.fits = houses.union(["screen-1", "screen-2"])
        fixture.whileAsking = { [unowned fixture] in
            #expect(fixture.members.isEmpty, "The comparison needs every answer first")
        }
        await fixture.describe("Qwxz")
        #expect(fixture.asked.count == 120, "One item per request")
        #expect(fixture.members == houses)
        #expect(fixture.filler.store.records["space"]?.entries["screen-1"]?.status == .possible)

        // Later imports are compared with everything that was accepted.
        fixture.whileAsking = {}
        let file = fixture.root.appendingPathComponent("space-rules/space.json")
        let saved = try Data(contentsOf: file)
        fixture.relaunch()
        await fixture.run()
        #expect(try Data(contentsOf: file) == saved, "Comparing again without a change saves nothing")
        fixture.fits.formUnion(["house-new", "screen-new"])
        for (id, tag) in [("house-new", "House"), ("screen-new", "Dashboard")] {
            fixture.add(id, analyzedAt: fixture.now, tags: [tag, "Facade", "Brick"].filter { tag == "House" || $0 == tag })
            fixture.filler.itemAnalyzed(id)
        }
        await fixture.filler.waitUntilIdle()
        #expect(fixture.members == houses.union(["house-new"]))
        #expect(fixture.asked.count == 122)
    }

    @Test("On the device, work that was cut off continues, and is compared at the end")
    func onDeviceContinues() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.provider = .ollama
        fixture.addLibrary()
        let houses = Set((0..<6).map { "house-\($0)" })
        fixture.fits = houses.union(["screen-1"])
        fixture.whileAsking = { [unowned fixture] in
            if fixture.asked.count == 60 { fixture.failure = URLError(.notConnectedToInternet) }
        }
        await fixture.describe("Qwxz")
        #expect(fixture.asked.count == 60)
        #expect(fixture.members.isEmpty)
        fixture.whileAsking = {}
        fixture.failure = nil
        fixture.relaunch()
        await fixture.run()
        #expect(fixture.asked.count == 120, "Answers from before are kept")
        #expect(fixture.members == houses)
    }

    @Test("On the device, a new description also compares what an earlier one added")
    func onDeviceNewDescription() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.addLibrary()
        let houses = Set((0..<6).map { "house-\($0)" })
        fixture.fits = houses.union(["screen-1"])
        await fixture.describe("Everything")
        #expect(fixture.members == fixture.fits)
        fixture.provider = .ollama
        fixture.now += 1
        await fixture.describe("Qwxz")
        #expect(fixture.members == houses)
        let entries = fixture.filler.store.records["space"]?.entries
        #expect(entries?["house-0"]?.status == .added)
        #expect(entries?["house-0"]?.isUncompared == false)
        #expect(entries?["screen-1"]?.status == .possible)
    }

    @Test("On a new device, nothing is filled before iCloud had time to list the rule file")
    func unlistedRule() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.isUsingiCloud = true
        fixture.relaunch()
        fixture.add("cat")
        fixture.fits = ["cat"]
        await fixture.describe("Cats")
        #expect(fixture.asked.isEmpty)
        fixture.filler.membershipEdited("mine", from: ["other"], to: [])
        #expect(fixture.filler.store.records["other"]?.entries["mine"]?.status == .removed)
        let theirs = SpaceFillRecord(entries: ["cat": entry(.removed)])
        let file = fixture.root.appendingPathComponent("space-rules/space.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SpaceFillFile.merging(theirs, into: nil).write(to: file)
        fixture.now += 61
        await fixture.run()
        #expect(fixture.asked.isEmpty)
        #expect(fixture.members.isEmpty)
    }

    @Test("Without an AI provider the Space says why it's empty, and fills once there is one")
    func missingProvider() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("cat")
        fixture.add("dog")
        func state() -> SpaceFillEmptyState? { SpaceFillEmptyState("space", filler: fixture.filler) }
        #expect(state() == nil)
        fixture.isProviderReady = false
        await fixture.describe("Birds")
        #expect(state() == .stopped("Turn it on"))
        fixture.isProviderReady = true
        fixture.whileAsking = { [unowned fixture] in
            #expect(SpaceFillEmptyState("space", filler: fixture.filler) == .checking(SpaceFiller.Progress(checked: 0, total: 2)))
        }
        await fixture.run()
        #expect(state() == .noMatches)
        #expect(fixture.asked.count == 1)
    }

    @Test("Turning it off keeps the items and stops checking")
    func turnedOff() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("cat")
        fixture.fits = ["cat", "late"]
        await fixture.describe("Cats")
        await fixture.describe("Cats", isOn: false)
        fixture.add("late")
        fixture.filler.itemAnalyzed("late")
        await fixture.filler.waitUntilIdle()
        #expect(fixture.members == ["cat"])
        #expect(fixture.asked.count == 1)
    }

    @Test("An answer for an earlier description is thrown away")
    func changedWhileAsking() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("cat")
        fixture.fits = ["cat"]
        fixture.whileAsking = { [unowned fixture] in
            fixture.whileAsking = {}
            fixture.now += 1
            fixture.filler.setRule(text: "Dogs", isOn: true, for: fixture.space.id)
        }
        await fixture.describe("Cats")
        #expect(fixture.asked.count == 2)
        #expect(fixture.filler.store.records["space"]?.entries["cat"]?.revision == fixture.filler.store.rule(for: "space").revision)
    }

    @Test("A deleted Space stops the work")
    func deletedWhileAsking() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let cat = fixture.add("cat")
        fixture.fits = ["cat"]
        fixture.whileAsking = { [unowned fixture] in
            fixture.context.delete(fixture.space)
            fixture.context.saveOrLog()
        }
        await fixture.describe("Cats")
        #expect(cat.spaces.isEmpty)
    }

    @Test("A failure is shown, and the work continues after a relaunch without waiting")
    func failure() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.add("cat")
        fixture.fits = ["cat"]
        fixture.failure = URLError(.notConnectedToInternet)
        await fixture.describe("Cats")
        #expect(fixture.filler.problem != nil)
        #expect(fixture.filler.progress.isEmpty)
        fixture.failure = nil
        fixture.relaunch()
        await fixture.run()
        #expect(fixture.filler.problem == nil)
        #expect(fixture.members == ["cat"])
    }
}

private func temporaryRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapwellTests/\(UUID().uuidString)")
    for folder in ["images", "metadata"] {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(folder), withIntermediateDirectories: true
        )
    }
    return root
}

private struct NoDownloads: DownloadRequesting {
    func requestDownload(for url: URL) {}
}
