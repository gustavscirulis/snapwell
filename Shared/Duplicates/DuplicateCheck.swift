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

    /// How many of the items that look most alike are compared closely.
    private nonisolated static let neighborCount = 12

    @ObservationIgnored private var waiting: [String] = []
    @ObservationIgnored private var running: Task<Void, Never>?
    private let looks: ImageLooks

    init(looks: ImageLooks) { self.looks = looks }

    func dismiss() { matches = [] }

    /// Checks items in the order they were added. Returns at once.
    @discardableResult
    func check(_ ids: [String], in context: ModelContext, folders: Folders) -> Task<Void, Never>? {
        waiting += ids
        guard running == nil, !waiting.isEmpty else { return running }
        running = Task(priority: .utility) {
            while !waiting.isEmpty {
                let batch = waiting
                waiting = []
                await check(batch: batch, in: context, folders: folders)
            }
            running = nil
        }
        return running
    }

    private func check(batch: [String], in context: ModelContext, folders: Folders) async {
        await waitForItems(batch, in: context)
        let all = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let items = Dictionary(all.map { ($0.id, DuplicateItem($0)) }) { first, _ in first }
        func search(_ find: (DuplicateItem, [DuplicateItem]) async -> Match?) async {
            for (index, id) in batch.enumerated() {
                let matched = Set(matches.map(\.newID))
                guard let item = items[id], !matched.contains(id) else { continue }
                // An item that turned out to be a duplicate never stands for the one the library had.
                let unknown = matched.union(batch[index...]).union(waiting)
                let known = items.values.filter { !unknown.contains($0.id) && $0.canReplace(item) }
                if let match = await find(item, known) { matches.append(match) }
            }
        }

        await search { await Self.sameFile(as: $0, among: $1, in: folders.originals) }
        // Takes long the first time in a large library.
        await looks.update(thumbnails: items.mapValues {
            folders.thumbnails.appendingPathComponent("\($0.id).jpg")
        })
        let measured = looks.byItem
        await search { await Self.samePicture(as: $0, among: $1, looks: measured, in: folders.thumbnails) }
    }

    /// On iPhone, sync adds items to the store after their files are saved.
    private func waitForItems(_ ids: [String], in context: ModelContext) async {
        let descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) })
        for _ in 0..<20 {
            guard let count = try? context.fetchCount(descriptor), count < Set(ids).count else { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    // MARK: - In the background

    private nonisolated static func samePicture(
        as item: DuplicateItem, among known: [DuplicateItem], looks: [String: ImageLook], in thumbnails: URL
    ) async -> Match? {
        guard let look = looks[item.id], let image = grayImage(item.id, in: thumbnails) else { return nil }
        let nearest = known
            .compactMap { other in looks[other.id].map { (id: other.id, similarity: look.printSimilarity(to: $0)) } }
            .sorted { $0.similarity == $1.similarity ? $0.id < $1.id : $0.similarity > $1.similarity }
            .prefix(neighborCount)
        for other in nearest {
            let isMatch = autoreleasepool {
                grayImage(other.id, in: thumbnails).map { DuplicateMatcher.match(image, $0) != nil } ?? false
            }
            if isMatch { return Match(newID: item.id, existingID: other.id, isExact: false) }
        }
        return nil
    }

    private nonisolated static func grayImage(_ id: String, in thumbnails: URL) -> GrayImage? {
        let url = thumbnails.appendingPathComponent("\(id).jpg")
        guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return GrayImage(image)
    }

    /// Reads only files of the same size, because reading every original takes long. Never starts a download.
    private nonisolated static func sameFile(
        as item: DuplicateItem, among known: [DuplicateItem], in originals: URL
    ) async -> Match? {
        guard let size = size(of: item, in: originals), size > 0 else { return nil }
        let candidates = known.filter { Self.size(of: $0, in: originals) == size }.sorted { $0.id < $1.id }
        guard !candidates.isEmpty, let content = hash(of: originals.appendingPathComponent(item.filename)) else { return nil }
        return candidates.first { hash(of: originals.appendingPathComponent($0.filename)) == content }
            .map { Match(newID: item.id, existingID: $0.id, isExact: true) }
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
