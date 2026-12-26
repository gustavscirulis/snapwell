import AppKit
import ImageIO
import SwiftUI

/// How much of a picture's resolution is worth keeping in memory at its size on screen.
enum CanvasImageDetail: Equatable {
    /// A big Space zoomed out would otherwise hold every full thumbnail at once.
    case small
    case thumbnail
    /// Thumbnails are 800 pixels wide, which is too little for a picture that fills the window.
    case original

    static func needed(forPixelWidth width: CGFloat) -> CanvasImageDetail {
        width <= 320 ? .small : width <= 1100 ? .thumbnail : .original
    }
}

/// What a card needs to know about its item. A copy, because a card stays on screen for a moment
/// after its item is deleted, and a deleted item can't be read.
struct CanvasPicture: Equatable {
    let id: String
    let filename: String
    let isVideo: Bool
    let isGIF: Bool
    let pixelWidth: Int
    let accessibilityText: String

    @MainActor init(_ item: MediaItem) {
        id = item.id
        filename = item.filename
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
}

/// One picture on the canvas. Its parent decides where it sits; this view draws it.
struct CanvasCardView: View {
    let item: CanvasPicture
    let size: CGSize
    let isSelected: Bool
    let isHeld: Bool
    let isHidden: Bool
    let camera: CanvasCamera
    /// Where the card is on the canvas, to tell whether it's in view.
    let frame: CGRect
    let onOpen: () -> Void
    let onResize: (CGFloat) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: NSImage?
    /// Nil until the card first comes into view.
    @State private var detail: CanvasImageDetail?
    @State private var isLoading = false
    @State private var previewFailed = false
    @State private var reloads = 0
    @State private var isHovered = false

    init(
        item: CanvasPicture, size: CGSize, isSelected: Bool, isHeld: Bool, isHidden: Bool, camera: CanvasCamera,
        frame: CGRect, onOpen: @escaping () -> Void, onResize: @escaping (CGFloat) -> Void
    ) {
        self.item = item
        self.size = size
        self.isSelected = isSelected
        self.isHeld = isHeld
        self.isHidden = isHidden
        self.camera = camera
        self.frame = frame
        self.onOpen = onOpen
        self.onResize = onResize
        _image = State(initialValue: ImageCacheService.shared.image(forKey: item.id))
    }

