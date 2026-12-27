import Foundation
import ImageIO
import SwiftUI

/// Finds the main colours of thumbnails that are on the device, in the background, and keeps them in Caches.
/// Unlike `ImageLooks`, this includes items without analysis and doesn't need Vision.
@Observable
@MainActor
final class ImagePalettes {
    static let shared = ImagePalettes(fileURL: AutomationEnvironment.isEnabled ? nil : cacheURL)

    private struct Entry: Codable, Sendable {
        let palette: ImagePalette
        /// Date of the thumbnail the colours came from.
        let thumbnailDate: Date
    }

    /// Changes when a round of measuring has finished.
    private(set) var revision = 0
    @ObservationIgnored private var entries: [String: Entry] = [:]
    @ObservationIgnored private var loading: Task<[String: Entry], Never>?
    @ObservationIgnored private var hasLoaded = false
    private let fileURL: URL?

    init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    var byItem: [String: ImagePalette] { entries.mapValues(\.palette) }

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "co.snapwell", isDirectory: true)
            .appendingPathComponent("image-palettes-v1.plist")
    }

    /// Reads earlier results. Later calls return at once.
    func load() async {
        guard !hasLoaded else { return }
        if loading == nil {
            loading = Task.detached(priority: .userInitiated) { [fileURL] in
                guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [:] }
                return (try? PropertyListDecoder().decode([String: Entry].self, from: data)) ?? [:]
            }
        }
        let saved = await loading?.value ?? [:]
        guard !hasLoaded else { return }
        hasLoaded = true
        loading = nil
        entries = saved
    }

    /// The colours of one item, found right away if they aren't known yet. Never starts a download.
    func palette(for itemID: String, thumbnail: URL) async -> ImagePalette? {
        await load()
        if let entry = entries[itemID], entry.thumbnailDate == ICloudFile.modificationDate(of: thumbnail) {
            return entry.palette
        }
        guard let missing = await ImageLooks.outdated([itemID: thumbnail], known: [:]).first,
              let palette = await Self.measure(missing.url) else { return entries[itemID]?.palette }
        entries[itemID] = Entry(palette: palette, thumbnailDate: missing.date)
        return palette
    }

    /// Measures new and changed thumbnails and forgets items that are gone. Never starts a download.
    func update(thumbnails: [String: URL]) async {
        await load()
        let outdated = await ImageLooks.outdated(thumbnails, known: entries.mapValues(\.thumbnailDate))
        var changed = false
        for (id, url, date) in outdated {
            guard !Task.isCancelled else { break }
            if let palette = await Self.measure(url) {
                entries[id] = Entry(palette: palette, thumbnailDate: date)
                changed = true
            }
            // Leaves room for whatever the user is doing.
            try? await Task.sleep(for: .milliseconds(5))
        }
        if !Task.isCancelled {
            for id in entries.keys where thumbnails[id] == nil {
                entries[id] = nil
                changed = true
            }
        }
        guard changed else { return }
        revision += 1
        await Self.save(entries, to: fileURL)
    }

    /// Items with a similar palette, closest first. With a colour, items that have that colour.
    nonisolated static func closest(
        to itemID: String, color: PaletteColor? = nil, in palettes: [String: ImagePalette], limit: Int = 200
    ) async -> [String] {
        guard let palette = palettes[itemID] else { return [] }
        var scores: [String: Double] = [:]
        for (id, other) in palettes where id != itemID {
            guard !Task.isCancelled else { return [] }
            let score = color.map(other.presence) ?? palette.similarity(to: other)
            if score >= (color == nil ? similarityThreshold : presenceThreshold) { scores[id] = score }
        }
        return scores
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map(\.key)
    }

    /// The colors of an item that at least one other item has too.
    nonisolated static func sharedColors(of itemID: String, in palettes: [String: ImagePalette]) async -> [PaletteColor] {
        guard let palette = palettes[itemID] else { return [] }
        return palette.colors.filter { color in
            palettes.contains { id, other in id != itemID && other.presence(of: color) >= presenceThreshold }
        }
    }

    /// Below this, images share a background but not a palette.
    private nonisolated static let similarityThreshold = 0.55
    private nonisolated static let presenceThreshold = 0.3

    private nonisolated static func measure(_ url: URL) async -> ImagePalette? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return ImagePalette(image: image)
        }
    }

    private nonisolated static func save(_ entries: [String: Entry], to fileURL: URL?) async {
        guard let fileURL else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(entries).write(to: fileURL, options: .atomic)
        } catch {
            print("[ImagePalettes] Couldn't save: \(error.localizedDescription)")
        }
    }
}
