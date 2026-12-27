import Foundation
import Observation
import SwiftData

/// Keeps Spaces with a description filled: checks the library when a description changes, and new
/// items once they're analyzed. Works on one Space at a time and is shared by all windows.
@Observable
@MainActor
final class SpaceFiller {
    /// How the app reads its settings and saves to its library.
    struct Library {
        let context: ModelContext
        /// Nil while no AI provider is ready.
        let provider: @MainActor () -> SpaceMatchProvider?
        /// What someone can do about that.
        let providerAdvice: @MainActor () -> String
        /// Gets the item and the Space IDs it had before.
        let saveMembership: @MainActor (MediaItem, [String]) -> Void
    }

    struct Progress: Equatable {
        var checked: Int
        let total: Int
    }

    private struct Answer: Sendable {
        let batch: [SpaceMatchCandidate]
        let asked: Date
        let result: Result<[String: Bool], Error>
    }

    private struct Attempt: Hashable {
        let spaceId: String
        let itemId: String
        let revision: String
        let analyzedAt: Date?
    }

    private static let maxAttempts = 2
    /// Without a single answer in between, something else is wrong than one of the items.
    private static let maxFailedItems = 3
    /// Models on the device get one item at a time and refuse some, so a few in a row can happen.
    private static let maxFailedItemsOnDevice = 10
    /// How many requests a cloud provider gets at the same time.
    private static let maxRequests = 4
    /// Decisions are saved in groups, because each save writes the whole file.
    private static let decisionsPerSave = 10

    typealias Matcher = @MainActor (String, [SpaceMatchCandidate], SpaceMatchProvider) async throws -> [String: Bool]

    static let fillingKey = "fillingSpaceIds"

    let store: SpaceFillStore
    private(set) var progress: [String: Progress] = [:]
    /// Why items couldn't be checked the last time.
    private(set) var problem: String?
    /// What someone can do when items wait because the selected AI provider isn't ready. Filling never
    /// switches to another provider.
    private(set) var providerAdvice: String?

    /// Called with true before memberships change and false afterwards, so that each window's sync
    /// can leave the files alone meanwhile.
    @ObservationIgnored var changeObservers: [UUID: @MainActor (Bool) -> Void] = [:]

    @ObservationIgnored private var library: Library?
    @ObservationIgnored private let matcher: Matcher
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var needsRun = false
    @ObservationIgnored private var laterRun: Task<Void, Never>?
    /// How often an item was asked about without getting a decision that settles it.
    @ObservationIgnored private var attempts: [Attempt: Int] = [:]
    @ObservationIgnored private var failedRuns = 0
    /// The accepted items that were compared last in each Space, and when they were decided.
    @ObservationIgnored private var compared: [String: [String: TimeInterval]] = [:]
    /// Items analyzed by this device, which checks them without waiting for another one.
    @ObservationIgnored private var analyzedHere: Set<String> = []
    @ObservationIgnored private var lastDecisionHere: [String: TimeInterval] = [:]
    /// Spaces whose description was changed on this device. Kept on disk, so it continues after a relaunch.
    private var filling: Set<String> {
        didSet { defaults.set(filling.sorted(), forKey: Self.fillingKey) }
    }

    init(
        store: SpaceFillStore, defaults: UserDefaults = .standard, delay: Duration = .seconds(1),
        now: @escaping @MainActor () -> Date = { .now },
        matcher: @escaping Matcher = { rule, candidates, provider in
            try await SpaceMatcher().decisions(rule: rule, candidates: candidates, using: provider)
        }
    ) {
        self.store = store
        self.defaults = defaults
        self.delay = delay
        self.now = now
        self.matcher = matcher
        filling = Set(defaults.stringArray(forKey: Self.fillingKey) ?? [])
    }

    /// Call once the library has been synced, and again whenever something may have changed.
    func update(_ library: Library) {
        self.library = library
        update()
    }

    func itemAnalyzed(_ id: String) {
        guard library != nil else { return }
        analyzedHere.insert(id)
        update()
    }

    /// Whether a changed description still has to be checked against the library.
    func isWaiting(_ spaceId: String) -> Bool { filling.contains(spaceId) }

