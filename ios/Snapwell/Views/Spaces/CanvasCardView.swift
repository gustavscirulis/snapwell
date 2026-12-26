import SwiftUI

/// How much of a picture's resolution is worth keeping in memory at its size on screen.
enum CanvasImageDetail: Equatable {
    /// Far outside the screen.
    case none
    case small, thumbnail, original

    var pixelWidth: CGFloat {
        switch self {
        case .none: 0
        case .small: 200
        case .thumbnail: 800
        case .original: 2048
        }
    }

    static func needed(forPixelWidth width: CGFloat) -> CanvasImageDetail {
        width <= small.pixelWidth ? .small : width <= 1100 ? .thumbnail : .original
    }
}

/// What a card needs to know about its item. A copy, because a card stays on screen for a moment
/// after its item is deleted, and a deleted item can't be read.
struct CanvasPicture: Equatable {
    let id: String
    let thumbnailURL: URL?
    let mediaURL: URL?
    let isVideo: Bool
    let isGIF: Bool
    let pixelWidth: Int
    let accessibilityText: String

    @MainActor init(_ item: MediaItem) {
        id = item.id
        thumbnailURL = item.thumbnailURL
        mediaURL = item.mediaURL
        isVideo = item.isVideo
        isGIF = item.isGIF
        pixelWidth = item.width
        var parts = [isVideo ? "Video" : isGIF ? "GIF" : "Image"]
        if let summary = item.analysisResult?.imageSummary, !summary.isEmpty { parts.append(summary) }
        parts.append("\(item.width) by \(item.height)")
        if item.isAnalyzing { parts.append("Analyzing") }
        if item.analysisError != nil { parts.append("Analysis failed") }
        accessibilityText = parts.joined(separator: ", ")
    }

    /// A preview that is already in memory, sharpest first.
    @MainActor func cachedImage(gridPixelWidth: CGFloat) -> UIImage? {
        [CanvasImageDetail.thumbnail.pixelWidth, gridPixelWidth, CanvasImageDetail.small.pixelWidth].lazy
            .compactMap { width in
                [thumbnailURL, mediaURL].lazy.compactMap { $0 }
                    .compactMap { ThumbnailCache.shared.cachedImage(for: $0, targetPixelWidth: width) }.first
            }
            .first
    }
}

struct CanvasAccessibilityAction {
    let name: String
    let run: () -> Void
}

/// One picture on the canvas. Its parent decides where it sits; this view draws it.
struct CanvasCardView: View {
    let item: CanvasPicture
    let size: CGSize
    let isSelected: Bool
    let isHeld: Bool
    let isHidden: Bool
    /// Soft shadows cost too much with hundreds of pictures on screen.
    let hasShadow: Bool
    let camera: CanvasCamera
    /// Where the card is on the canvas, to tell whether it's in view.
    let frame: CGRect
    let onOpen: () -> Void
    let onResize: (CGFloat) -> Void
    let otherActions: () -> [CanvasAccessibilityAction]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?
    /// Nil until the card knows where it is on screen.
    @State private var detail: CanvasImageDetail?
    @State private var previewFailed = false
    @State private var reloads = 0

