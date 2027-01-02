import SwiftUI
import SwiftData
import AVFoundation

enum DetailCoordinateSpace {
    static let splitViewRoot = "DetailSplitViewRoot"
}

/* ─────────────────────────────────────────────────────────
 * DETAIL ITEM VIEW
 *
 * Pushed via NavigationStack with .navigationTransition(.zoom).
 * Shows full-resolution image/video with metadata, swipe
 * navigation between items, and pinch-to-zoom.
 *
 * Video playback is self-contained — owns its own AVPlayer.
 * Grid hover previews are handled separately by FloatingVideoLayer.
 * ───────────────────────────────────────────────────────── */

private enum DetailTransitionPhase {
    case opening
    case settled
    case closingToGrid
    case closingCentered

    var isClosing: Bool {
        self == .closingToGrid || self == .closingCentered
    }
}

private struct DetailOpeningLayout: Equatable {
    let size: CGSize
    let origin: CGPoint
}

/// The source bitmap is sliced once per transition or window size, never during the flight.
private struct PreparedHeroImageView: View {
    let image: NSImage
    let size: CGSize

    var body: some View {
        let drawRect = TopCroppedImage.drawRect(for: image.size, in: size)
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: drawRect.width, height: drawRect.height)
                    .offset(x: drawRect.minX, y: drawRect.minY)
                    .allowsHitTesting(false)
            }
            .clipped()
            .contentShape(Rectangle())
    }
}

/// Interpolates one rectangle for the bitmap, clipping box, and position.
/// Separate implicit frame animations can briefly show the image at two scales.
private struct HeroFlightView<Content: View>: View, @MainActor Animatable {
    var frame: CGRect
    @ViewBuilder let content: (CGSize) -> Content

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(frame.minX, frame.minY),
                AnimatablePair(frame.width, frame.height)
            )
        }
        set {
            frame = CGRect(
                x: newValue.first.first,
                y: newValue.first.second,
                width: newValue.second.first,
                height: newValue.second.second
            )
        }
    }

    var body: some View {
        content(frame.size)
            .position(x: frame.midX, y: frame.midY)
    }
}

struct DetailItemView: View {
    let incomingItems: [MediaItem]
    let orderingGeneration: Int
    let startItemId: String
    let sourceFrame: CGRect
    let onClose: () -> Void
    let onCurrentItemChanged: ((String) -> Void)?
    let onShare: ((String, CGRect) -> Void)?
    let onRedoAnalysis: ((String) -> Void)?
    let onDelete: ((String) -> Void)?
    let onChangeSpaceMembership: ((String, SpaceMembershipAction) -> Void)?
    let spaces: [Space]
    let activeSpaceId: String?

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var items: [MediaItem]
    @State private var currentIndex: Int
    @State private var gifURL: URL?
    @State private var image: NSImage?
    @State private var heroImage: NSImage?
    @State private var preparedHeroImage: NSImage?
    @State private var preparedHeroSourceID: ObjectIdentifier?
    @State private var preparedHeroTallness: CGFloat = 0
    /// Full-res bitmap that finished loading mid-hero. Held until the flight lands — see
    /// `loadFullResImageFor`.
    @State private var pendingFullResImage: NSImage?
    @State private var mediaLoadStatus = MediaLoadStatus.idle
    @State private var swipeOffset: CGFloat = 0
    @State private var isNavigating = false
    @State private var adjacentImages: [String: NSImage] = [:]
    @State private var loadTask: Task<Void, Never>?
    @State private var lastWindowWidth: CGFloat = 800
    @State private var lastWindowSize: CGSize = .zero
    @State private var detailColumnLeadingInset: CGFloat = 0
    /// Height of the toolbar covering the top of the viewer, which draws underneath it.
    @State private var toolbarInset: CGFloat = 0
    @State private var trackpadScroll = TrackpadScrollState()
    @State private var overChapters = false
    @State private var scrollOffset: CGFloat = 0
    @State private var navigationFallbackTask: Task<Void, Never>?
    @State private var navigationGeneration = 0
    @State private var isZoomed = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var zoomPanDelta: CGSize = .zero

    @State private var phase: DetailTransitionPhase = .opening
    /// Animatable endpoint; phase owns interaction and content lifecycle.
    @State private var heroAtDestination = false
    @State private var openingEndFrameInRoot: CGRect?
    @State private var openingTask: Task<Void, Never>?
    @State private var frozenCloseTarget: CGRect?
    @State private var frozenHeroStartFrame: CGRect?
    @State private var retainScrolledContent = false

    // Video playback — owned by this view
    @State private var videoPlayer: AVPlayer?
    @State private var videoLoopObserver: NSObjectProtocol?

    @FocusState private var isFocused: Bool

    private var currentItem: MediaItem { items[currentIndex] }

    /// Another device or an AI app can delete the item while it's open. Its values can't be read then.
    private var isShowingItem: Bool { items.indices.contains(currentIndex) && !currentItem.isRemoved }

    private func isShowing(_ id: String) -> Bool { isShowingItem && currentItem.id == id }

    private var pageTravelDistance: CGFloat {
        lastWindowWidth + detailColumnLeadingInset
    }

    init(
        items: [MediaItem],
        orderingGeneration: Int = 0,
        startItemId: String,
        sourceFrame: CGRect,
        openingImage: NSImage?,
        onClose: @escaping () -> Void,
        onCurrentItemChanged: ((String) -> Void)? = nil,
        onShare: ((String, CGRect) -> Void)? = nil,
        onRedoAnalysis: ((String) -> Void)? = nil,
        onDelete: ((String) -> Void)? = nil,
        onChangeSpaceMembership: ((String, SpaceMembershipAction) -> Void)? = nil,
        spaces: [Space] = [],
        activeSpaceId: String? = nil
    ) {
        let startIndex = items.firstIndex(where: { $0.id == startItemId }) ?? 0
        self.incomingItems = items
        self.orderingGeneration = orderingGeneration
        _items = State(initialValue: items)
        self.startItemId = startItemId
        self.sourceFrame = sourceFrame
        self.onClose = onClose
        _currentIndex = State(initialValue: startIndex)
        let initialImage = openingImage ?? ImageCacheService.shared.image(forKey: startItemId)
        _image = State(initialValue: initialImage)
        _heroImage = State(initialValue: initialImage)
        self.onCurrentItemChanged = onCurrentItemChanged
        self.onShare = onShare
        self.onRedoAnalysis = onRedoAnalysis
        self.onDelete = onDelete
        self.onChangeSpaceMembership = onChangeSpaceMembership
        self.spaces = spaces
        self.activeSpaceId = activeSpaceId
    }