    /// Asks for the provider again, also when nothing waits for it. Reads the keychain, so not for a view's body.
    func currentProviderAdvice() -> String? {
        guard let library, library.provider() == nil else { return nil }
        return library.providerAdvice()
    }

    func setRule(text: String, isOn: Bool, for spaceId: String) {
        let previous = store.rule(for: spaceId)
        store.setRule(text: text, isOn: isOn, for: spaceId, now: now())
        let rule = store.rule(for: spaceId)
        guard rule != previous else { return }
        attempts = attempts.filter { $0.key.spaceId != spaceId }
        if rule.isActive { filling.insert(spaceId) } else { filling.remove(spaceId) }
        problem = nil
        failedRuns = 0
        update()
    }

    /// Call when a person, or an AI app on their behalf, changed an item's Spaces, but not when a
    /// whole Space is deleted or restored.
    func membershipEdited(_ id: String, from previous: [String], to current: [String]) {
        for spaceId in Set(previous).symmetricDifference(current) {
            store.load(spaceId, now: now())
            // Nothing to remember for a Space that never filled itself.
            guard store.rule(for: spaceId).editedAt > 0 || !store.readable.contains(spaceId)
                || store.unlisted.contains(spaceId) else { continue }
            let time = max(now().timeIntervalSince1970, (entries(of: spaceId)[id]?.at ?? 0) + 0.001)
            let entry = SpaceFillEntry(status: current.contains(spaceId) ? .kept : .removed, at: time)
            store.record([id: entry], for: spaceId, now: now())
        }
    }

    /// The items Snapwell added that are still in the Space.
    func addedCount(in space: Space) -> Int {
        guard let entries = store.records[space.id]?.entries else { return 0 }
        return space.items.count { entries[$0.id]?.status == .added }
    }

    func waitUntilIdle() async {
        while let worker { await worker.value }
    }

    // MARK: - Work

    private func update() {
        guard library != nil else { return }
        needsRun = true
        guard worker == nil else { return }
        worker = Task {
            while needsRun, !Task.isCancelled {
                try? await Task.sleep(for: delay)
                needsRun = false
                await run()
            }
            worker = nil
        }
    }

    private func run() async {
        guard let library else { return }
        laterRun?.cancel()
        laterRun = nil
        store.saveUnsavedChanges(now: now())
        let spaces = (try? library.context.fetch(FetchDescriptor<Space>(sortBy: [SortDescriptor(\.order)]))) ?? []
        for space in spaces { store.load(space.id, now: now()) }
        let active = spaces.map(\.id).filter { store.isActive($0) && store.readable.contains($0) }
        for id in progress.keys where !active.contains(id) { progress[id] = nil }

        var next: Date?
        for spaceId in active {
            guard !store.unlisted.contains(spaceId) else {
                let later = now() + CanvasFile.unlistedGracePeriod
                next = min(next ?? later, later)
                continue
            }
            do {
                let due = try await fill(spaceId, in: library)
                next = [next, due].compactMap { $0 }.min()
                progress[spaceId] = nil
            } catch {
                progress = [:]
                guard !(error is CancellationError) else { return }
                // The next Space would fail for the same reason.
                print("[SpaceFill] Stopped: \(error)")
                problem = error.localizedDescription
                failedRuns += 1
                // Any change tries again too, so this only covers an app that stays open and unused.
                if failedRuns <= 4 { next = now() + 60 * pow(4, Double(failedRuns - 1)) } else { next = nil }
                break
            }
        }
        if let next { runLater(at: next) }
    }

