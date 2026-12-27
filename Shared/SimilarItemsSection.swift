#if os(macOS)
import AVFoundation
#endif
import SwiftData
import SwiftUI

#if os(macOS)
typealias SimilarItemThumbnail = NSImage
#else
typealias SimilarItemThumbnail = UIImage
#endif

/// Items in the library that resemble the open one. Takes no space when nothing is close enough.
struct SimilarItemsSection: View {
    let item: MediaItem
    let width: CGFloat
    let onSelect: (MediaItem, SimilarItemThumbnail?) -> Void

    @Environment(SearchIndexService.self) private var searchService
    @Environment(GridColumnPreferences.self) private var gridColumns
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState
    @State private var related: [Match] = []
    @State private var similarColors: [Match] = []
    /// Colors that other items have too, to narrow the results to one of them.
    @State private var colors: [PaletteColor] = []
    @State private var selectedColor: PaletteColor?

    /// A copy of what a tile shows, because an item deleted in the meantime can't be read.
    fileprivate struct Match: Identifiable, Equatable {
        let id: String
        let filename: String
        let label: String
        let isPlayable: Bool
        let aspectRatio: CGFloat
        #if os(macOS)
        let isGIF: Bool
        let patternNames: [String]
        #else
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
            #if os(macOS)
            isGIF = item.isGIF
            patternNames = item.analysisResult?.patterns.prefix(5).map(\.name) ?? []
            #else
            thumbnailURL = item.thumbnailURL
            mediaURL = item.mediaURL
            #endif
        }
    }

    private struct Request: Equatable {
        let itemID: String
        let indexGeneration: Int
        let looksRevision: Int
    }

    private struct ColorRequest: Equatable {
        let itemID: String
        let revision: Int
        let color: PaletteColor?
    }

    private var showsColors: Bool {
        !colors.isEmpty && (appState.showsSimilarColors || related.isEmpty)
    }

    private var matches: [Match] { showsColors ? similarColors : related }

    #if os(macOS)
    private let spacing = MasonryLayout.spacing
    private let headerHeight: CGFloat = 24
    private let headerSpacing: CGFloat = 22
    #else
    private let spacing: CGFloat = 8
    private let headerHeight: CGFloat = 44
    private let headerSpacing: CGFloat = 8
    #endif

    var body: some View {
        // The container stays in place while empty, so that its task runs.
        VStack(alignment: .leading, spacing: 14) {
            if !related.isEmpty || !colors.isEmpty {
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(height: 1)
                    .padding(.top, 48)
                    .padding(.bottom, headerSpacing)
                header
                grid
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Request(
            itemID: item.id, indexGeneration: searchService.generation, looksRevision: ImageLooks.shared.revision
        )) {
            guard !item.isRemoved else { return }
            let found = await SimilarItems.find(for: item, index: searchService, context: modelContext)
            guard !Task.isCancelled else { return }
            let updated = found.map(Match.init)
            if related != updated { related = updated }
        }
        .task(id: ColorRequest(itemID: item.id, revision: ImagePalettes.shared.revision, color: selectedColor)) {
            await findColors()
        }
    }

    private func findColors() async {
        guard !item.isRemoved else { return }
        let itemID = item.id
        await ImagePalettes.shared.load()
        let shared = await ImagePalettes.sharedColors(of: itemID, in: ImagePalettes.shared.byItem)
        guard !Task.isCancelled, !item.isRemoved else { return }
        let found = await SimilarItems.find(withColorsOf: item, color: selectedColor, context: modelContext)
        guard !Task.isCancelled else { return }
        // When no item has all the colors, start with the first color that another item has.
        if found.isEmpty, selectedColor == nil, let first = shared.first {
            selectedColor = first
            return
        }
        similarColors = found.map(Match.init)
        colors = shared
    }

    private var header: some View {
        HStack(spacing: 18) {
            if !related.isEmpty { tab("Related", isSelected: !showsColors) { appState.showsSimilarColors = false } }
            if !colors.isEmpty { tab("Similar colors", isSelected: showsColors) { appState.showsSimilarColors = true } }
            Spacer(minLength: 0)
            if showsColors { colorFilter }
        }
        // The dots are taller than the titles, so without this the grid would move when they appear.
        .frame(height: headerHeight)
    }

    private func tab(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                #if os(macOS)
                .font(.system(size: 15, weight: .semibold))
                #else
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                #endif
                .foregroundStyle(isSelected ? .primary : .tertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(isSelected ? [.isHeader, .isSelected] : .isHeader)
    }

    private var colorFilter: some View {
        HStack(spacing: 0) {
            ForEach(colors, id: \.hex) { color in
                let isSelected = selectedColor == color
                Button {
                    selectedColor = isSelected ? nil : color
                } label: {
                    PaletteDot(color: color, size: 12)
                        .padding(3)
                        .overlay {
                            if isSelected { Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 1.5) }
                        }
                        .opacity(isSelected || selectedColor == nil ? 1 : 0.45)
                        #if os(macOS)
                        .padding(2)
                        #else
                        .frame(width: 26, height: 44)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Only \(color.hex)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    /// Same columns as the library grid, so the user's preference applies here too.
    private var grid: some View {
        let count = gridColumns.columns(availableWidth: width, spacing: spacing)
        let columnWidth = max(1, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
        let assignments = columnAssignments(of: matches, columnWidth: columnWidth, count: count)
        let height = gridHeight(of: matches, columnWidth: columnWidth, count: count)
        let columns = HStack(alignment: .top, spacing: spacing) {
            ForEach(0..<count, id: \.self) { column in
                LazyVStack(spacing: spacing) {
                    ForEach(zip(matches, assignments).filter { $0.1 == column }.map { $0.0 }) { match in
                        SimilarItemTile(match: match, width: columnWidth) { thumbnail in open(match, thumbnail: thumbnail) }
                    }
                }
                .frame(width: columnWidth)
            }
        }
        // Only the height is animated. When the other tab is shorter, the page then scrolls up smoothly to its end.
        return Color.clear
            .frame(height: height)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: matches.map(\.id))
            .overlay(alignment: .top) { columns }
    }

    private func columnAssignments(of matches: [Match], columnWidth: CGFloat, count: Int) -> [Int] {
        MasonryLayout.columnAssignments(
            itemHeights: matches.map { columnWidth / $0.aspectRatio }, columns: count, spacing: spacing
        )
    }

    private func gridHeight(of matches: [Match], columnWidth: CGFloat, count: Int) -> CGFloat {
        var heights = [CGFloat](repeating: 0, count: count)
        for (match, column) in zip(matches, columnAssignments(of: matches, columnWidth: columnWidth, count: count)) {
            heights[column] += columnWidth / match.aspectRatio + (heights[column] > 0 ? spacing : 0)
        }
        return heights.max() ?? 0
    }

    private func open(_ match: Match, thumbnail: SimilarItemThumbnail?) {
        let id = match.id
        var descriptor = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let found = try? modelContext.fetch(descriptor).first, !found.isRemoved else {
            related.removeAll { $0.id == id }
            similarColors.removeAll { $0.id == id }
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
    #if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    #endif

    var body: some View {
        #if os(macOS)
        // Track the pointer outside the lift, as the library grid does, so the edge doesn't flicker.
        ZStack {
            button.modifier(MediaHoverEffect(isActive: isHovered))
        }
        .frame(width: width, height: width / match.aspectRatio)
        .contentShape(.interaction, RoundedRectangle(cornerRadius: 12))
        .onHover { hovering in
            withAnimation(MediaHover.spring(reduced: reduceMotion)) { isHovered = hovering }
        }
        #else
        button
        #endif
    }

    private var button: some View {
        Button { onSelect(thumbnail) } label: {
            Color.primary.opacity(0.08)
                .frame(width: width, height: width / match.aspectRatio)
                .overlay(alignment: .top) {
                    if let thumbnail {
                        image(thumbnail)
                            .resizable()
                            .scaledToFill()
                            #if os(macOS)
                            .gifPlayback(
                                match.isGIF && isHovered
                                    ? MediaStorageService.shared.mediaURL(filename: match.filename) : nil,
                                preview: true
                            )
                            #endif
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showsPlayBadge {
                        Image(systemName: "play.fill")
                            .font(.caption2)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.5), in: Circle())
                            .padding(8)
                    }
                }
                #if os(macOS)
                .overlay { hoverScrim }
                .overlay {
                    if match.isPlayable, !match.isGIF {
                        HoverVideoPreview(filename: match.filename, isHovered: isHovered)
                    }
                }
                .overlay { hoverPills }
                #endif
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(match.label)
        .accessibilityHint("Opens this item")
        .accessibilityIdentifier("similar-\(match.id)")
        .task { await loadThumbnail() }
    }

    #if os(macOS)
    private var showsPlayBadge: Bool { match.isPlayable && !(match.isGIF && isHovered) }

    // The library grid's hover treatment. A playing video covers the scrim and draws the same one itself.
    @ViewBuilder
    private var hoverScrim: some View {
        if !match.patternNames.isEmpty {
            LinearGradient(
                colors: [.black.opacity(0.35), .black.opacity(0.1), .clear],
                startPoint: .bottom,
                endPoint: .init(x: 0.5, y: 0.55)
            )
            .opacity(isHovered ? 1 : 0)
            .animation(MediaHover.spring(reduced: reduceMotion), value: isHovered)
            .allowsHitTesting(false)
        }
    }

    /// Stay mounted, so that reversing hover keeps their motion.
    private var hoverPills: some View {
        HoverPatternPills(names: match.patternNames, isVisible: isHovered)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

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
    private var showsPlayBadge: Bool { match.isPlayable }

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

#if os(macOS)
/// Plays a muted, looping video while hovered, with the library grid's timing. The grid's own preview floats above
/// the library, under the open item, so it can't be used here.
private struct HoverVideoPreview: View {
    let filename: String
    let isHovered: Bool

    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.clear
            if let player {
                VideoPlayerNSView(player: player, showGradient: true)
                    .opacity(isHovered ? 1 : 0)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
        .animation(.easeInOut(duration: 0.12), value: player == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: isHovered) {
            if isHovered {
                await play()
            } else if let player {
                player.pause()
                // Hovering again before the fade ends continues where it was.
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { self.player = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { notification in
            guard let player, let item = player.currentItem, notification.object as? AVPlayerItem === item else { return }
            player.seek(to: .zero)
            if isHovered { player.play() }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func play() async {
        if let player {
            player.play()
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        let storage = MediaStorageService.shared
        guard !Task.isCancelled, storage.mediaDownloadState(filename: filename) == .downloaded else { return }
        let newPlayer = AVPlayer(url: storage.mediaURL(filename: filename))
        newPlayer.isMuted = true
        player = newPlayer
        newPlayer.play()
    }
}
#endif
