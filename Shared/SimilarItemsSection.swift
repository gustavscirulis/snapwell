import SwiftData
import SwiftUI

#if os(macOS)
typealias SimilarItemThumbnail = NSImage
#else
typealias SimilarItemThumbnail = UIImage
#endif

enum SimilarItems {
    static let limit = 24

    /// The closest matches first. Items hidden from All Media only appear beside items they share a Space with.
    @MainActor
    static func find(for item: MediaItem, index: SearchIndexService, context: ModelContext) -> [MediaItem] {
        let ids = index.similarItemIDs(to: item.id)
        guard !ids.isEmpty else { return [] }
        let matches = (try? context.fetch(FetchDescriptor<MediaItem>(predicate: #Predicate { ids.contains($0.id) }))) ?? []
        let byID = Dictionary(matches.map { ($0.id, $0) }) { first, _ in first }
        let spaceIDs = Set(item.spaces.map(\.id))
        return Array(ids.lazy.compactMap { byID[$0] }.filter { match in
            !match.spaces.contains(where: \.hideFromAllMedia) || match.spaces.contains { spaceIDs.contains($0.id) }
        }.prefix(limit))
    }
}

/// Items in the library that resemble the open one. Takes no space when nothing is close enough.
struct SimilarItemsSection: View {
    let item: MediaItem
    let width: CGFloat
    let onSelect: (MediaItem, SimilarItemThumbnail?) -> Void

    @Environment(SearchIndexService.self) private var searchService
    @Environment(GridColumnPreferences.self) private var gridColumns
    @Environment(\.modelContext) private var modelContext
    @State private var matches: [Match] = []

    /// A copy of what a tile shows, because an item deleted in the meantime can't be read.
    fileprivate struct Match: Identifiable, Equatable {
        let id: String
        let filename: String
        let label: String
        let isPlayable: Bool
        let aspectRatio: CGFloat
        #if !os(macOS)
        let thumbnailURL: URL?
        let mediaURL: URL?
        #endif

        @MainActor
        init(_ item: MediaItem) {
            id = item.id
            filename = item.filename
            let kind = item.isVideo ? "Video" : (item.isGIF ? "GIF" : "Image")
            let summary = item.analysisResult?.imageSummary ?? ""
            label = summary.isEmpty ? kind : "\(kind), \(summary)"
            isPlayable = item.isVideo || item.isGIF
            aspectRatio = max(item.gridAspectRatio, 0.01)
            #if !os(macOS)
            thumbnailURL = item.thumbnailURL
            mediaURL = item.mediaURL
            #endif
        }
    }

    private struct Request: Equatable {
        let itemID: String
        let indexGeneration: Int
    }

    #if os(macOS)
    private let spacing = MasonryLayout.spacing
    #else
    private let spacing: CGFloat = 8
    #endif

    var body: some View {
        // The container stays in place while empty, so that its task runs.
        VStack(alignment: .leading, spacing: 14) {
            if !matches.isEmpty {
                Text("Similar")
                    #if os(macOS)
                    .font(.system(size: 15, weight: .semibold))
                    #else
                    .font(.subheadline.weight(.semibold))
                    #endif
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 36)
                grid
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Request(itemID: item.id, indexGeneration: searchService.generation)) {
            guard !item.isRemoved else { return }
            let found = SimilarItems.find(for: item, index: searchService, context: modelContext).map(Match.init)
            if matches != found { matches = found }
        }
    }

    /// Same columns as the library grid, so the user's preference applies here too.
    private var grid: some View {
        let count = gridColumns.columns(availableWidth: width, spacing: spacing)
        let columnWidth = max(1, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
        let assignments = MasonryLayout.columnAssignments(
            itemHeights: matches.map { columnWidth / $0.aspectRatio }, columns: count, spacing: spacing
        )
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<count, id: \.self) { column in
                LazyVStack(spacing: spacing) {
                    ForEach(zip(matches, assignments).filter { $0.1 == column }.map { $0.0 }) { match in
                        SimilarItemTile(match: match, width: columnWidth) { thumbnail in open(match, thumbnail: thumbnail) }
                    }
                }
                .frame(width: columnWidth)
            }
        }
    }

    private func open(_ match: Match, thumbnail: SimilarItemThumbnail?) {
        let id = match.id
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let found = try? modelContext.fetch(descriptor).first, !found.isRemoved else {
            matches.removeAll { $0.id == id }
            return
        }
        onSelect(found, thumbnail)
    }
}

private struct SimilarItemTile: View {
    let match: SimilarItemsSection.Match
    let width: CGFloat
    let onSelect: (SimilarItemThumbnail?) -> Void

    @State private var thumbnail: SimilarItemThumbnail?
    @State private var isHovered = false

    var body: some View {
        Button { onSelect(thumbnail) } label: {
            Color.primary.opacity(0.08)
                .frame(width: width, height: width / match.aspectRatio)
                .overlay(alignment: .top) {
                    if let thumbnail {
                        image(thumbnail)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .overlay { Color.white.opacity(isHovered ? 0.12 : 0) }
                .overlay(alignment: .bottomTrailing) {
                    if match.isPlayable {
                        Image(systemName: "play.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.5), in: Circle())
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(match.label)
        .accessibilityHint("Opens this item")
        .accessibilityIdentifier("similar-\(match.id)")
        .task { await loadThumbnail() }
    }

    #if os(macOS)
    private func image(_ thumbnail: NSImage) -> Image { Image(nsImage: thumbnail) }

    private func loadThumbnail() async {
        let cache = ImageCacheService.shared
        var state = await cache.loadThumbnailState(id: match.id, filename: match.filename, requestCloudThumbnail: false)
        if case .downloading = state, !Task.isCancelled {
            let url = MediaStorageService.shared.thumbnailURL(id: match.id)
            DownloadRequester.shared.beginVisibleThumbnail(url)
            defer { DownloadRequester.shared.endVisibleThumbnail(url) }
            state = await cache.waitForThumbnail(id: match.id, filename: match.filename, foreground: false)
        }
        if case .loaded(let loaded) = state, !Task.isCancelled { thumbnail = loaded }
    }
    #else
    private func image(_ thumbnail: UIImage) -> Image { Image(uiImage: thumbnail) }

    private func loadThumbnail() async {
        let loaded = await ThumbnailCache.shared.loadPreview(
            thumbnail: match.thumbnailURL, localOriginal: match.mediaURL,
            targetPixelWidth: width * UIScreen.main.scale, wait: .seconds(120)
        )
        if let loaded, !Task.isCancelled { thumbnail = loaded }
    }
    #endif
}