    init(
        item: CanvasPicture, size: CGSize, isSelected: Bool, isHeld: Bool, isHidden: Bool, hasShadow: Bool,
        gridPixelWidth: CGFloat, camera: CanvasCamera, frame: CGRect,
        onOpen: @escaping () -> Void, onResize: @escaping (CGFloat) -> Void,
        otherActions: @escaping () -> [CanvasAccessibilityAction]
    ) {
        self.item = item
        self.size = size
        self.isSelected = isSelected
        self.isHeld = isHeld
        self.isHidden = isHidden
        self.hasShadow = hasShadow
        self.camera = camera
        self.frame = frame
        self.onOpen = onOpen
        self.onResize = onResize
        self.otherActions = otherActions
        _image = State(initialValue: item.cachedImage(gridPixelWidth: gridPixelWidth))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CanvasGeometry.cornerRadius(width: size.width), style: .continuous)
        picture
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomTrailing) { playBadge }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
            .background {
                // A soft edge outside the picture, so a selection never covers what's in it.
                if isSelected && !isHeld {
                    CanvasSelectionEdge(camera: camera, shape: shape, isDark: colorScheme == .dark)
                        .transition(.opacity)
                }
            }
            .shadow(
                color: .black.opacity(isHeld ? 0.34 : isSelected ? 0.24 : hasShadow ? 0.14 : 0),
                radius: isHeld ? 30 : isSelected ? 18 : hasShadow ? 9 : 0,
                y: isHeld ? 22 : isSelected ? 10 : hasShadow ? 4 : 0
            )
            .animation(.easeOut(duration: 0.2), value: isSelected)
            .scaleEffect(isHeld && !reduceMotion ? 1.05 : 1)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.72), value: isHeld
            )
            .opacity(isHidden ? 0 : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.accessibilityText)
            .accessibilityIdentifier("media-\(item.id)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onOpen)
            .accessibilityAction(named: "Make Larger") { onResize(1.2) }
            .accessibilityAction(named: "Make Smaller") { onResize(1 / 1.2) }
            .accessibilityActions {
                // Spaces can share a name.
                ForEach(Array(otherActions().enumerated()), id: \.offset) { _, action in
                    Button(action.name, action: action.run)
                }
            }
            .accessibilityHidden(isHidden)
            .background { CanvasDetailReader(camera: camera, frame: frame, detail: $detail) }
            .task(id: ImageRequest(detail: detail, reloads: reloads)) { await loadImage() }
            .onReceive(NotificationCenter.default.publisher(for: .libraryThumbnailsAvailable)) { notification in
                guard image == nil, let ids = notification.object as? Set<String>, ids.contains(item.id) else { return }
                reloads += 1
            }
    }

    @ViewBuilder
    private var picture: some View {
        if let image {
            let height = image.size.width > 0 ? size.width * image.size.height / image.size.width : size.height
            Image(uiImage: image)
                .resizable()
                .frame(width: size.width, height: height)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
                .gifPlayback(item.isGIF && isSelected && !isHeld && !isHidden ? item.mediaURL : nil, preview: true)
        } else {
            Rectangle().fill(Color.snapMuted)
                .overlay {
                    if previewFailed {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(Color.snapMutedForeground)
                    }
                }
        }
    }

    @ViewBuilder
    private var playBadge: some View {
        if item.isVideo || (item.isGIF && !isSelected) {
            Image(systemName: "play.fill")
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(6)
                .background(.black.opacity(0.5), in: .circle)
                .padding(8)
        }
    }

    private struct ImageRequest: Equatable {
        let detail: CanvasImageDetail?
        let reloads: Int
    }

    private func loadImage() async {
        guard let detail else { return }
        guard detail != .none else {
            image = nil
            return
        }
        // Zooming passes through several levels, and only the one it stops at matters.
        if image != nil {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        let cache = ThumbnailCache.shared
        if detail == .original, !item.isVideo, !item.isGIF, item.pixelWidth > 900, let mediaURL = item.mediaURL,
           iCloudDownloadMonitor.shared.isDownloaded(mediaURL),
           let original = await cache.loadImage(
               for: mediaURL, targetPixelWidth: detail.pixelWidth, keepsOnDisk: false
           ).image {
            if !Task.isCancelled { image = original }
            return
        }
        let width = min(detail.pixelWidth, CanvasImageDetail.thumbnail.pixelWidth)
        let preview = await cache.loadPreview(
            thumbnail: item.thumbnailURL, localOriginal: item.mediaURL, targetPixelWidth: width, wait: .seconds(120)
        )
        guard !Task.isCancelled else { return }
        if let preview {
            previewFailed = false
            image = preview
        } else if image == nil {
            previewFailed = true
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { reloads += 1 }
        }
    }
}

/// As wide on screen at any zoom.
private struct CanvasSelectionEdge: View {
    let camera: CanvasCamera
    let shape: RoundedRectangle
    let isDark: Bool

    var body: some View {
        shape.stroke(isDark ? .white.opacity(0.7) : .white, lineWidth: 6 / camera.zoom)
    }
}

/// Reads the camera apart from the card, so that panning and zooming don't redraw every picture.
private struct CanvasDetailReader: View {
    let camera: CanvasCamera
    let frame: CGRect
    @Binding var detail: CanvasImageDetail?
    @Environment(\.displayScale) private var displayScale

    private var needed: CanvasImageDetail {
        let onScreen = camera.toView(frame)
        let viewport = CGRect(origin: .zero, size: camera.viewSize)
        guard onScreen.intersects(viewport.insetBy(dx: -viewport.width, dy: -viewport.height)) else { return .none }
        // Pictures just outside the screen get ready before they are scrolled into it.
        guard onScreen.intersects(viewport.insetBy(dx: -60, dy: -60)) else {
            return min(onScreen.width * displayScale, CanvasImageDetail.thumbnail.pixelWidth)
                <= CanvasImageDetail.small.pixelWidth ? .small : .thumbnail
        }
        return .needed(forPixelWidth: onScreen.width * displayScale)
    }

    var body: some View {
        Color.clear.onChange(of: needed, initial: true) { _, needed in detail = needed }
    }
}
