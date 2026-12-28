import CryptoKit
import Foundation
import ImageIO
import Observation
import SwiftData

/// What comparing needs to know about an item.
struct DuplicateItem: Equatable, Sendable {
    enum Kind: Sendable { case image, gif, video }

    let id: String
    let kind: Kind
    let duration: Double?
    /// The Spaces that hide it from All Media.
    let hiddenSpaceIDs: Set<String>
    let filename: String

    @MainActor
    init(_ item: MediaItem) {
        self.init(
            id: item.id, kind: item.isVideo ? .video : item.isGIF ? .gif : .image, duration: item.duration,
            hiddenSpaceIDs: Set(item.spaces.filter(\.hideFromAllMedia).map(\.id)), filename: item.filename)
    }

    init(
        id: String, kind: Kind = .image, duration: Double? = nil, hiddenSpaceIDs: Set<String> = [], filename: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.duration = duration
        self.hiddenSpaceIDs = hiddenSpaceIDs
        self.filename = filename ?? "\(id).png"
    }

    /// Whether one may stand in for the other. An item that is hidden from All Media is only mentioned beside
    /// items of the same Space, and keeping either of them never changes what All Media shows.
    func canReplace(_ other: DuplicateItem) -> Bool {
        guard kind == other.kind, hiddenSpaceIDs.isEmpty == other.hiddenSpaceIDs.isEmpty,
              hiddenSpaceIDs.isEmpty || !hiddenSpaceIDs.isDisjoint(with: other.hiddenSpaceIDs) else { return false }
        guard kind == .video else { return true }
        // A still frame says little about the rest of a video.
        guard let duration, let otherDuration = other.duration else { return false }
        return abs(duration - otherDuration) <= 0.5
    }
}

/// Looks for items that were just added on this device among the ones already in the library.
///
/// It only tells. Nothing is removed or changed here.
@Observable
@MainActor
final class DuplicateCheck {
    static let shared = DuplicateCheck(looks: .shared)

    struct Match: Equatable, Identifiable, Sendable {
        let newID: String
        let existingID: String
        /// The files are the same, byte for byte.
        let isExact: Bool
        var id: String { newID }
    }

    struct Folders: Sendable {
        let originals: URL
        let thumbnails: URL
    }

    /// Added items that the library already had, until someone answers.
    private(set) var matches: [Match] = []

    /// What to tell now: identical files together, and similar pictures one at a time, because each needs a look.
    /// Leaves out items that were deleted since, which must not hold up the others.
    func current(in library: Set<String>) -> [Match] {
        let present = matches.filter { library.contains($0.newID) && library.contains($0.existingID) }
        let exact = present.filter(\.isExact)
        return exact.isEmpty ? Array(present.prefix(1)) : exact
    }

    /// How many of the items that look most alike are compared closely.
    private nonisolated static let neighborCount = 12

    @ObservationIgnored private var waiting: [String] = []
    /// Being checked for identical files.
    @ObservationIgnored private var inFileCheck: [String] = []
    /// Checked for identical files, but not yet for similar pictures.
    @ObservationIgnored private var unseen: [String] = []
    /// Never stand for the one the library had, and aren't told again.
    @ObservationIgnored private var reported: Set<String> = []
    @ObservationIgnored private var comparingFiles: Task<Void, Never>?
    @ObservationIgnored private var comparingPictures: Task<Void, Never>?
    private let looks: ImageLooks

    init(looks: ImageLooks) { self.looks = looks }

    func dismiss(_ answered: [Match]? = nil) {
        guard let answered else { return matches = [] }
        matches.removeAll { answered.contains($0) }
    }

    /// The item that stays for each new one. Of three versions, the second can match the first new one.
    nonisolated static func kept(for matches: [Match]) -> [String: String] {
        let direct = Dictionary(matches.map { ($0.newID, $0.existingID) }) { first, _ in first }
        return direct.mapValues { id in
            var id = id
            for _ in direct { id = direct[id] ?? id }
            return id
        }
    }

    /// Checks items in the order they were added. Returns at once.
    func check(_ ids: [String], in context: ModelContext, folders: Folders) {
        // The ones someone kept since the last check are part of the library now.
        if comparingFiles == nil, comparingPictures == nil { reported = Set(matches.map(\.newID)) }
        waiting += ids
        guard comparingFiles == nil, !waiting.isEmpty else { return }
        comparingFiles = Task(priority: .utility) {
            while !waiting.isEmpty {
                // Gathers items that are added together.
                try? await Task.sleep(for: .milliseconds(300))
                let batch = waiting
                waiting = []
                inFileCheck = batch
                #if os(iOS)
                await waitForItems(batch, in: context)
                #endif
                await compareFiles(of: batch, in: context, folders: folders)
                unseen += batch
                inFileCheck = []
            }
            comparingFiles = nil
            comparePictures(in: context, folders: folders)
        }
    }

    /// Runs on its own, because measuring takes long the first time in a large library.
    private func comparePictures(in context: ModelContext, folders: Folders) {
        guard comparingPictures == nil else { return }
        comparingPictures = Task(priority: .utility) {
            while !unseen.isEmpty {
                let batch = unseen
                unseen = []
                await comparePictures(of: batch, in: context, folders: folders)
            }
            comparingPictures = nil
        }
    }