    static func cornerRadius(width: CGFloat) -> CGFloat { min(20, max(8, width * 0.06)) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius(width: size.width), style: .continuous)
        picture
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottomTrailing) { playBadge }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
            .background {
                // A soft edge outside the picture, so a selection never covers what's in it.
                if isSelected && !isHeld {
                    shape.stroke(colorScheme == .dark ? .white.opacity(0.6) : .white, lineWidth: 6)
                        .transition(.opacity)
                }
            }
            .shadow(
                color: .black.opacity(isHeld ? 0.34 : isSelected ? 0.24 : 0.16),
                radius: isHeld ? 30 : isSelected ? 18 : 11,
                y: isHeld ? 22 : isSelected ? 10 : 5
            )
            .animation(.easeOut(duration: 0.2), value: isSelected)
            .scaleEffect(isHeld && !reduceMotion ? 1.03 : 1)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.72), value: isHeld
            )
            .opacity(isHidden ? 0 : 1)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.accessibilityText)
            .accessibilityIdentifier("media-\(item.id)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onOpen)
            .accessibilityAction(named: "Make Larger") { onResize(1.2) }
            .accessibilityAction(named: "Make Smaller") { onResize(1 / 1.2) }
            .accessibilityHidden(isHidden)
            .background { CanvasDetailReader(camera: camera, frame: frame, detail: $detail) }
            .task(id: ImageRequest(detail: detail, reloads: reloads)) { await loadImage() }
            .onReceive(NotificationCenter.default.publisher(for: .thumbnailsRegenerated)) { notification in
                if let ids = notification.object as? Set<String> {
                    guard ids.contains(item.id), image == nil else { return }
                }
                reloads += 1
            }
    }

    @ViewBuilder
    private var picture: some View {
        if let image {
            TopCroppedImage(image: image, size: size)
                .gifPlayback(
                    item.isGIF && isHovered && !isHeld && !isHidden
                        ? MediaStorageService.shared.mediaURL(filename: item.filename) : nil,
                    preview: true
                )
        } else {
            Rectangle().fill(Color.snapMuted)
                .overlay {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else if previewFailed {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(Color.snapMutedForeground)
                    }
                }
        }
    }

    @ViewBuilder
    private var playBadge: some View {
        if item.isVideo || (item.isGIF && !isHovered) {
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
        // Zooming passes through several levels, and only the one it stops at matters.
        if image != nil {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
        }
        guard let thumbnail = await loadThumbnail() else {
            guard !Task.isCancelled else { return }
            previewFailed = true
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { reloads += 1 }
            return
        }
        guard !Task.isCancelled else { return }
        previewFailed = false
        switch detail {
        case .thumbnail:
            image = thumbnail
        case .small:
            let small = await Task.detached(priority: .utility) { Self.downsampled(thumbnail, width: 320) }.value
            guard !Task.isCancelled else { return }
            image = small ?? thumbnail
        case .original:
            if image == nil { image = thumbnail }
            guard !item.isVideo, !item.isGIF, item.pixelWidth > 900 else { return }
            let filename = item.filename
            let original = await Task.detached(priority: .utility) { Self.localOriginal(filename) }.value
            guard !Task.isCancelled else { return }
            image = original ?? thumbnail
        }
    }

    private func loadThumbnail() async -> NSImage? {
        let id = item.id, filename = item.filename
        let cache = ImageCacheService.shared
        var state = await cache.loadThumbnailState(id: id, filename: filename, requestCloudThumbnail: false)
        if case .downloading = state {
            let url = MediaStorageService.shared.thumbnailURL(id: id)
            isLoading = true
            defer { isLoading = false }
            DownloadRequester.shared.beginVisibleThumbnail(url)
            defer { DownloadRequester.shared.endVisibleThumbnail(url) }
            state = await cache.waitForThumbnail(
                id: id, filename: filename, pollInterval: .milliseconds(250), foreground: false
            )
        }
        guard case .loaded(let thumbnail) = state else { return nil }
        return thumbnail
    }

    private nonisolated static func downsampled(_ image: NSImage, width: Int) -> NSImage? {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil), source.width > width else {
            return nil
        }
        let height = max(1, source.height * width / source.width)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: width, height: height)) }
    }

    /// Only an original that is already on this Mac is used.
    private nonisolated static func localOriginal(_ filename: String) -> NSImage? {
        let storage = MediaStorageService.shared
        guard storage.mediaDownloadState(filename: filename) == .downloaded,
              let source = CGImageSourceCreateWithURL(storage.mediaURL(filename: filename) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// Reads the camera apart from the card, so that panning and zooming don't redraw every picture.
private struct CanvasDetailReader: View {
    let camera: CanvasCamera
    let frame: CGRect
    @Binding var detail: CanvasImageDetail?
    @Environment(\.displayScale) private var displayScale

    private var needed: CanvasImageDetail? {
        let onScreen = camera.toView(frame)
        let viewport = CGRect(origin: .zero, size: camera.viewSize)
        // Pictures just outside the window get ready before they are scrolled into it.
        guard onScreen.intersects(viewport.insetBy(dx: -viewport.width / 2, dy: -viewport.height / 2)) else {
            return detail == nil ? nil : .small
        }
        return .needed(forPixelWidth: onScreen.width * displayScale)
    }

    var body: some View {
        Color.clear.onChange(of: needed, initial: true) { _, needed in detail = needed }
    }
}

/// The curved grabber that hugs a corner of the picture under the pointer.
struct CanvasCornerGrabber: View {
    static let size: CGFloat = 36

    let corner: CanvasCorner
    let cornerRadius: CGFloat
    let camera: CanvasCamera
    let isResizing: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var pointerPosition: FrameResizePosition {
        switch corner {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }

    var body: some View {
        let isVisible = corner == .bottomTrailing || isHovered
        let isActive = isHovered || (isResizing && corner == .bottomTrailing)
        CanvasCornerArc(corner: corner, cornerRadius: cornerRadius * camera.zoom)
            .stroke(.white, style: StrokeStyle(lineWidth: isActive ? 6 : 4.5, lineCap: .round))
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            .opacity(isVisible ? 1 : 0)
            .frame(width: Self.size, height: Self.size)
            .contentShape(.rect)
            .pointerStyle(.frameResize(position: pointerPosition))
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: isActive)
            // The same size on screen at any zoom.
            .scaleEffect(1 / camera.zoom)
            .accessibilityHidden(true)
    }
}

private struct CanvasCornerArc: Shape {
    let corner: CanvasCorner
    var cornerRadius: CGFloat

    /// The picture's corner is in the middle of `rect`, and the arc runs just outside it.
    nonisolated func path(in rect: CGRect) -> Path {
        let radius = min(20, max(6, cornerRadius))
        let outer = radius + 8
        let x: CGFloat = corner.isLeading ? 1 : -1
        let y: CGFloat = corner.isTop ? 1 : -1
        let center = CGPoint(x: rect.midX + x * radius, y: rect.midY + y * radius)
        let middle: Double = switch corner {
        case .bottomTrailing: 45
        case .bottomLeading: 135
        case .topLeading: 225
        case .topTrailing: 315
        }
        var path = Path()
        path.addArc(
            center: center, radius: outer,
            startAngle: .degrees(middle - 38), endAngle: .degrees(middle + 38), clockwise: false
        )
        return path
    }
}
