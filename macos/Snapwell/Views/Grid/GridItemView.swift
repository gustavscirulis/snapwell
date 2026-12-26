import SwiftUI
import AppKit
import AVFoundation

struct GridItemView: View, Equatable {
    let item: MediaItem
    let width: CGFloat
    /// Resolved only when a drag actually starts. A stored array here would be compared
    /// element-by-element for every cell on every update pass — O(n²) across the grid.
    let orderedItems: () -> [MediaItem]
    /// Order-sensitive fingerprint of the parent's item list. Never read by `body`; it exists so
    /// `==` invalidates cells whose captured closures have gone stale.
    let itemsFingerprint: Int
    let activeSpaceId: String?
    /// True while this cell is the source/destination of the detail hero. Passed explicitly so
    /// the EquatableView cannot leave the source thumbnail visible underneath the moving hero.
    let isDetailSource: Bool
    let onSelect: (CGRect, NSImage?) -> Void
    let onToggleSelect: () -> Void
    let onShiftSelect: () -> Void
    let onDelete: (Set<String>) -> Void
    let onChangeSpaceMembership: (Set<String>, SpaceMembershipAction) -> Void
    let onRetryAnalysis: (Set<String>) -> Void
    let onShare: (Set<String>, CGRect) -> Void

    @Environment(VideoPreviewManager.self) private var videoPreview
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.gridSpaces) private var spaces
    @State private var isHovered = false
    @State private var thumbnailVisible = false
    @State private var thumbnailRevision = 0
    @State private var thumbnail: NSImage?
    @State private var loadFailed = false
    @State private var isDownloading = false
    @State private var isOnlineOnly = false
    @State private var globalFrame: CGRect = .zero
    @State private var detailFrame: CGRect = .zero
    @State private var isOpeningDetailSource = false
    @State private var hoverTask: Task<Void, Never>?
    /// Suppresses the first `.onHover(false)` after a video preview starts.
    /// The floating NSView (AVPlayerLayer) causes a spurious exit event
    /// that macOS never corrects with a re-entry.
    @State private var suppressHoverExit = false

    // Eagerly resolved SwiftData properties — prevents faults on detached backing stores
    // when SwiftUI re-evaluates the body (e.g. for context menu snapshots).
    private let itemIsVideo: Bool
    private let itemSpaceIds: [String]
    private let itemAspectRatio: CGFloat

    // Selection state derived from AppState — changes only invalidate this view,
    // not the parent MasonryGridView (which no longer depends on selectedIds).
    private var isSelected: Bool { appState.selectedIds.contains(item.id) }
    private var selectedCount: Int { appState.selectedIds.count }
    private var effectiveIds: Set<String> {
        isSelected && selectedCount > 1 ? appState.selectedIds : [item.id]
    }

    init(
        item: MediaItem,
        width: CGFloat,
        orderedItems: @escaping () -> [MediaItem],
        itemsFingerprint: Int,
        activeSpaceId: String?,
        isDetailSource: Bool,
        onSelect: @escaping (CGRect, NSImage?) -> Void,
        onToggleSelect: @escaping () -> Void,
        onShiftSelect: @escaping () -> Void,
        onDelete: @escaping (Set<String>) -> Void,
        onChangeSpaceMembership: @escaping (Set<String>, SpaceMembershipAction) -> Void,
        onRetryAnalysis: @escaping (Set<String>) -> Void,
        onShare: @escaping (Set<String>, CGRect) -> Void
    ) {
        self.item = item
        self.width = width
        self.orderedItems = orderedItems
        self.itemsFingerprint = itemsFingerprint
        self.activeSpaceId = activeSpaceId
        self.isDetailSource = isDetailSource
        self.onSelect = onSelect
        self.onToggleSelect = onToggleSelect
        self.onShiftSelect = onShiftSelect
        self.onDelete = onDelete
        self.onChangeSpaceMembership = onChangeSpaceMembership
        self.onRetryAnalysis = onRetryAnalysis
        self.onShare = onShare
        self.itemIsVideo = item.isVideo
        self.itemSpaceIds = item.orderedSpaceIDs
        self.itemAspectRatio = item.gridAspectRatio
        _thumbnail = State(initialValue: ImageCacheService.shared.image(forKey: item.id))
    }

    /// Only the fields `body` cannot re-read observably. Everything read directly off the `@Model`
    /// (`isAnalyzing`, `analysisResult`, `analysisError`, `width`/`height`) is tracked by
    /// Observation and invalidates independently; so do `AppState`, `VideoPreviewManager`, and the
    /// environment. The eagerly-snapshotted properties below are *not* observable, so omitting one
    /// would leave stale UI.
    nonisolated static func == (lhs: GridItemView, rhs: GridItemView) -> Bool {
        lhs.item === rhs.item
            && lhs.width == rhs.width
            && lhs.activeSpaceId == rhs.activeSpaceId
            && lhs.isDetailSource == rhs.isDetailSource
            && lhs.itemsFingerprint == rhs.itemsFingerprint
            && lhs.itemAspectRatio == rhs.itemAspectRatio
            && lhs.itemIsVideo == rhs.itemIsVideo
            && lhs.itemSpaceIds == rhs.itemSpaceIds
    }

    private var height: CGFloat {
        width / itemAspectRatio
    }

    private var accessibilityDescription: String {
        var parts: [String] = []
        if itemIsVideo { parts.append("Video") } else if item.isGIF { parts.append("GIF") } else { parts.append("Image") }
        if let summary = item.analysisResult?.imageSummary, !summary.isEmpty {
            parts.append(summary)
        }
        parts.append("\(item.width) by \(item.height)")
        if item.isAnalyzing { parts.append("Analyzing") }
        if item.analysisError != nil { parts.append("Analysis failed") }
        if isDownloading { parts.append("Downloading preview") }
        if isOnlineOnly { parts.append("Original in iCloud") }
        if loadFailed { parts.append("Preview unavailable, click to retry") }
        if let matchingComment { parts.append("Comment: \(matchingComment.text)") }
        return parts.joined(separator: ", ")
    }

    private var deleteStage: Int {
        appState.deleteStage(for: item.id)
    }

    private var isDeleting: Bool {
        deleteStage > 0
    }

    /// Whether this item is part of a multi-selection context menu
    private var isBulk: Bool {
        isSelected && selectedCount > 1
    }

    private var isInActiveSpace: Bool {
        guard let activeSpaceId else { return false }
        return itemSpaceIds.contains(activeSpaceId)
    }

    /// Hover state that stays true while the floating video layer covers this item.
    /// The NSView-backed AVPlayerLayer causes a spurious onHover(false) when it appears
    /// on top; this keeps hover UI visible for the duration of the grid preview.
    private var effectiveHover: Bool {
        isHovered || (usesFloatingHoverOverlay && videoPreview.isHovering)
    }

    private var usesFloatingHoverOverlay: Bool {
        itemIsVideo && videoPreview.hoverItemId == item.id
    }

    /// Whether to show the SwiftUI gradient scrim behind pattern pills.
    /// Suppressed for video items when the floating video layer provides its own CAGradientLayer.
    /// Guarded by `itemIsVideo` so image cells never subscribe to video hover changes.
    private var showHoverGradient: Bool {
        guard effectiveHover else { return false }
        guard itemIsVideo else { return true }
        return !usesFloatingHoverOverlay
    }

    /// The comment a search found here. Items without comments don't follow what is typed.
    private var matchingComment: ImageComment? {
        guard !itemIsVideo, ImageCommentStore.shared.comments[item.id] != nil, !appState.searchText.isEmpty
        else { return nil }
        return ImageCommentStore.shared.match(on: item.id, query: appState.searchText)
    }

    private var cardContent: some View {
        ZStack(alignment: .topTrailing) {
            // LAYER 1: Background selection button
            GeometryReader { geometry in
                Button {
                    let flags = NSEvent.modifierFlags
                    if flags.contains(.command) {
                        onToggleSelect()
                    } else if flags.contains(.shift) {
                        onShiftSelect()
                    } else if loadFailed {
                        // Retry through the button rather than a tap gesture on the placeholder —
                        // a gesture inside a Button label competes with the button itself.
                        loadFailed = false
                        thumbnailRevision += 1
                    } else {
                        // This reader is inside the visual lift, so detail opens from the
                        // displayed bounds. The outer tracker retains the resting return target.
                        // Read now: a new cell can be clicked before its first geometry delivery.
                        isOpeningDetailSource = true
                        onSelect(geometry.frame(in: .named(DetailCoordinateSpace.splitViewRoot)), thumbnail)
                    }
                } label: {
                    Group {
                        if let thumbnail {
                            TopCroppedImage(
                                image: thumbnail,
                                size: CGSize(width: width, height: height)
                            )
                            .gifPlayback(
                                item.isGIF && isHovered && !isDeleting && appState.detailItem == nil
                                    ? MediaStorageService.shared.mediaURL(filename: item.filename) : nil,
                                preview: true
                            )
                        } else if isDownloading {
                            Rectangle()
                                .fill(Color.snapMuted)
                                .frame(width: width, height: height)
                                .overlay {
                                    ProgressView()
                                        .controlSize(.small)
                                        .foregroundStyle(Color.snapMutedForeground)
                                }
                        } else if loadFailed || isOnlineOnly {
                            Rectangle()
                                .fill(Color.snapMuted)
                                .frame(width: width, height: height)
                                .overlay {
                                    VStack(spacing: 8) {
                                        Image(systemName: "icloud.and.arrow.down")
                                            .font(.body)
                                        Text(isOnlineOnly ? "Open to download" : "Click to retry")
                                            .font(.caption2)
                                    }
                                    .foregroundStyle(Color.snapMutedForeground)
                                }
                        } else {
                            Rectangle()
                                .fill(Color.snapMuted)
                                .frame(width: width, height: height)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityDescription)
                .accessibilityIdentifier("media-\(item.id)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            .frame(width: width, height: height)

            // LAYER 2: Non-interactive visual overlays
            Group {
                // Video badge (hidden during active preview — floating layer renders video)
                if (itemIsVideo && videoPreview.activeItemId != item.id) || (item.isGIF && !isHovered) {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "play.fill")
                                .font(.caption2)
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(.black.opacity(0.5))
                                .clipShape(Circle())
                                .padding(8)
                        }
                    }
                    .frame(width: width, height: height)
                    .accessibilityHidden(true)
                }

                // Bottom overlay: analyzing shimmer or hover-only pattern tags
                VStack {
                    Spacer()

                    if item.isAnalyzing {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(
                                colors: [.black.opacity(0.5), .black.opacity(0.15), .clear],
                                startPoint: .bottom,
                                endPoint: .init(x: 0.5, y: 0.3)
                            )

                            HStack {
                                shimmerBadge
                                Spacer()
                            }
                            .padding(8)
                        }
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 6)),
                                removal: .opacity
                            )
                        )
                    } else if let matchingComment {
                        ImageCommentCaption(text: matchingComment.text, query: appState.searchText)
                    } else if item.analysisError == nil, let patterns = item.analysisResult?.patterns, !patterns.isEmpty {
                        // The video overlay owns its pills from hover entry, before playback.
                        // Image pills stay mounted so reversing hover preserves their motion.
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(
                                colors: [.black.opacity(0.35), .black.opacity(0.1), .clear],
                                startPoint: .bottom,
                                endPoint: .init(x: 0.5, y: 0.55)
                            )
                            .opacity(showHoverGradient ? 1 : 0)
                            .animation(MediaHover.spring(reduced: reduceMotion), value: showHoverGradient)

                            HStack {
                                HoverPatternPills(
                                    names: patterns.prefix(5).map(\.name),
                                    isVisible: effectiveHover && !usesFloatingHoverOverlay
                                )
                                Spacer()
                            }
                            .padding(8)
                        }
                    }
                }
                .frame(width: width, height: height, alignment: .bottomLeading)
                .animation(SnapSpring.standard(reduced: reduceMotion), value: item.isAnalyzing)
            }
            .allowsHitTesting(false)
        }
        .frame(width: width, height: height)
        // LAYER 3: Interactive action buttons as overlays
        .overlay(alignment: .topTrailing) {
            Group {
                if effectiveHover && !usesFloatingHoverOverlay {
                    Button { onDelete(effectiveIds) } label: {
                        hoverButtonIcon("trash", size: 10)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .accessibilityLabel("Delete")
                    .accessibilityHint("Moves this item to the trash")
                }
            }
            .animation(MediaHover.spring(reduced: reduceMotion), value: effectiveHover)
        }
        .overlay(alignment: .topLeading) {
            Group {
                if effectiveHover && isInActiveSpace, let activeSpaceId {
                    Button { onChangeSpaceMembership(effectiveIds, .remove(activeSpaceId)) } label: {
                        hoverButtonIcon("folder.badge.minus", size: 10)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    .accessibilityLabel("Remove from space")
                    .accessibilityHint("Removes this item from the current space")
                }
            }
            .animation(MediaHover.spring(reduced: reduceMotion), value: effectiveHover)
        }
        .overlay(alignment: .bottomLeading) {
            if !item.isAnalyzing && item.analysisError != nil {
                Button { onRetryAnalysis(effectiveIds) } label: {
                    retryBadge
                }
                .buttonStyle(.plain)
                .padding(8)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
                .accessibilityLabel("Redo analysis")
                .accessibilityHint("Runs AI analysis again on this item")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        // Keep hover, clicks, and drags inside the visible card. Image content can be larger than
        // this frame to implement aspect-fill, and clipping alone does not constrain hit testing.
        .contentShape(.interaction, RoundedRectangle(cornerRadius: 12))
        .scaleEffect(isDeleting ? DeleteAnim.targetScale : 1.0)
        .overlay {
            if isSelected && !isDeleting {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .modifier(MediaHoverEffect(isActive: effectiveHover, isEnabled: !isDeleting))
    }

    var body: some View {
        // Keep tracking and drag geometry outside the transform. Moving the tracking area
        // with the card can trigger repeated hover exits/re-entries along its lower edge.
        ZStack {
            cardContent
        }
        .frame(width: width, height: height)
        .contentShape(.interaction, RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(isDeleting)
        .onHover { hovering in
            guard !isDeleting else {
                isHovered = false
                return
            }
            withAnimation(MediaHover.spring(reduced: reduceMotion)) {
                isHovered = hovering && (!item.isGIF || NSEvent.pressedMouseButtons & 1 == 0)
            }
            hoverTask?.cancel()
            if itemIsVideo {
                if hovering {
                    // Don't start preview during rubber band selection or drag
                    guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    suppressHoverExit = false
                    videoPreview.beginHover(
                        itemId: item.id,
                        frame: globalFrame,
                        patternNames: item.analysisResult?.patterns.prefix(5).map(\.name) ?? [],
                        isAnalyzing: item.isAnalyzing,
                        hasAnalysisError: !item.isAnalyzing && item.analysisError != nil
                    )
                    hoverTask = Task {
                        try? await Task.sleep(for: .milliseconds(200))
                        let storage = MediaStorageService.shared
                        guard !Task.isCancelled,
                              storage.mediaDownloadState(filename: item.filename) == .downloaded else { return }
                        // Only arm the suppress flag when actually creating a new preview —
                        // re-entering an already-previewing item won't spawn a new layer.
                        if videoPreview.activeItemId != item.id {
                            suppressHoverExit = true
                        }
                        videoPreview.startPreview(
                            itemId: item.id,
                            url: storage.mediaURL(filename: item.filename),
                            frame: globalFrame,
                            patternNames: item.analysisResult?.patterns.prefix(5).map(\.name) ?? [],
                            isAnalyzing: item.isAnalyzing,
                            hasAnalysisError: !item.isAnalyzing && item.analysisError != nil
                        )
                    }
                } else if usesFloatingHoverOverlay {
                    // The floating NSView causes one spurious onHover(false) when it
                    // first appears. Suppress that single exit; subsequent exits are genuine.
                    if suppressHoverExit {
                        suppressHoverExit = false
                        if mouseIsInsideGridItem() {
                            // Genuinely spurious exit — poll for real exit since
                            // macOS won't send another onHover(false).
                            hoverTask = Task {
                                while !Task.isCancelled {
                                    try? await Task.sleep(for: .milliseconds(100))
                                    guard !Task.isCancelled, videoPreview.hoverItemId == item.id else { return }
                                    if !mouseIsInsideGridItem() {
                                        videoPreview.endHover(itemId: item.id)
                                        return
                                    }
                                }
                            }
                            return
                        }
                        // Mouse already left — begin the same continuous exit as a normal leave.
                    }
                    videoPreview.endHover(itemId: item.id)
                }
            }
        }
        .overlay {
            dragSourceOverlay
        }
        // Match iOS's shared-element handoff: there must only ever be one visible copy of the
        // selected image. The hero occupies this exact hole until it returns on close.
        .opacity(
            isDeleting || isDetailSource || isOpeningDetailSource ||
            (appState.detailHidesSource && appState.detailItem == item.id) ? 0 : 1
        )
        .modifier(GridCellFrameTracker(
            itemID: item.id,
            isVideo: itemIsVideo,
            globalFrame: $globalFrame,
            detailFrame: $detailFrame
        ))
        .onChange(of: appState.detailItem) { oldId, newId in
            if newId != item.id {
                isOpeningDetailSource = false
            }
            if oldId == item.id && newId != item.id {
                // Detail dismissed — mouse may have moved, so clear stale hover state.
                isHovered = false
                suppressHoverExit = false
            }
        }
        .onChange(of: item.isAnalyzing) {
            updateVideoPreviewAnalysisState()
        }
        .onChange(of: item.analysisError) {
            updateVideoPreviewAnalysisState()
        }
        .contextMenu {
            let removeFromActiveSpace: (() -> Void)? = {
                guard let activeSpaceId, itemSpaceIds.contains(activeSpaceId) else {
                    return nil
                }
                return { onChangeSpaceMembership(effectiveIds, .remove(activeSpaceId)) }
            }()

            MediaItemContextMenu(
                spaces: spaces,
                activeSpaceId: activeSpaceId,
                currentSpaceIds: itemSpaceIds,
                bulkCount: isBulk ? selectedCount : nil,
                onToggleSpace: { spaceId in
                    onChangeSpaceMembership(effectiveIds, .toggle(spaceId))
                },
                onRemoveFromActiveSpace: removeFromActiveSpace,
                onShare: { onShare(effectiveIds, globalFrame) },
                onRedoAnalysis: { onRetryAnalysis(effectiveIds) },
                onDelete: { onDelete(effectiveIds) }
            )
        }
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return true }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { thumbnailVisible = $0 }
        .task(id: thumbnailVisible ? thumbnailRevision : nil) {
            guard thumbnailVisible, thumbnail == nil else { return }
            await loadThumbnail()
        }
        .onDisappear {
            hoverTask?.cancel()
            if usesFloatingHoverOverlay { videoPreview.stopPreview() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .thumbnailsRegenerated)) { notification in
            if let ids = notification.object as? Set<String> {
                guard ids.contains(item.id), thumbnail == nil, !isDownloading else { return }
            }
            thumbnail = nil
            loadFailed = false
            isDownloading = false
            isOnlineOnly = false
            thumbnailRevision += 1
        }
    }

    // MARK: - Glass-aware sub-views

    private var dragSourceOverlay: some View {
        GridDragSourceRepresentable(
            isSuppressed: appState.detailItem != nil,
            payloadProvider: makeDragExportPayload,
            previewImageProvider: { thumbnail },
            onDragStarted: {
                appState.isDraggingFromApp = true
                videoPreview.stopPreview()
            },
            onDragEnded: {
                appState.isDraggingFromApp = false
            }
        )
    }

    /// "Analyzing..." shimmer badge with glass on macOS 26+.
    @ViewBuilder
    private var shimmerBadge: some View {
        let base = ShimmerText("Analyzing...")
            .padding(.horizontal, 8)
            .padding(.vertical, 3)

        #if compiler(>=6.3)
        if #available(macOS 26, *) {
            base
                .glassEffect(.regular, in: .rect(cornerRadius: 10))
                .environment(\.colorScheme, .dark)
        } else {
            base
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                .environment(\.colorScheme, .dark)
        }
        #else
        base
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            .environment(\.colorScheme, .dark)
        #endif
    }

    private func hoverButtonIcon(_ systemName: String, size: CGFloat) -> some View {
        HoverActionIcon(systemName: systemName, size: size)
    }

    /// Retry analysis badge with red-tinted glass on macOS 26+.
    @ViewBuilder
    private var retryBadge: some View {
        let base = HStack(spacing: 4) {
            Image(systemName: "arrow.clockwise")
                .font(.caption2)
            Text("Retry")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)

        #if compiler(>=6.3)
        if #available(macOS 26, *) {
            base.glassEffect(.regular.tint(.red).interactive(), in: .rect(cornerRadius: 6))
        } else {
            base
                .background(.red.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        #else
        base
            .background(.red.opacity(0.7))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        #endif
    }

    /// Check if the mouse cursor is currently inside this grid item's frame.
    /// Converts AppKit window coordinates (origin bottom-left) to SwiftUI's
    /// flipped global space (origin top-left of content area).
    private func mouseIsInsideGridItem() -> Bool {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
        let mouseLoc = window.mouseLocationOutsideOfEventStream
        let contentRect = window.contentLayoutRect
        let swiftUIPoint = CGPoint(
            x: mouseLoc.x,
            y: contentRect.maxY - mouseLoc.y
        )
        return globalFrame.contains(swiftUIPoint)
    }

    private func loadThumbnail() async {
        let cache = ImageCacheService.shared
        let url = MediaStorageService.shared.thumbnailURL(id: item.id)
        var state = await cache.loadThumbnailState(id: item.id, filename: item.filename, requestCloudThumbnail: false)
        guard !Task.isCancelled else { return }
        if case .downloading = state {
            isDownloading = true
            let requester = DownloadRequester.shared
            requester.beginVisibleThumbnail(url)
            defer { requester.endVisibleThumbnail(url) }
            state = await cache.waitForThumbnail(
                id: item.id, filename: item.filename, pollInterval: .milliseconds(250), foreground: false
            )
            guard !Task.isCancelled else { return }
        }
        isOnlineOnly = false
        switch state {
        case .loaded(let loaded):
            thumbnail = loaded
            isDownloading = false
            loadFailed = false
        case .onlineOnly:
            isDownloading = false
            loadFailed = false
            isOnlineOnly = true
        case .downloading, .unavailable:
            isDownloading = false
            loadFailed = true
        }
    }

    private func makeDragExportPayload() -> GridDragExportPayload {
        GridDragExportPayload(
            draggedItem: item,
            effectiveIds: effectiveIds,
            orderedItems: orderedItems(),
            storage: MediaStorageService.shared
        )
    }

    private func updateVideoPreviewAnalysisState() {
        guard usesFloatingHoverOverlay else { return }
        videoPreview.updateAnalysisState(
            isAnalyzing: item.isAnalyzing,
            hasError: !item.isAnalyzing && item.analysisError != nil
        )
    }
}

private struct GridCellFrames: Equatable {
    let global: CGRect
    let detail: CGRect
}

private struct GridCellFrameTracker: ViewModifier {
    let itemID: String
    let isVideo: Bool
    @Binding var globalFrame: CGRect
    @Binding var detailFrame: CGRect

    @Environment(AppState.self) private var appState
    @Environment(VideoPreviewManager.self) private var videoPreview

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: GridCellFrames.self) { proxy in
                GridCellFrames(
                    global: proxy.frame(in: .global),
                    detail: proxy.frame(in: .named(DetailCoordinateSpace.splitViewRoot))
                )
            } action: { frames in
                // Skip subpoint updates while the grid scrolls or resizes.
                let globalChanged = abs(frames.global.minX - globalFrame.minX) > 1 ||
                    abs(frames.global.minY - globalFrame.minY) > 1 ||
                    abs(frames.global.width - globalFrame.width) > 1 ||
                    abs(frames.global.height - globalFrame.height) > 1
                let detailChanged = abs(frames.detail.minX - detailFrame.minX) > 1 ||
                    abs(frames.detail.minY - detailFrame.minY) > 1 ||
                    abs(frames.detail.width - detailFrame.width) > 1 ||
                    abs(frames.detail.height - detailFrame.height) > 1
                guard globalChanged || detailChanged else { return }
                if globalChanged {
                    globalFrame = frames.global
                    if isVideo && videoPreview.hoverItemId == itemID {
                        videoPreview.updateGridFrame(frames.global)
                    }
                }
                if detailChanged {
                    detailFrame = frames.detail
                    updateDetailTarget()
                }
            }
            .onChange(of: appState.detailItem) { _, _ in updateDetailTarget() }
            .onChange(of: appState.detailGridViewport) { _, _ in
                if appState.detailItem == itemID { updateDetailTarget() }
            }
            .onDisappear {
                if appState.detailGridTarget?.itemID == itemID {
                    appState.detailGridTarget = nil
                }
            }
    }

    private func updateDetailTarget() {
        guard appState.detailItem == itemID else { return }
        // Keep the click-time target until the first geometry deliveries arrive.
        guard detailFrame.width > 0, detailFrame.height > 0,
              appState.detailGridViewport.width > 0, appState.detailGridViewport.height > 0 else { return }
        let visible = detailFrame.intersection(appState.detailGridViewport)
        let target: DetailGridTarget? = if !visible.isNull,
                                           visible.width * visible.height >= detailFrame.width * detailFrame.height * 0.5 {
            DetailGridTarget(itemID: itemID, frame: detailFrame)
        } else {
            nil
        }
        if appState.detailGridTarget != target {
            appState.detailGridTarget = target
        }
    }
}

// MARK: - Grid Drag Export

struct GridDragExportPayload {
    let orderedIds: [String]
    let fileURLs: [URL]
    let internalString: String

    init(
        draggedItem: MediaItem,
        effectiveIds: Set<String>,
        orderedItems: [MediaItem],
        storage: MediaStorageService
    ) {
        let selectedItems = orderedItems.filter { item in
            effectiveIds.contains(item.id) && !item.isDeleted
        }
        let exportItems = selectedItems.isEmpty ? [draggedItem] : selectedItems
        let allOriginalsAvailable = !storage.isUsingiCloud || storage.keepsOriginalsDownloaded
            || exportItems.allSatisfy { storage.mediaDownloadState(filename: $0.filename) == .downloaded }

        self.orderedIds = exportItems.map(\.id)
        self.fileURLs = allOriginalsAvailable ? exportItems.map { storage.mediaURL(filename: $0.filename) } : []
        self.internalString = "snapwell:" + orderedIds.joined(separator: ",")
    }
}

private struct GridDragSourceRepresentable: NSViewRepresentable {
    let isSuppressed: Bool
    let payloadProvider: () -> GridDragExportPayload
    let previewImageProvider: () -> NSImage?
    let onDragStarted: () -> Void
    let onDragEnded: () -> Void

    func makeNSView(context: Context) -> GridDragSourceView {
        let view = GridDragSourceView(
            payloadProvider: payloadProvider,
            previewImageProvider: previewImageProvider,
            onDragStarted: onDragStarted,
            onDragEnded: onDragEnded
        )
        view.isSuppressed = isSuppressed
        return view
    }

    func updateNSView(_ nsView: GridDragSourceView, context: Context) {
        nsView.isSuppressed = isSuppressed
        nsView.payloadProvider = payloadProvider
        nsView.previewImageProvider = previewImageProvider
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
    }
}

private final class GridDragSourceView: NSView, NSDraggingSource {
    var payloadProvider: () -> GridDragExportPayload
    var previewImageProvider: () -> NSImage?
    var onDragStarted: () -> Void
    var onDragEnded: () -> Void

    var isSuppressed = false

    private var monitor: Any?
    private var mouseDownPoint: NSPoint?
    private var dragStarted = false
    private var isInternalDrag = false

    init(
        payloadProvider: @escaping () -> GridDragExportPayload,
        previewImageProvider: @escaping () -> NSImage?,
        onDragStarted: @escaping () -> Void,
        onDragEnded: @escaping () -> Void
    ) {
        self.payloadProvider = payloadProvider
        self.previewImageProvider = previewImageProvider
        self.onDragStarted = onDragStarted
        self.onDragEnded = onDragEnded
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    override func removeFromSuperview() {
        removeMonitor()
        super.removeFromSuperview()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        mouseDownPoint = nil
        dragStarted = false
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        // Full-screen detail overlay is open: let events pass through to
        // SwiftUI's .onDrag on DetailItemView instead of dragging the grid
        // cell beneath the overlay.
        if isSuppressed {
            mouseDownPoint = nil
            dragStarted = false
            return event
        }
        switch event.type {
        case .leftMouseDown:
            guard contains(event) else { return event }
            mouseDownPoint = event.locationInWindow
            dragStarted = false
            return event

        case .leftMouseDragged:
            guard let mouseDownPoint else { return event }
            if dragStarted { return nil }

            let dx = event.locationInWindow.x - mouseDownPoint.x
            let dy = event.locationInWindow.y - mouseDownPoint.y
            guard dx * dx + dy * dy >= 25 else { return event }

            beginDrag(with: event)
            dragStarted = true
            return nil

        case .leftMouseUp:
            mouseDownPoint = nil
            dragStarted = false
            return event

        default:
            return event
        }
    }

    private func contains(_ event: NSEvent) -> Bool {
        guard event.window === window else { return false }
        return bounds.contains(convert(event.locationInWindow, from: nil))
    }

    private func beginDrag(with event: NSEvent) {
        let payload = payloadProvider()
        isInternalDrag = payload.fileURLs.isEmpty
        let previewImage = previewImageProvider()
        let dragURLs: [URL?] = isInternalDrag ? [nil] : payload.fileURLs.map(Optional.some)
        let draggingItems = dragURLs.enumerated().map { index, url in
            let pasteboardItem = NSPasteboardItem()
            if let url { pasteboardItem.setString(url.absoluteString, forType: .fileURL) }
            if index == 0 {
                pasteboardItem.setString(payload.internalString, forType: .string)
            }

            let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
            let image = previewImage
                ?? url.map { NSWorkspace.shared.icon(forFile: $0.path) }
                ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
                ?? NSImage(size: CGSize(width: 64, height: 64))
            draggingItem.setDraggingFrame(draggingFrame(for: image, index: index), contents: image)
            return draggingItem
        }

        onDragStarted()
        let session = beginDraggingSession(with: draggingItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    private func draggingFrame(for image: NSImage, index: Int) -> NSRect {
        let maxWidth: CGFloat = 96
        let fallbackSize = CGSize(width: maxWidth, height: 64)
        let imageSize = image.size
        let size: CGSize
        if imageSize.width > 0, imageSize.height > 0 {
            let scale = maxWidth / imageSize.width
            size = CGSize(width: maxWidth, height: max(1, imageSize.height * scale))
        } else {
            size = fallbackSize
        }

        let offset = CGFloat(min(index, 4)) * 4
        return NSRect(
            x: bounds.midX - size.width / 2 + offset,
            y: bounds.midY - size.height / 2 - offset,
            width: size.width,
            height: size.height
        )
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        isInternalDrag && context == .outsideApplication ? [] : .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        mouseDownPoint = nil
        isInternalDrag = false
        dragStarted = false
        onDragEnded()
    }
}

// MARK: - Shimmer Text

/* ─────────────────────────────────────────────────────────
 * SHIMMER ANIMATION
 *
 * A bright band sweeps left → right across the text in a
 * 2.5s cycle. The gradient starts fully off-screen left
 * (-0.6) and exits fully off-screen right (1.6), so the
 * highlight enters and leaves smoothly with no pop-in.
 * The loop-point jump is invisible (both ends off-screen).
 *
 * Gradient band width: 0.8 (phase ± 0.4)
 * Brightness:  base 0.5 → peak 1.0 → base 0.5
 * ───────────────────────────────────────────────────────── */

private enum ShimmerConfig {
    static let cycle: Double = 1.5     // seconds per sweep
    static let bandHalf: CGFloat = 0.4 // half-width of bright band
    static let rangeStart: CGFloat = -0.6
    static let rangeEnd: CGFloat = 1.6
    static let baseBrightness: CGFloat = 0.5
    static let peakBrightness: CGFloat = 1.0
}

struct ShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        if reduceMotion {
            Text(text)
                .font(.callout)
                .foregroundStyle(.white.opacity(ShimmerConfig.peakBrightness))
        } else {
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: ShimmerConfig.cycle)
                    / ShimmerConfig.cycle
                let phase = t * (ShimmerConfig.rangeEnd - ShimmerConfig.rangeStart)
                    + ShimmerConfig.rangeStart

                Text(text)
                    .font(.callout)
                    .foregroundStyle(
                        .linearGradient(
                            colors: [
                                .white.opacity(ShimmerConfig.baseBrightness),
                                .white.opacity(ShimmerConfig.peakBrightness),
                                .white.opacity(ShimmerConfig.baseBrightness),
                            ],
                            startPoint: .init(x: phase - ShimmerConfig.bandHalf, y: 0.5),
                            endPoint: .init(x: phase + ShimmerConfig.bandHalf, y: 0.5)
                        )
                    )
            }
        }
    }
}