    private func runLater(at date: Date) {
        let wait = max(date.timeIntervalSince(now()), 1)
        laterRun = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.laterRun = nil
            self?.update()
        }
    }

    /// Returns when to look again at items that were left for later.
    private func fill(_ spaceId: String, in library: Library) async throws -> Date? {
        let items = try library.context.fetch(FetchDescriptor<MediaItem>())
        let started = now()
        let planned = items.map { planItem($0, spaceId: spaceId) }
        let rule = store.rule(for: spaceId)
        let revision = rule.revision
        let entries = entries(of: spaceId)
        let unchecked = planned.filter {
            SpaceFillPlan.needsCheck($0, entry: entries[$0.id], revision: revision)
                && attempts[attempt($0, spaceId, revision), default: 0] < Self.maxAttempts
        }
        guard !unchecked.isEmpty else {
            await compareAccepted(in: spaceId, revision: revision, library: library)
            filling.remove(spaceId)
            return nil
        }

        let lastDecision = entries.values.filter(\.isDecision).map(\.at).max()
        let lastDecisionElsewhere = lastDecision.flatMap { $0 > lastDecisionHere[spaceId] ?? 0 ? $0 : nil }
        var ready: Set<String> = []
        var next: Date?
        for item in unchecked {
            let due = SpaceFillPlan.dueDate(
                for: item, rule: rule, lastDecisionElsewhere: lastDecisionElsewhere, now: started
            )
            if filling.contains(spaceId) || analyzedHere.contains(item.id) || due <= started {
                ready.insert(item.id)
            } else {
                next = min(next ?? due, due)
            }
        }
        guard !ready.isEmpty else { return next }
        guard let provider = library.provider() else {
            providerAdvice = library.providerAdvice()
            return next
        }
        if providerAdvice != nil { providerAdvice = nil }

        let isLocal = provider.provider.isLocalProvider
        let waiting = items.filter { ready.contains($0.id) }.sorted { $0.createdAt > $1.createdAt }
        progress[spaceId] = Progress(checked: 0, total: waiting.count)
        let described = items.compactMap(comparisonItem)
        var scores: [String: Double] = [:]
        if isLocal || waiting.count > SpaceMatcher.Limits.cloud.items {
            let text = rule.trimmedText
            scores = await Task.detached(priority: .utility) {
                SpaceFillComparison.wordScores(description: text, library: described)
            }.value
        }
        // The likeliest first, so that a Space doesn't stay empty for long. Otherwise the newest first.
        let candidates = waiting.enumerated().sorted {
            let first = scores[$0.element.id] ?? -.infinity, second = scores[$1.element.id] ?? -.infinity
            return first == second ? $0.offset < $1.offset : first > second
        }.compactMap { candidate($0.element) }
        let plannedByID = Dictionary(planned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var batches = SpaceMatcher.batches(candidates, limits: .limits(for: provider.provider))
        // Items that match by their own words are added right away. The others wait for the comparison.
        let trusted = isLocal && described.count >= SpaceFillComparison.minimumLibrary
            ? SpaceFillComparison.trusted(scores) : nil
        let maxRequests = isLocal ? 1 : Self.maxRequests
        let maxFailed = isLocal ? Self.maxFailedItemsOnDevice : Self.maxFailedItems
        /// Items that failed on their own since the last answer.
        var failed: [Attempt] = []
        var unsaved: [String: Bool] = [:]
        var unsavedSince = now()
        /// Returns false when the Space or its description is no longer the one that was asked about.
        func saveDecisions() -> Bool {
            store.load(spaceId, now: now())
            guard let space = self.space(spaceId, in: library.context) else { return false }
            guard store.isActive(spaceId), store.rule(for: spaceId).revision == revision else {
                needsRun = true
                return false
            }
            if !unsaved.isEmpty {
                apply(unsaved, trusted: trusted, to: space, revision: revision, askedAt: unsavedSince, in: library)
                unsaved = [:]
            }
            return true
        }
        let text = rule.trimmedText
        let matcher = matcher
        let isFinished = try await withThrowingTaskGroup(of: Answer.self) { group in
            defer { group.cancelAll() }
            var running = 0
            while true {
                while running < maxRequests, !batches.isEmpty {
                    let batch = batches.removeFirst()
                    let asked = now()
                    group.addTask { @MainActor in
                        do {
                            let decisions = try await matcher(text, batch, provider)
                            return Answer(batch: batch, asked: asked, result: .success(decisions))
                        } catch {
                            return Answer(batch: batch, asked: asked, result: .failure(error))
                        }
                    }
                    running += 1
                }
                guard let answer = try await group.next() else { return true }
                running -= 1
                let batch = answer.batch
                var decisions: [String: Bool] = [:]
                switch answer.result {
                case .success(let result):
                    decisions = result
                    failed = []
                case .failure(let error):
                    guard !(error is CancellationError), !Task.isCancelled,
                          !SpaceMatcher.affectsEveryItem(error) else {
                        _ = saveDecisions()
                        throw error
                    }
                    print("[SpaceFill] \(batch.count) item(s) failed: \(error)")
                    if batch.count > 1 {
                        // Find the item that the provider can't answer for, so the others aren't held up.
                        let half = batch.count / 2
                        batches.insert(contentsOf: [Array(batch[..<half]), Array(batch[half...])], at: 0)
                        continue
                    }
                    if let item = plannedByID[batch[0].id] {
                        let key = attempt(item, spaceId, revision)
                        attempts[key] = Self.maxAttempts
                        failed.append(key)
                    }
                    guard failed.count < maxFailed else {
                        // Some providers report account problems as a bad request. Those say nothing about the items.
                        if case AIAnalysisService.AnalysisError.apiError = error {
                            for key in failed { attempts[key] = nil }
                        }
                        _ = saveDecisions()
                        throw error
                    }
                }
                try Task.checkCancellation()
                for candidate in batch {
                    if let item = plannedByID[candidate.id] { attempts[attempt(item, spaceId, revision), default: 0] += 1 }
                }
                if !decisions.isEmpty {
                    unsavedSince = unsaved.isEmpty ? answer.asked : min(unsavedSince, answer.asked)
                    unsaved.merge(decisions) { $1 }
                    problem = nil
                    failedRuns = 0
                }
                // A changed description or a deleted Space stops the work after the current requests.
                let isCurrent = space(spaceId, in: library.context) != nil && store.isActive(spaceId)
                    && store.rule(for: spaceId).revision == revision
                if !isCurrent || unsaved.count >= Self.decisionsPerSave || (batches.isEmpty && running == 0) {
                    guard saveDecisions() else { return false }
                }
                progress[spaceId]?.checked += batch.count
            }
        }
        guard isFinished else { return nil }
        // Comparing works only once the whole library was checked.
        if next == nil { await compareAccepted(in: spaceId, revision: revision, library: library) }
        filling.remove(spaceId)
        return next
    }

    /// - Parameter trusted: The items that need no comparison when the AI says yes. Nil if none of them do.
    private func apply(
        _ decisions: [String: Bool], trusted: Set<String>?, to space: Space, revision: String, askedAt: Date,
        in library: Library
    ) {
        let spaceId = space.id
        let ids = Array(decisions.keys)
        let items = (try? library.context.fetch(
            FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) })
        )) ?? []
        let known = entries(of: spaceId)
        var decided: [String: SpaceFillEntry] = [:]
        var changed: [(item: MediaItem, previous: [String])] = []
        for observer in changeObservers.values { observer(true) }
        for item in items {
            // Someone may have added or removed it while the AI was answering.
            guard let fits = decisions[item.id], !item.isRemoved,
                  SpaceFillPlan.needsCheck(
                      planItem(item, spaceId: spaceId), entry: known[item.id], revision: revision
                  ) else { continue }
            let mustCompare = fits && trusted.map { !$0.contains(item.id) } ?? false
            let isMember = item.belongs(to: spaceId)
            if !mustCompare {
                let previous = item.orderedSpaceIDs
                if fits ? item.addSpace(space) : item.removeSpace(id: spaceId) { changed.append((item, previous)) }
            }
            decided[item.id] = SpaceFillEntry(
                status: !fits ? .noMatch : mustCompare && !isMember ? .possible : .added, revision: revision,
                at: max(askedAt.timeIntervalSince1970, (known[item.id]?.at ?? 0) + 0.001),
                isUncompared: mustCompare && isMember
            )
        }
        save(changed, decided, in: spaceId, library: library)
    }

    /// Adds the accepted items that have enough in common, and takes out those from an earlier description
    /// that don't. Later runs can add more, but don't take anything out again.
    private func compareAccepted(in spaceId: String, revision: String, library: Library) async {
        let before = entries(of: spaceId).filter {
            $0.value.revision == revision && ($0.value.status == .added || $0.value.status == .possible)
        }
        let accepted = Set(before.keys)
        guard compared[spaceId] != before.mapValues(\.at),
              before.values.contains(where: { $0.status == .possible || $0.isUncompared }) else { return }
        let items = (try? library.context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let described = items.compactMap(comparisonItem)
        let text = store.rule(for: spaceId).trimmedText
        let kept = await Task.detached(priority: .utility) {
            SpaceFillComparison.keep(accepted: accepted, description: text, library: described)
        }.value

        store.load(spaceId, now: now())
        guard let space = self.space(spaceId, in: library.context), store.isActive(spaceId),
              store.rule(for: spaceId).revision == revision else { return }
        let current = entries(of: spaceId)
        var decided: [String: SpaceFillEntry] = [:]
        var changed: [(item: MediaItem, previous: [String])] = []
        for observer in changeObservers.values { observer(true) }
        for item in items {
            guard let entry = before[item.id], current[item.id] == entry, !item.isRemoved else { continue }
            let isMember = item.belongs(to: spaceId)
            let isKept = kept.contains(item.id)
            let previous = item.orderedSpaceIDs
            if entry.isUncompared, isMember {
                if !isKept, item.removeSpace(id: spaceId) { changed.append((item, previous)) }
            } else if entry.status == .possible, !isMember, isKept {
                if item.addSpace(space) { changed.append((item, previous)) }
            } else {
                continue
            }
            // An item that stays out is only barely later, so that an analysis from the meantime still gets a check
            // and another device's addition wins.
            decided[item.id] = SpaceFillEntry(
                status: isKept ? .added : .possible, revision: revision,
                at: isKept ? max(now().timeIntervalSince1970, entry.at + 0.001) : entry.at + 0.001
            )
        }
        save(changed, decided, in: spaceId, library: library)
        compared[spaceId] = before.merging(decided) { $1 }.mapValues(\.at)
    }

    /// Expects that the observers know that memberships are changing, and tells them when it's done.
    private func save(
        _ changed: [(item: MediaItem, previous: [String])], _ decided: [String: SpaceFillEntry],
        in spaceId: String, library: Library
    ) {
        if !changed.isEmpty { library.context.saveOrLog() }
        // Items first. An added item without an entry only counts as someone's own choice.
        for change in changed { library.saveMembership(change.item, change.previous) }
        store.record(decided, for: spaceId, now: now())
        lastDecisionHere[spaceId] = max(lastDecisionHere[spaceId] ?? 0, decided.values.map(\.at).max() ?? 0)
        for observer in changeObservers.values { observer(false) }
    }

    private func attempt(_ item: SpaceFillPlan.Item, _ spaceId: String, _ revision: String) -> Attempt {
        Attempt(spaceId: spaceId, itemId: item.id, revision: revision, analyzedAt: item.analyzedAt)
    }

    private func entries(of spaceId: String) -> [String: SpaceFillEntry] {
        store.records[spaceId]?.entries ?? [:]
    }

    private func space(_ id: String, in context: ModelContext) -> Space? {
        try? context.fetch(FetchDescriptor<Space>(predicate: #Predicate { $0.id == id })).first
    }

    private func planItem(_ item: MediaItem, spaceId: String) -> SpaceFillPlan.Item {
        SpaceFillPlan.Item(
            id: item.id, isMember: item.belongs(to: spaceId),
            analyzedAt: hasDescription(item) ? item.analysisResult?.analyzedAt : nil
        )
    }

    private func hasDescription(_ item: MediaItem) -> Bool {
        item.analysisResult.map { !$0.imageContext.isEmpty || !$0.patterns.isEmpty } ?? false
    }

    private func comparisonItem(_ item: MediaItem) -> SpaceFillComparison.Item? {
        guard hasDescription(item), let analysis = item.analysisResult else { return nil }
        return SpaceFillComparison.Item(
            id: item.id, summary: analysis.imageSummary, tags: analysis.patterns.map(\.name),
            description: analysis.imageContext
        )
    }

    private func candidate(_ item: MediaItem) -> SpaceMatchCandidate? {
        guard let analysis = item.analysisResult else { return nil }
        return SpaceMatchCandidate(
            id: item.id, isVideo: item.isVideo, summary: analysis.imageSummary,
            patterns: analysis.patterns.map(\.name), description: analysis.imageContext
        )
    }
}
