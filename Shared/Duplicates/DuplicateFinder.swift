import CryptoKit
import Foundation
import ImageIO
import Observation

/// Finds versions of the same picture in the library, in the background, and keeps the results in Caches.
///
/// It only suggests. Nothing is removed or changed here.
@Observable
@MainActor
final class DuplicateFinder {
    static let shared = DuplicateFinder(fileURL: AutomationEnvironment.isEnabled ? nil : cacheURL)

    private(set) var groups: [DuplicateGroup] = []

    /// How many of the items that look most alike are compared closely.
    private nonisolated static let neighborCount = 12

    private struct CheckedPair: Codable {
        /// Dates of the two thumbnails. A new thumbnail is compared again.
        let first: Date
        let second: Date
        let match: DuplicateMatch?
    }

    private struct Content: Codable {
        let size: Int
        let date: Date
        let hash: String
    }

    private struct Cache: Codable {
        var pairs: [DuplicatePair: CheckedPair] = [:]
        var contents: [String: Content] = [:]
    }

    @ObservationIgnored private var cache = Cache()
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var items: [String: DuplicateItem] = [:]
    @ObservationIgnored private var settled: Set<DuplicatePair> = []
    private let fileURL: URL?

    init(fileURL: URL?) { self.fileURL = fileURL }

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "co.snapwell", isDirectory: true)
            .appendingPathComponent("duplicates-v1.plist")
    }

    /// Pairs that someone already decided about.
    func setSettled(_ pairs: Set<DuplicatePair>) {
        guard pairs != settled else { return }
        settled = pairs
        regroup()
    }

    /// Compares new and changed items with the rest. Never starts a download.
    func update(items newItems: [DuplicateItem], looks: [String: ImageLook], thumbnails: URL, originals: URL) async {
        if !hasLoaded {
            let saved = await Self.load(fileURL)
            if !hasLoaded { (cache, hasLoaded) = (saved, true) }
        }
        items = Dictionary(newItems.map { ($0.id, $0) }) { first, _ in first }
        cache.pairs = cache.pairs.filter { items[$0.key.first] != nil && items[$0.key.second] != nil }
        cache.contents = cache.contents.filter { items[$0.key] != nil }
        regroup()

        let known = cache.contents
        let contents = await Self.contents(of: newItems, in: originals, known: known)
        guard !Task.isCancelled else { return }
        cache.contents = contents
        regroup()

        let candidates = await Self.candidates(among: items, looks: looks)
        var unsaved = 0
        for pair in candidates {
            guard !Task.isCancelled else { break }
            guard let first = looks[pair.first]?.thumbnailDate, let second = looks[pair.second]?.thumbnailDate else { continue }
            if let checked = cache.pairs[pair], checked.first == first, checked.second == second { continue }
            guard case .compared(let match) = await Self.compare(pair, in: thumbnails) else { continue }
            guard !Task.isCancelled else { break }
            cache.pairs[pair] = CheckedPair(first: first, second: second, match: match)
            if match != nil { regroup() }
            unsaved += 1
            if unsaved.isMultiple(of: 500) { await Self.save(cache, to: fileURL) }
            // Leaves room for whatever the user is doing.
            await Task.yield()
        }
        if unsaved > 0 || contents.count != known.count { await Self.save(cache, to: fileURL) }
    }

    private func regroup() {
        let new = DuplicateGroup.make(
            items: items, matches: cache.pairs.compactMapValues(\.match), contents: cache.contents.mapValues(\.hash),
            settled: settled)
        if new != groups { groups = new }
    }

    // MARK: - In the background

    /// The items that look most alike to each item. Comparing every pair closely would take hours in a large library.
    nonisolated static func candidates(
        among items: [String: DuplicateItem], looks: [String: ImageLook]
    ) async -> [DuplicatePair] {
        let ids = items.keys.filter { looks[$0] != nil }.sorted()
        var pairs: [DuplicatePair: Double] = [:]
        for id in ids {
            guard !Task.isCancelled, let item = items[id], let look = looks[id] else { return [] }
            let nearest = ids.lazy
                .filter { $0 != id && items[$0]?.canBeGrouped(with: item) == true }
                .map { (id: $0, similarity: look.printSimilarity(to: looks[$0]!)) }
                .sorted { $0.similarity > $1.similarity }
                .prefix(neighborCount)
            for other in nearest { pairs[DuplicatePair(id, other.id)] = other.similarity }
        }
        // The likeliest first, so that suggestions appear early.
        return pairs.sorted { $0.value == $1.value ? $0.key.first < $1.key.first : $0.value > $1.value }.map(\.key)
    }

    private enum Comparison: Sendable {
        case compared(DuplicateMatch?), unreadable
    }

    private nonisolated static func compare(_ pair: DuplicatePair, in thumbnails: URL) async -> Comparison {
        autoreleasepool {
            guard let first = grayImage(pair.first, in: thumbnails),
                  let second = grayImage(pair.second, in: thumbnails) else { return .unreadable }
            return .compared(DuplicateMatcher.match(first, second))
        }
    }

    private nonisolated static func grayImage(_ id: String, in thumbnails: URL) -> GrayImage? {
        let url = thumbnails.appendingPathComponent("\(id).jpg")
        guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return GrayImage(image)
    }

    /// Reads files only when another has the same size, because reading every original takes long.
    private nonisolated static func contents(
        of items: [DuplicateItem], in originals: URL, known: [String: Content]
    ) async -> [String: Content] {
        var bySize: [Int: [(id: String, url: URL, date: Date)]] = [:]
        for item in items {
            let url = originals.appendingPathComponent(item.filename)
            guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
                  let date = ICloudFile.modificationDate(of: url),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int,
                  size > 0 else { continue }
            bySize[size, default: []].append((item.id, url, date))
        }
        var result: [String: Content] = [:]
        for (size, files) in bySize where files.count > 1 {
            for file in files {
                guard !Task.isCancelled else { return known }
                if let content = known[file.id], content.size == size, content.date == file.date {
                    result[file.id] = content
                } else if let hash = hash(of: file.url) {
                    result[file.id] = Content(size: size, date: file.date, hash: hash)
                }
            }
        }
        return result
    }

    private nonisolated static func hash(of url: URL) -> String? {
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
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func load(_ fileURL: URL?) async -> Cache {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return Cache() }
        return (try? PropertyListDecoder().decode(Cache.self, from: data)) ?? Cache()
    }

    private nonisolated static func save(_ cache: Cache, to fileURL: URL?) async {
        guard let fileURL else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(cache).write(to: fileURL, options: .atomic)
        } catch {
            print("[Duplicates] Couldn't save: \(error.localizedDescription)")
        }
    }
}