    /// Returns when nothing is left to check.
    func finish() async {
        while let task = comparingFiles ?? comparingPictures { await task.value }
    }

    private func compareFiles(of batch: [String], in context: ModelContext, folders: Folders) async {
        guard let items = allItems(in: context) else { return }
        // Once for the whole batch, because a large import would otherwise read every size for each new item.
        let sizes = await Self.sizes(of: Array(items.values), in: folders.originals)
        for (index, id) in batch.enumerated() {
            guard let item = items[id] else { continue }
            let others = knownItems(items, besides: batch[index...], for: item)
            report(await Self.sameFile(as: item, among: others, sizes: sizes, in: folders.originals), in: context)
        }
    }

    private func comparePictures(of batch: [String], in context: ModelContext, folders: Folders) async {
        guard let all = allItems(in: context) else { return }
        await looks.update(thumbnails: all.mapValues { folders.thumbnails.appendingPathComponent("\($0.id).jpg") })
        // Measuring can take minutes, in which items come and go.
        guard let items = allItems(in: context) else { return }
        let measured = looks.byItem
        for (index, id) in batch.enumerated() {
            guard let item = items[id], !reported.contains(id) else { continue }
            // Items that were added later never stand for the one the library had.
            let others = knownItems(items, besides: batch[index...] + unseen + inFileCheck, for: item)
            report(
                await Self.samePicture(as: item, among: others, looks: measured, in: folders.thumbnails), in: context)
        }
    }

    private func allItems(in context: ModelContext) -> [String: DuplicateItem]? {
        guard let all = try? context.fetch(FetchDescriptor<MediaItem>()) else { return nil }
        return Dictionary(all.map { ($0.id, DuplicateItem($0)) }) { first, _ in first }
    }

    private func knownItems(
        _ items: [String: DuplicateItem], besides later: ArraySlice<String>, for item: DuplicateItem
    ) -> [DuplicateItem] {
        let unknown = reported.union(later).union(waiting)
        return items.values.filter { !unknown.contains($0.id) && $0.canReplace(item) }
    }

    private func report(_ match: Match?, in context: ModelContext) {
        guard let match, !reported.contains(match.newID) else { return }
        // Either can have been deleted during the check.
        let ids = [match.newID, match.existingID]
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) })
        guard (try? context.fetchCount(descriptor)) == 2 else { return }
        reported.insert(match.newID)
        matches.append(match)
    }

    #if os(iOS)
    /// Sync adds items to the store after their files are saved.
    private func waitForItems(_ ids: [String], in context: ModelContext) async {
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) })
        for _ in 0..<20 {
            guard let count = try? context.fetchCount(descriptor), count < Set(ids).count else { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
    #endif

    // MARK: - In the background

    private nonisolated static func samePicture(
        as item: DuplicateItem, among known: [DuplicateItem], looks: [String: ImageLook], in thumbnails: URL
    ) async -> Match? {
        guard let look = looks[item.id], let image = grayImage(item.id, in: thumbnails) else { return nil }
        var candidates: [(id: String, similarity: Double)] = []
        for other in known {
            guard let otherLook = looks[other.id] else { continue }
            candidates.append((id: other.id, similarity: look.printSimilarity(to: otherLook)))
        }
        candidates.sort { first, second in
            if first.similarity == second.similarity { return first.id < second.id }
            return first.similarity > second.similarity
        }
        for other in candidates.prefix(neighborCount) {
            let isMatch = autoreleasepool {
                grayImage(other.id, in: thumbnails).map { DuplicateMatcher.match(image, $0) != nil } ?? false
            }
            if isMatch { return Match(newID: item.id, existingID: other.id, isExact: false) }
        }
        return nil
    }

    nonisolated static func grayImage(_ id: String, in thumbnails: URL) -> GrayImage? {
        let url = thumbnails.appendingPathComponent("\(id).jpg")
        guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return GrayImage(image)
    }

    /// Reads only files of the same size, because reading every original takes long. Never starts a download.
    private nonisolated static func sameFile(
        as item: DuplicateItem, among known: [DuplicateItem], sizes: [String: Int], in originals: URL
    ) async -> Match? {
        guard let size = sizes[item.id], size > 0 else { return nil }
        // Asked again, because iCloud can have removed the download since.
        let candidates = known.filter { sizes[$0.id] == size && Self.size(of: $0, in: originals) == size }
            .sorted { $0.id < $1.id }
        guard !candidates.isEmpty, let content = hash(of: originals.appendingPathComponent(item.filename)) else { return nil }
        return candidates.first { hash(of: originals.appendingPathComponent($0.filename)) == content }
            .map { Match(newID: item.id, existingID: $0.id, isExact: true) }
    }

    private nonisolated static func sizes(of items: [DuplicateItem], in originals: URL) async -> [String: Int] {
        Dictionary(items.compactMap { item in size(of: item, in: originals).map { (item.id, $0) } }) { first, _ in first }
    }

    private nonisolated static func size(of item: DuplicateItem, in originals: URL) -> Int? {
        let url = originals.appendingPathComponent(item.filename)
        guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int
    }

    private nonisolated static func hash(of url: URL) -> SHA256.Digest? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        do {
            while try autoreleasepool(invoking: {
                guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                hasher.update(data: data)
                return true
            }) {}
        } catch {
            return nil
        }
        return hasher.finalize()
    }
}