    var body: some View {
        if isShowingItem {
            viewer
        } else {
            Color.clear.onAppear(perform: closeAfterRemoval)
        }
    }

    private var viewer: some View {
        // Backdrop — outside GeometryReader so it can extend under the toolbar
        ZStack {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                (colorScheme == .dark ? Color.black : Color.white).opacity(0.55)
            }
            .opacity(phase == .settled || heroAtDestination ? 1.0 : 0.0)
            .ignoresSafeArea()
            .onTapGesture { triggerClose() }

        GeometryReader { geo in
            let windowSize = geo.size
            let detailColumnOrigin = geo.frame(in: .named(DetailCoordinateSpace.splitViewRoot)).origin
            let openingLayout = DetailOpeningLayout(size: windowSize, origin: detailColumnOrigin)
            let finalFrame = computeImageFrame(windowSize: windowSize, item: currentItem)
            let gridTarget = phase == .closingToGrid ? (frozenCloseTarget ?? sourceFrame) : sourceFrame
            let localGridTarget = gridTarget.offsetBy(dx: -detailColumnOrigin.x, dy: -detailColumnOrigin.y)
            let localOpeningEndFrame = openingEndFrameInRoot?
                .offsetBy(dx: -detailColumnOrigin.x, dy: -detailColumnOrigin.y)
            let centeredTarget = finalFrame.insetBy(dx: finalFrame.width * 0.06, dy: finalFrame.height * 0.06)
            let smallFrame = phase == .closingCentered ? centeredTarget : localGridTarget
            let expandedFrame = phase.isClosing
                ? (frozenHeroStartFrame ?? finalFrame)
                : (phase == .opening ? (localOpeningEndFrame ?? finalFrame) : finalFrame)
            let currentFrame = heroAtDestination ? expandedFrame : smallFrame

            ZStack {
                // Adjacent images for swipe navigation (only in settled phase)
                if phase == .settled {
                    if currentIndex > 0, !items[currentIndex - 1].isRemoved {
                        adjacentItemView(for: items[currentIndex - 1], windowSize: windowSize)
                            .offset(x: -pageTravelDistance + swipeOffset)
                    }
                    if currentIndex < items.count - 1, !items[currentIndex + 1].isRemoved {
                        adjacentItemView(for: items[currentIndex + 1], windowSize: windowSize)
                            .offset(x: pageTravelDistance + swipeOffset)
                    }
                }

                if phase == .settled || (phase.isClosing && retainScrolledContent) {
                    // SETTLED PHASE: ScrollView with image + metadata, swipe navigation
                    let settledFrame = computeSettledImageFrame(windowSize: windowSize, item: currentItem)
                    ScrollViewReader { scroll in
                        settledContent(imageFrame: settledFrame, heroFrame: finalFrame, windowSize: windowSize, scroll: scroll)
                    }
                        .offset(x: swipeOffset)
                        .opacity(phase == .settled || heroAtDestination ? 1 : 0)
                        .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.18), value: heroAtDestination)
                }
                if phase != .settled {
                    HeroFlightView(frame: currentFrame) { size in
                        Group {
                            if let prepared = preparedHeroImage ?? heroImage {
                                PreparedHeroImageView(image: prepared, size: size)
                            } else {
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(Color.snapMuted)
                                    .frame(width: size.width, height: size.height)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: heroAtDestination ? 16 : 12))
                        .onTapGesture { triggerClose() }
                        .opacity(phase == .closingCentered && !heroAtDestination ? 0 : 1)
                    }
                }
            }
            .frame(width: windowSize.width, height: windowSize.height)
            .clipped()
            .onChange(of: windowSize) { _, size in
                lastWindowWidth = size.width
                lastWindowSize = size
                prepareHeroImage(for: size)
            }
            .onChange(of: detailColumnOrigin.x) { _, x in
                detailColumnLeadingInset = max(0, x)
            }
            .onChange(of: openingLayout) { _, layout in
                scheduleOpening(for: layout)
            }
            .onAppear {
                lastWindowWidth = windowSize.width
                lastWindowSize = windowSize
                detailColumnLeadingInset = max(0, detailColumnOrigin.x)
                prepareHeroImage(for: windowSize)
                scheduleOpening(for: openingLayout)
            }
        } // GeometryReader
        .ignoresSafeArea(edges: .top)
        } // ZStack (backdrop + content)
        .onGeometryChange(for: CGFloat.self) { geo in
            geo.safeAreaInsets.top
        } action: { inset in
            toolbarInset = inset
        }
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(.escape) {
            if appState.comments.draft != nil {
                appState.comments.cancelDraft()
            } else if appState.comments.dismiss() {
                // Closes the comment first.
            } else if isZoomed {
                resetZoom()
            } else {
                triggerClose()
            }
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard appState.comments.draft == nil && phase == .settled && !isNavigating && !isZoomed else { return .ignored }
            navigateTo(currentIndex - 1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard appState.comments.draft == nil && phase == .settled && !isNavigating && !isZoomed else { return .ignored }
            navigateTo(currentIndex + 1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "cC"), phases: .down) { press in
            guard appState.comments.draft == nil, canComment else { return .ignored }
            switch press.modifiers.subtracting([.capsLock, .numericPad]) {
            case []: appState.comments.startPlacing()
            case .shift: appState.comments.togglePins()
            default: return .ignored
            }
            return .handled
        }
        .onChange(of: appState.comments.draft == nil) { _, isDone in
            // The text field had the keyboard.
            if isDone { isFocused = true }
        }
        .onChange(of: currentItem.id) { appState.comments.reset() }
        .onReceive(NotificationCenter.default.publisher(for: .closeDetail, object: appState)) { _ in
            triggerClose()
        }
        .onReceive(NotificationCenter.default.publisher(for: .thumbnailsRegenerated)) { notification in
            guard image == nil, videoPlayer == nil, !phase.isClosing,
                  let ids = notification.object as? Set<String>, ids.contains(currentItem.id)
            else { return }
            let (id, filename) = (currentItem.id, currentItem.filename)
            Task {
                guard let preview = await ImageCacheService.shared.loadLocalThumbnail(id: id, filename: filename),
                      isShowing(id), !phase.isClosing, image == nil, videoPlayer == nil
                else { return }
                image = preview
            }
        }
        .onChange(of: incomingItems.count) {
            // The items beside this one may have changed.
            guard phase == .settled, !isNavigating else { return }
            preloadAdjacentImages()
        }
        .onChange(of: orderingGeneration) {
            guard !phase.isClosing, isShowingItem,
                  let index = incomingItems.firstIndex(where: { $0.id == currentItem.id }) else { return }
            navigationGeneration += 1
            navigationFallbackTask?.cancel()
            isNavigating = false
            swipeOffset = 0
            items = incomingItems
            currentIndex = index
            appState.detailGridTarget = nil
            preloadAdjacentImages()
        }
        // Trackpad scroll for swipe navigation
        .onChange(of: trackpadScroll.cumulativeOffset) { _, offset in
            guard !overChapters, phase == .settled && !isNavigating && !isZoomed && items.count > 1 else { return }
            var proposed = offset
            if (currentIndex == 0 && proposed > 0) ||
               (currentIndex == items.count - 1 && proposed < 0) {
                proposed *= 0.3
            }
            swipeOffset = proposed
        }
        // Trackpad two-finger scroll for zoom panning
        .onChange(of: trackpadScroll.scrollDelta) { _, delta in
            guard isZoomed else { return }
            zoomPanDelta = delta
        }
        .onChange(of: trackpadScroll.phase) { _, scrollPhase in
            guard scrollPhase == .ended else { return }
            if isZoomed {
                zoomPanDelta = .zero
                trackpadScroll.reset()
            } else if phase == .settled && !isNavigating && items.count > 1 {
                evaluateSwipeEnd()
                trackpadScroll.reset()
            } else {
                trackpadScroll.reset()
                if !isNavigating {
                    withAnimation(SnapSpring.standard(reduced: reduceMotion)) { swipeOffset = 0 }
                }
            }
        }
        .onChange(of: isZoomed) { _, zoomed in
            trackpadScroll.trackBothAxes = zoomed
            trackpadScroll.reset()
            zoomPanDelta = .zero
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .settled && !isZoomed {
                trackpadScroll.activate()
            } else {
                trackpadScroll.deactivate()
            }
        }
        .onAppear {
            isFocused = true
        }
        .onDisappear {
            openingTask?.cancel()
            trackpadScroll.deactivate()
            cleanupVideo()
            loadTask?.cancel()
            navigationFallbackTask?.cancel()
        }
    }

    // MARK: - Hero Phase

    /// Wait for the detail geometry to stop changing, then freeze both animation endpoints.
    /// The first layout after launch or import can still change while the overlay is inserted.
    private func scheduleOpening(for layout: DetailOpeningLayout) {
        guard phase == .opening, openingEndFrameInRoot == nil,
              layout.size.width > 0, layout.size.height > 0,
              sourceFrame.width > 0, sourceFrame.height > 0 else { return }
        openingTask?.cancel()
        openingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            guard !Task.isCancelled, phase == .opening, isShowingItem else { return }

            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                openingEndFrameInRoot = computeImageFrame(windowSize: layout.size, item: currentItem)
                    .offsetBy(dx: layout.origin.x, dy: layout.origin.y)
                lastWindowWidth = layout.size.width
                lastWindowSize = layout.size
                prepareHeroImage(for: layout.size)
            }
            // Render the frozen source once before starting the flight.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, phase == .opening, isShowingItem else { return }
            await openHero()
        }
    }

    /// The visible grid bitmap stays fixed for the flight; full resolution waits for handoff.
    private func openHero() async {
        let openingID = currentItem.id
        startLoadingCurrentItem()
        preloadAdjacentImages()
        withAnimation(SnapSpring.hero(reduced: reduceMotion)) {
            heroAtDestination = true
        } completion: {
            guard phase == .opening, isShowing(openingID) else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                image = heroImage ?? image
                phase = .settled
            }
            applyPendingFullResolution(for: openingID)
        }
    }

    // MARK: - Settled Phase

    /// ScrollView layout with image + metadata. Used after the hero animation completes.
    @ViewBuilder
    private func settledContent(imageFrame: CGRect, heroFrame: CGRect, windowSize: CGSize, scroll: ScrollViewProxy) -> some View {
        // The first viewport belongs to the media, even for small images.
        // Metadata begins just below it and is reached by scrolling.
        let imageBottom = heroFrame.minY + imageFrame.height
        let metadataGap = max(56, windowSize.height - imageBottom + 24)
        let metadataWidth = min(max(windowSize.width - 72, 0), 980)

        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Spacer()
                    .frame(height: heroFrame.minY)
                    .id(VideoChapterList.playerAnchor)

                Group {
                    if currentItem.isVideo {
                        videoContent(frame: imageFrame)
                    } else if let image {
                        ZoomableImageView(
                            image: image,
                            gifURL: phase == .settled && gifURL?.lastPathComponent == currentItem.filename ? gifURL : nil,
                            frameSize: CGSize(width: imageFrame.width, height: imageFrame.height),
                            windowSize: windowSize,
                            zoomScale: $zoomScale,
                            isZoomed: $isZoomed,
                            trackpadPanDelta: $zoomPanDelta,
                            reduceMotion: reduceMotion,
                            onTap: { if !appState.comments.dismiss() { triggerClose() } },
                            comments: appState.comments,
                            itemId: currentItem.id
                        )
                    } else {
                        mediaPlaceholder
                            .frame(width: imageFrame.width, height: imageFrame.height)
                    }
                }
                .onDrag { makeDragProvider() } preview: { dragPreview }
                .contextMenu { detailContextMenu(frame: imageFrame) }
                .overlay(alignment: image == nil && videoPlayer == nil ? .center : .bottomTrailing) {
                    if phase == .settled, !isNavigating {
                        mediaStatusView
                    }
                }

                DetailMetadataSection(
                    item: currentItem,
                    compact: windowSize.width < 900,
                    image: image,
                    comments: currentItem.isVideo ? [] : appState.comments.store.comments(on: currentItem.id),
                    onOpenComment: { comment in
                        appState.comments.open(comment)
                        revealComment(with: scroll)
                    },
                    player: videoPlayer, scroll: scroll, overChapters: $overChapters,
                    onRetryAnalysis: { onRedoAnalysis?(currentItem.id) }
                ) { pattern in
                    appState.searchText = pattern
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        triggerClose {
                            NotificationCenter.default.post(name: .focusSearch, object: nil)
                        }
                    }
                }
                .frame(width: metadataWidth)
                .padding(.top, metadataGap)
                .opacity(isZoomed ? 0 : 1)
                .animation(SnapSpring.fast, value: isZoomed)

                SimilarItemsSection(item: currentItem, width: metadataWidth) { item, _ in
                    showSimilar(item)
                }
                .frame(width: metadataWidth)
                .padding(.bottom, 64)
                .opacity(isZoomed ? 0 : 1)
                .animation(SnapSpring.fast, value: isZoomed)
            }
            .frame(maxWidth: .infinity)
            // Covers the gutters beside the media and the gaps around the
            // metadata. Sits behind the content, so the image, video controls
            // and metadata still get first claim on a click.
            .background { backgroundCloseTap }
            .background(alignment: .top) {
                CommentScrollTarget(
                    comment: appState.comments.openComment(on: currentItem.id),
                    imageTop: heroFrame.minY, imageHeight: imageFrame.height, viewportHeight: windowSize.height
                )
            }
        }
        // Covers whatever viewport is left when the content is shorter than
        // the window — the VStack background only spans the content itself.
        .background { backgroundCloseTap }
        .scrollDisabled(isZoomed || phase != .settled)
        .scrollIndicators(.automatic)
        .defaultScrollAnchor(.top)
        #if compiler(>=6.3)
        .modifier(SoftScrollEdgeModifier())
        #endif
        .id(currentItem.id)
        .accessibilityIdentifier("detail-scroll")
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            geo.contentOffset.y
        } action: { _, offset in
            scrollOffset = offset
        }
        .onAppear {
            // A search result can open at a comment far down a tall image.
            if appState.comments.openComment(on: currentItem.id) != nil { revealComment(with: scroll) }
        }
        .imageCommentBubble(
            session: appState.comments, itemId: currentItem.id, topInset: toolbarInset,
            onDelete: { appState.comments.delete($0) }
        )
        .overlay(alignment: .bottom) {
            if appState.comments.isPlacing {
                ImageCommentHint()
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: appState.comments.isPlacing)
    }

    private var canComment: Bool {
        phase == .settled && !isNavigating && !currentItem.isVideo && image != nil
    }

    private func revealComment(with scroll: ScrollViewProxy) {
        Task { @MainActor in
            // The scroll target moves to the comment first.
            try? await Task.sleep(for: .milliseconds(30))
            withAnimation(SnapSpring.standard(reduced: reduceMotion)) {
                scroll.scrollTo(CommentScrollTarget.id, anchor: .top)
            }
        }
    }

    /// Click-through-to-dismiss layer for the empty space around the media.
    /// Kept transparent and always placed behind content — video playback
    /// controls own their own clicks, so the surrounding background is the
    /// only place left to click to close.
    private var backgroundCloseTap: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                if appState.comments.dismiss() { return }
                if isZoomed { resetZoom() } else { triggerClose() }
            }
    }

    // MARK: - Close

    private func resetViewState() {
        scrollOffset = 0
        pendingFullResImage = nil
        mediaLoadStatus = .idle
        isZoomed = false
        zoomScale = 1.0
        zoomPanDelta = .zero
    }

    private func triggerClose(then afterClose: (() -> Void)? = nil) {
        guard !phase.isClosing, isShowingItem else { return }
        navigationGeneration += 1
        isNavigating = false
        navigationFallbackTask?.cancel()
        loadTask?.cancel()
        startHeroClose(then: afterClose)
    }

    /// There is nothing left to fly back to the grid.
    private func closeAfterRemoval() {
        navigationGeneration += 1
        navigationFallbackTask?.cancel()
        openingTask?.cancel()
        loadTask?.cancel()
        cleanupVideo()
        appState.comments.reset()
        onClose()
    }

    private func startHeroClose(then afterClose: (() -> Void)?) {
        guard phase == .opening || phase == .settled else { return }
        appState.comments.reset()
        let closingID = currentItem.id
        let startingFrame = computeImageFrame(windowSize: lastWindowSize, item: currentItem)
        // Follow the media's scrolled position. Once it is entirely above the
        // viewport, begin just outside the top edge so a deep scroll does not
        // turn the short flight into thousands of points of invisible travel.
        let scrolledY = startingFrame.minY - max(0, scrollOffset)
        frozenHeroStartFrame = CGRect(
            x: startingFrame.minX + swipeOffset,
            y: max(scrolledY, -startingFrame.height),
            width: startingFrame.width,
            height: startingFrame.height
        )
        retainScrolledContent = phase == .settled && scrollOffset > 4

        if currentItem.isVideo && !retainScrolledContent {
            cleanupVideo()
        }

        let visibleTarget = appState.detailGridTarget.flatMap { target -> CGRect? in
            target.itemID == closingID ? target.frame : nil
        }
        frozenCloseTarget = visibleTarget
        heroImage = ImageCacheService.shared.image(forKey: closingID) ?? image

        // Show the same image at the settled frame before shrinking it.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            if !retainScrolledContent { resetViewState() }
            phase = visibleTarget == nil ? .closingCentered : .closingToGrid
            heroAtDestination = true
        }
        prepareHeroImage(for: lastWindowSize)

        withAnimation(visibleTarget == nil ? .easeOut(duration: reduceMotion ? 0.15 : 0.2) : SnapSpring.hero(reduced: reduceMotion)) {
            heroAtDestination = false
        } completion: {
            guard phase.isClosing, isShowing(closingID) else { return }
            if currentItem.isVideo { cleanupVideo() }
            onClose()
            afterClose?()
        }
    }

    // MARK: - Video Content

    @ViewBuilder
    private func videoContent(frame: CGRect) -> some View {
        ZStack {
            if let player = videoPlayer {
                VideoPlayerNSView(player: player)
                    .frame(width: frame.width, height: frame.height)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay {
                        VideoControlsOverlay(player: player, moments: currentItem.videoMoments,
                                             matches: Set(currentItem.matchingMoments(appState.searchText).map(\.seconds)))
                    }
            } else if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                mediaPlaceholder
            }
        }
        .frame(width: frame.width, height: frame.height)
    }

    // MARK: - Video Player Management

    private func startVideoPlayer(url: URL) {
        cleanupVideo()
        let player = AVPlayer(url: url)
        player.isMuted = !appState.videoAudioEnabled
        videoPlayer = player

        videoLoopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }

        player.playMoment(currentItem.matchingMoments(appState.searchText).first)
    }

    private func cleanupVideo() {
        if let observer = videoLoopObserver {
            NotificationCenter.default.removeObserver(observer)
            videoLoopObserver = nil
        }
        videoPlayer?.pause()
        videoPlayer = nil
    }

    // MARK: - Swipe Evaluation

    private func evaluateSwipeEnd() {
        let threshold: CGFloat = 30
        let offset = swipeOffset

        if offset < -threshold && currentIndex < items.count - 1 {
            navigateTo(currentIndex + 1)
        } else if offset > threshold && currentIndex > 0 {
            navigateTo(currentIndex - 1)
        } else {
            withAnimation(SnapSpring.standard(reduced: reduceMotion)) {
                swipeOffset = 0
            }
        }
    }

    // MARK: - Navigation

    private func dropRemovedItems() {
        guard !isNavigating, let live = items.droppingRemoved(keeping: currentIndex) else { return }
        items = live.items
        currentIndex = live.index
    }

    private func navigateTo(_ requestedIndex: Int) {
        let step = requestedIndex - currentIndex
        dropRemovedItems()
        let newIndex = currentIndex + step
        guard phase == .settled, !isNavigating,
              newIndex >= 0, newIndex < items.count, newIndex != currentIndex else {
            withAnimation(SnapSpring.standard(reduced: reduceMotion)) { swipeOffset = 0 }
            return
        }
        isNavigating = true
        navigationGeneration += 1
        let generation = navigationGeneration
        let direction: CGFloat = newIndex > currentIndex ? -1 : 1
        let oldItem = currentItem

        if oldItem.isVideo {
            cleanupVideo()
        }

        withAnimation(SnapSpring.standard(reduced: reduceMotion)) {
            swipeOffset = direction * pageTravelDistance
        } completion: {
            self.completeNavigation(to: newIndex, generation: generation)
        }

        navigationFallbackTask?.cancel()
        navigationFallbackTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            completeNavigation(to: newIndex, generation: generation)
        }
    }

    /// Places the item after the current one, so that going back returns here.
    private func showSimilar(_ item: MediaItem) {
        let currentID = currentItem.id
        guard phase == .settled, !isNavigating, !isZoomed, item.id != currentID else { return }
        dropRemovedItems()
        var reordered = items.filter { $0.id != item.id }
        guard let index = reordered.firstIndex(where: { $0.id == currentID }) else { return }
        reordered.insert(item, at: index + 1)
        items = reordered
        currentIndex = index
        navigateTo(index + 1)
    }

    private func completeNavigation(to newIndex: Int, generation: Int) {
        guard phase == .settled, isNavigating, navigationGeneration == generation else { return }
        navigationFallbackTask?.cancel()
        guard !items[newIndex].isRemoved else {
            // It was deleted during the swipe, so stay here.
            isNavigating = false
            swipeOffset = 0
            guard isShowingItem else { return }
            startLoadingCurrentItem()
            preloadAdjacentImages()
            return
        }

        let t = Transaction(animation: nil)
        withTransaction(t) {
            currentIndex = newIndex
            swipeOffset = 0
            resetViewState()

            let newItem = items[newIndex]
            image = adjacentImages[newItem.id]
                ?? ImageCacheService.shared.image(forKey: newItem.id)
        }

        onCurrentItemChanged?(items[newIndex].id)
        appState.detailItem = items[newIndex].id

        isNavigating = false
        startLoadingCurrentItem()
        preloadAdjacentImages()
    }

    // MARK: - Item Loading

    private func startLoadingCurrentItem(retry: Bool = false) {
        loadTask?.cancel()
        loadTask = Task { await loadCurrentItem(retry: retry) }
    }

    private func loadCurrentItem(retry: Bool) async {
        guard !Task.isCancelled, isShowingItem else { return }
        let item = currentItem
        let itemID = item.id

        let storage = MediaStorageService.shared
        let downloading = storage.mediaDownloadState(filename: item.filename) == .downloading
        let downloads = DownloadRequester.shared
        if downloading { downloads.beginForegroundTransfer() }
        defer { if downloading { downloads.endForegroundTransfer() } }
        mediaLoadStatus = downloading ? .downloading : .idle
        var previewTask: Task<Void, Never>?
        defer { previewTask?.cancel() }
        if downloading, image == nil {
            // Let the smaller preview start first. A slow preview can keep loading
            // alongside the original after this short wait.
            let preview = await ImageCacheService.shared.waitForThumbnail(
                id: item.id, filename: item.filename, timeout: .milliseconds(300), pollInterval: .milliseconds(100)
            )
            guard !Task.isCancelled, isShowing(itemID), !phase.isClosing else { return }
            switch preview {
            case .loaded(let thumbnail):
                image = thumbnail
            case .downloading:
                previewTask = Task { await loadPreview(for: item) }
            case .onlineOnly, .unavailable:
                break
            }
        }

        let slowStatusTask = downloading ? Task { @MainActor in
            do { try await Task.sleep(for: .seconds(10)) }
            catch { return }
            guard !Task.isCancelled, isShowing(itemID), !phase.isClosing else { return }
            mediaLoadStatus = .downloadDelayed
        } : nil
        let mediaURL = await storage.localMediaURL(
            filename: item.filename,
            access: .fullscreen,
            retry: retry
        )
        slowStatusTask?.cancel()
        guard !Task.isCancelled, isShowing(itemID), !phase.isClosing else { return }
        guard let mediaURL else {
            mediaLoadStatus = downloading ? .downloadUnavailable : .unavailable
            return
        }
        mediaLoadStatus = .idle
        if item.isVideo {
            startVideoPlayer(url: mediaURL)
            return
        }
        gifURL = item.isGIF ? mediaURL : nil
        let loaded = await loadFullResImageFor(item, at: mediaURL)
        guard !Task.isCancelled, isShowing(itemID), !phase.isClosing else { return }
        mediaLoadStatus = loaded ? .idle : .unavailable
    }

    // MARK: - Adjacent Images

    @ViewBuilder
    private func adjacentItemView(for item: MediaItem, windowSize: CGSize) -> some View {
        let frame = computeImageFrame(windowSize: windowSize, item: item)
        let adjImage = adjacentImages[item.id] ?? ImageCacheService.shared.image(forKey: item.id)

        if let adjImage {
            TopCroppedImage(image: adjImage, size: frame.size)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .position(x: frame.midX, y: frame.midY)
        } else {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.primary.opacity(0.05))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
        }
    }

    private func preloadAdjacentImages() {
        dropRemovedItems()
        guard isShowingItem else { return }
        let keepIds = Set(
            [currentIndex - 1, currentIndex, currentIndex + 1]
                .filter { $0 >= 0 && $0 < items.count }
                .map { items[$0].id }
        )

        for key in adjacentImages.keys where !keepIds.contains(key) {
            adjacentImages.removeValue(forKey: key)
        }

        for offset in [-1, 1] {
            let idx = currentIndex + offset
            guard idx >= 0, idx < items.count else { continue }
            let adjItem = items[idx]
            let (id, filename) = (adjItem.id, adjItem.filename)
            if adjacentImages[id] != nil { continue }
            if ImageCacheService.shared.image(forKey: id) != nil { continue }

            Task {
                if let loaded = await ImageCacheService.shared.loadLocalThumbnail(id: id, filename: filename) {
                    guard !Task.isCancelled,
                          let index = items.firstIndex(where: { !$0.isRemoved && $0.id == id }),
                          abs(index - currentIndex) <= 1
                    else { return }
                    adjacentImages[id] = loaded
                }
            }
        }
    }

    // MARK: - Media Status

    private enum MediaLoadStatus {
        case idle, downloading, downloadDelayed, downloadUnavailable, unavailable
    }

    private var mediaPlaceholder: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(Color.snapMuted)
    }

    @ViewBuilder
    private var mediaStatusView: some View {
        if mediaLoadStatus != .idle {
            HStack(spacing: 10) {
                switch mediaLoadStatus {
                case .idle:
                    EmptyView()
                case .downloading:
                    Label("Downloading from iCloud…", systemImage: "icloud.and.arrow.down")
                case .downloadDelayed:
                    Label("Still downloading from iCloud…", systemImage: "icloud.and.arrow.down")
                case .downloadUnavailable:
                    Label("Couldn’t download the original", systemImage: "icloud")
                case .unavailable:
                    Label("Couldn’t open the original", systemImage: "exclamationmark.circle")
                }
                if mediaLoadStatus != .downloading {
                    Button("Retry") { startLoadingCurrentItem(retry: true) }
                        .controlSize(.small)
                }
            }
            .font(.callout)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .padding(12)
        }
    }

    // MARK: - Frame Computation

    private func prepareHeroImage(for windowSize: CGSize) {
        guard let heroImage, windowSize.width > 0, windowSize.height > 0 else {
            preparedHeroImage = nil
            preparedHeroSourceID = nil
            preparedHeroTallness = 0
            return
        }
        let finalSize = (phase == .opening ? openingEndFrameInRoot?.size : nil)
            ?? computeImageFrame(windowSize: windowSize, item: currentItem).size
        let smallSize: CGSize = if phase == .closingToGrid, let frozenCloseTarget {
            frozenCloseTarget.size
        } else if phase == .closingCentered {
            CGSize(width: finalSize.width * 0.88, height: finalSize.height * 0.88)
        } else {
            sourceFrame.size
        }
        let basis = TopCroppedImage.tallestBox(smallSize, finalSize)
        let tallness = basis.width > 0 ? basis.height / basis.width : 0
        let sourceID = ObjectIdentifier(heroImage)
        if preparedHeroSourceID == sourceID, preparedHeroTallness >= tallness {
            return
        }
        preparedHeroImage = TopCroppedImage.topSlice(of: heroImage, covering: basis)
        preparedHeroSourceID = sourceID
        preparedHeroTallness = tallness
    }

    private func applyPendingFullResolution(for itemID: String) {
        guard pendingFullResImage != nil else { return }
        Task { @MainActor in
            await Task.yield()
            guard phase == .settled, isShowing(itemID),
                  let pendingFullResImage else { return }
            image = pendingFullResImage
            self.pendingFullResImage = nil
        }
    }

    /// Tall images start just below the toolbar, so their top edge and rounded corners show.
    private var tallImageTop: CGFloat { max(40, toolbarInset + 16) }

    private func computeImageFrame(windowSize: CGSize, item: MediaItem) -> CGRect {
        let maxW = windowSize.width * 0.95
        let maxH = (windowSize.height * 0.95) - 80

        if !item.isVideo && item.aspectRatio < 0.5 {
            let w = min(CGFloat(item.width), maxW)
            let h = min(w / item.aspectRatio, max(windowSize.height - tallImageTop - 40, 1))
            return CGRect(x: (windowSize.width - w) / 2, y: tallImageTop, width: w, height: h)
        }

        let widthScale = maxW / CGFloat(item.width)
        let heightScale = maxH / CGFloat(item.height)
        let scale = item.isVideo ? min(widthScale, heightScale) : min(widthScale, heightScale, 1.0)
        let w = CGFloat(item.width) * scale
        let h = CGFloat(item.height) * scale
        return CGRect(
            x: (windowSize.width - w) / 2,
            y: (windowSize.height - h) / 2,
            width: w,
            height: h
        )
    }

    private func computeSettledImageFrame(windowSize: CGSize, item: MediaItem) -> CGRect {
        guard !item.isVideo && item.aspectRatio < 0.5 else {
            return computeImageFrame(windowSize: windowSize, item: item)
        }
        let maxW = windowSize.width * 0.95
        let w = min(CGFloat(item.width), maxW)
        let h = w / item.aspectRatio
        return CGRect(x: (windowSize.width - w) / 2, y: tallImageTop, width: w, height: h)
    }

    // MARK: - Zoom Reset

    private func resetZoom() {
        zoomPanDelta = .zero
        withAnimation(SnapSpring.standard(reduced: reduceMotion)) {
            zoomScale = 1.0
            isZoomed = false
        }
    }

    // MARK: - Image Loading

    private func loadPreview(for item: MediaItem) async {
        guard !item.isRemoved else { return }
        let itemID = item.id
        guard case .loaded(let preview) = await ImageCacheService.shared.waitForThumbnail(id: itemID, filename: item.filename),
              !Task.isCancelled, isShowing(itemID), !phase.isClosing, image == nil, videoPlayer == nil
        else { return }
        image = preview
    }

    private func loadFullResImageFor(_ item: MediaItem, at url: URL) async -> Bool {
        let itemID = item.id
        let loaded: NSImage? = await Task.detached(priority: .utility) {
            NSImage(contentsOf: url)
        }.value
        guard let loaded, !Task.isCancelled, isShowing(itemID) else { return false }
        // Hold the original until the flight lands to avoid a mid-animation re-raster.
        if phase == .settled {
            image = loaded
        } else if phase == .opening {
            pendingFullResImage = loaded
        }
        return true
    }

    // MARK: - Context Menu

    @ViewBuilder
    private func detailContextMenu(frame: CGRect) -> some View {
        let removeFromActiveSpace: (() -> Void)? = {
            guard let activeSpaceId, currentItem.belongs(to: activeSpaceId) else {
                return nil
            }
            return { onChangeSpaceMembership?(currentItem.id, .remove(activeSpaceId)) }
        }()

        MediaItemContextMenu(
            spaces: spaces,
            activeSpaceId: activeSpaceId,
            currentSpaceIds: currentItem.orderedSpaceIDs,
            onToggleSpace: { spaceId in
                onChangeSpaceMembership?(currentItem.id, .toggle(spaceId))
            },
            onRemoveFromActiveSpace: removeFromActiveSpace,
            onAddComment: canComment ? {
                if let point = appState.comments.pointer {
                    appState.comments.add(at: point, itemId: currentItem.id)
                } else {
                    appState.comments.startPlacing()
                }
            } : nil,
            onShare: { onShare?(currentItem.id, frame) },
            onRedoAnalysis: { onRedoAnalysis?(currentItem.id) },
            onDelete: {
                let id = currentItem.id
                triggerClose()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    onDelete?(id)
                }
            }
        )
    }

    // MARK: - Drag to Export

    private func makeDragProvider() -> NSItemProvider {
        let storage = MediaStorageService.shared
        let filename = currentItem.filename
        guard !storage.isUsingiCloud || storage.mediaDownloadState(filename: filename) == .downloaded else {
            return NSItemProvider()
        }
        appState.isDraggingFromApp = true
        let url = storage.mediaURL(filename: filename)
        let provider = NSItemProvider(contentsOf: url) ?? NSItemProvider()
        if let name = currentItem.analysisResult?.patterns.first?.name {
            let ext = url.pathExtension
            provider.suggestedName = ext.isEmpty ? name : "\(name).\(ext)"
        }
        return provider
    }

    private var dragPreview: some View {
        DragThumbnailPreview(image: image, aspectRatio: currentItem.aspectRatio)
    }
}


// MARK: - Detail Metadata Section

struct DetailMetadataSection: View {
    let item: MediaItem
    let compact: Bool
    var image: NSImage?
    var comments: [ImageComment] = []
    var onOpenComment: ((ImageComment) -> Void)?
    let player: AVPlayer?
    let scroll: ScrollViewProxy
    @Binding var overChapters: Bool
    let onRetryAnalysis: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chapters: [VideoMoment] {
        guard item.isVideo, let player else { return [] }
        return VideoMoment.chapters(item.videoMoments, duration: item.duration ?? player.currentItem?.duration.seconds ?? 0)
    }

    var onSearchPattern: ((String) -> Void)?

    var body: some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 28) {
                    narrative
                    record
                }
            } else {
                HStack(alignment: .top, spacing: 56) {
                    narrative
                        .frame(maxWidth: .infinity, alignment: .leading)
                    record
                        .frame(width: 250)
                }
            }
        }
        .padding(compact ? 24 : 30)
        .background {
            RoundedRectangle(cornerRadius: 18)
                .fill(Color.primary.opacity(item.isVideo ? 0 : 0.045))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(Color.primary.opacity(item.isVideo ? 0 : 0.09))
        }
    }

    @State private var showAllTags = false

    private var narrative: some View {
        VStack(alignment: .leading, spacing: 0) {
            if phase != .analyzing {
                heading
                    .font(titleFont)
                    .tracking(-0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch phase {
            case .analyzing:
                AnalysisPlaceholder(titleFont: titleFont, tracking: -0.7, tagHeight: 29)
                    .transition(.analysisDetail(0, reduceMotion: reduceMotion))
            case .failed:
                AnalysisFailure(message: item.analysisError ?? "", onRetry: onRetryAnalysis)
                    .padding(.top, 16)
                    .transition(.analysisDetail(1, reduceMotion: reduceMotion))
            case .idle, .updating, .updateFailed:
                if let description {
                    Text(description)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .contentTransition(.opacity)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 18)
                        .transition(.analysisDetail(1, reduceMotion: reduceMotion))
                }
                if phase == .updateFailed {
                    AnalysisFailure(message: "Couldn’t update these details. \(item.analysisError ?? "")", onRetry: onRetryAnalysis)
                        .padding(.top, 18)
                        .transition(.analysisDetail(1, reduceMotion: reduceMotion))
                }
            }

            if phase != .analyzing, let player, chapters.count > 1 {
                VideoChapterList(chapters: chapters, player: player, scroll: scroll)
                    .id(ObjectIdentifier(player))
                    .onHover { overChapters = $0 }
                    .onDisappear { overChapters = false }
                    .padding(.top, 18)
                    .transition(.analysisDetail(2, reduceMotion: reduceMotion))
            }

            if phase != .analyzing, let patterns = item.analysisResult?.patterns, !patterns.isEmpty {
                Group {
                    #if compiler(>=6.3)
                    if #available(macOS 26, *) {
                        GlassEffectContainer(spacing: 8) {
                            patternFlow(patterns)
                        }
                    } else {
                        patternFlow(patterns)
                    }
                    #else
                    patternFlow(patterns)
                    #endif
                }
                .padding(.top, item.isVideo ? 16 : 26)
                .transition(.analysisDetail(2, reduceMotion: reduceMotion))
            }

            if !comments.isEmpty {
                ImageCommentList(
                    comments: comments, image: image.map { Image(nsImage: $0) }, aspectRatio: item.aspectRatio
                ) { onOpenComment?($0) }
                    .padding(.top, 28)
            }
        }
        .animation(SnapSpring.standard(reduced: reduceMotion), value: phase)
        // Moving to another item is not a change of phase.
        .id(item.id)
        .transition(.identity)
    }

    private var phase: AnalysisPhase { item.analysisPhase }
    private var titleFont: Font { .system(size: compact ? 26 : 30, weight: .semibold) }

    @ViewBuilder
    private var heading: some View {
        switch phase {
        case .failed:
            Text(item.analysisFailureTitle)
                .accessibilityIdentifier("detail-metadata-title")
                .transition(.analysisDetail(0, reduceMotion: reduceMotion))
        case .idle, .analyzing, .updating, .updateFailed:
            // A title that leaves no room keeps its line breaks, and the label goes in the gap below it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    titleText.lineLimit(1).fixedSize()
                    updatingLabel
                }
                titleText
                    .lineLimit(item.isVideo ? 2 : nil)
                    .overlay(alignment: .bottomLeading) { updatingLabel.offset(y: 17) }
            }
            .transition(.analysisDetail(0, reduceMotion: reduceMotion))
        }
    }

    private func patternFlow(_ patterns: [PatternTag]) -> some View {
        FlowLayout(spacing: 8) {
            let limit = item.isVideo && !showAllTags ? 4 : patterns.count
            ForEach(patterns.prefix(limit), id: \.name) { pattern in
                patternButton(pattern)
            }
            if item.isVideo && patterns.count > 4 {
                Button { showAllTags.toggle() } label: {
                    Text(showAllTags ? "Less" : "+\(patterns.count - 4) more")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(.secondary)
                }
                .videoMetadataAction()
            }
        }
    }

    @ViewBuilder
    private func patternButton(_ pattern: PatternTag) -> some View {
        let button = Button {
            onSearchPattern?(pattern.name)
        } label: {
            Text(pattern.name)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pattern: \(pattern.name)")
        .accessibilityHint("Searches for items with this pattern")

        #if compiler(>=6.3)
        if #available(macOS 26, *) {
            button.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            button.background(.ultraThinMaterial, in: Capsule())
        }
        #else
        button.background(.ultraThinMaterial, in: Capsule())
        #endif
    }

    private var record: some View {
        VStack(spacing: 0) {
            recordRow("Added", item.createdAt.formatted(date: .abbreviated, time: .omitted))
            recordRow("Dimensions", "\(item.width) × \(item.height)", monospacedValue: true)

            let fileExtension = URL(fileURLWithPath: item.filename).pathExtension
            if !fileExtension.isEmpty {
                recordRow("Format", fileExtension.uppercased(), monospacedValue: true)
            }
            if let duration = item.duration {
                recordRow("Duration", formatDuration(duration))
            }
            ImageColorsRow(itemID: item.id, thumbnail: MediaStorageService.shared.thumbnailURL(id: item.id))
            if let urlString = item.sourceURL, let url = URL(string: urlString) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Original")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    SourceLinkButton(url: url)
                }
                .font(.system(size: 12))
                .padding(.vertical, 15)
            }
        }
    }

    private var title: String {
        if item.isVideo, let opening = item.videoMoments.first, opening.detail.isEmpty,
           item.analysisResult?.imageSummary == opening.title {
            return "Video"
        }
        if let summary = item.analysisResult?.imageSummary,
           !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary
        }
        return item.isVideo ? "Untitled video" : "Untitled image"
    }

    private var description: String? {
        guard let result = item.analysisResult else { return nil }
        if item.isVideo { return result.videoOverview }
        let context = result.imageContext.trimmingCharacters(in: .whitespacesAndNewlines)
        return context.isEmpty || context == result.imageSummary ? nil : context
    }

    private var titleText: some View {
        Text(title)
            .contentTransition(.opacity)
            .accessibilityIdentifier("detail-metadata-title")
    }

    @ViewBuilder
    private var updatingLabel: some View {
        if phase == .updating {
            Text("Updating…")
                .font(.system(size: 13, weight: .medium))
                .tracking(0)
                .fixedSize()
                .sweep()
                .transition(.opacity)
        }
    }

    private func recordRow(_ label: String, _ value: String, monospacedValue: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(monospacedValue ? .system(size: 12, design: .monospaced) : .system(size: 12))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.system(size: 12))
        .padding(.vertical, 15)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.1))
                .frame(height: 1)
        }
    }
}

// MARK: - Source Link Button

private struct SourceLinkButton: View {
    let url: URL
    @Environment(\.openURL) private var openURL

    private var isXPost: Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.contains("x.com") || host.contains("twitter.com")
    }

    private var label: String { isXPost ? "View on X" : "View source" }

    var body: some View {
        Button {
            openURL(url)
        } label: {
            Label(label, systemImage: "arrow.up.right")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityHint("Opens the original source in your browser")
    }
}

// MARK: - Trackpad Scroll State

/// Monitors macOS scroll wheel events (two-finger trackpad swipe) and exposes
/// cumulative offset + phase as @Observable properties for SwiftUI to react to.
@Observable
@MainActor
final class TrackpadScrollState {
    private(set) var cumulativeOffset: CGFloat = 0
    private(set) var scrollDelta: CGSize = .zero
    private(set) var phase: ScrollPhase = .idle
    private var monitor: Any?
    private var isHorizontalLocked = false
    var trackBothAxes = false

    enum ScrollPhase { case idle, scrolling, ended }

    deinit {
        MainActor.assumeIsolated {
            if let m = monitor {
                NSEvent.removeMonitor(m)
            }
        }
    }

    func activate() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleScroll(event)
            return event
        }
    }

    func deactivate() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
        reset()
    }

    func reset() {
        if cumulativeOffset != 0 { cumulativeOffset = 0 }
        if scrollDelta != .zero { scrollDelta = .zero }
        if phase != .idle { phase = .idle }
        isHorizontalLocked = false
    }

    private func handleScroll(_ event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }

        if trackBothAxes {
            handleZoomPanScroll(event)
        } else {
            handleNavigationScroll(event)
        }
    }

    private func handleZoomPanScroll(_ event: NSEvent) {
        if event.phase == .began {
            scrollDelta = .zero
            phase = .scrolling
        }

        if event.phase == .changed || event.phase == .began {
            scrollDelta.width += event.scrollingDeltaX
            scrollDelta.height += event.scrollingDeltaY
            phase = .scrolling
        }

        if event.momentumPhase == .changed || event.momentumPhase == .began {
            scrollDelta.width += event.scrollingDeltaX
            scrollDelta.height += event.scrollingDeltaY
            phase = .scrolling
        }

        let fingerEnded = event.phase == .ended || event.phase == .cancelled
        let momentumEnded = event.momentumPhase == .ended

        if momentumEnded {
            phase = .ended
        } else if fingerEnded && event.momentumPhase == [] {
            phase = .ended
        }
    }

    private func handleNavigationScroll(_ event: NSEvent) {
        guard event.momentumPhase == [] else { return }

        if event.phase == .began {
            isHorizontalLocked = false
            cumulativeOffset = 0
        }

        if event.phase == .began || event.phase == .changed {
            if !isHorizontalLocked && (abs(event.scrollingDeltaX) > 2 || abs(event.scrollingDeltaY) > 2) {
                isHorizontalLocked = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            }

            if isHorizontalLocked {
                cumulativeOffset += event.scrollingDeltaX
                phase = .scrolling
            }
        }

        if event.phase == .ended || event.phase == .cancelled {
            phase = .ended
        }
    }
}
