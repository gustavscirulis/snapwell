import SwiftUI

/// What part of a canvas is on screen. Only small views read it, so panning doesn't rebuild
/// every picture.
@Observable
@MainActor
final class CanvasCamera {
    static let zoomRange: ClosedRange<CGFloat> = 0.03...4

    /// Space around a fitted canvas.
    @ObservationIgnored private let margin: CGSize
    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGPoint = .zero
    /// True until someone pans or zooms. A fitted canvas stays fitted when the window resizes.
    @ObservationIgnored private(set) var isFitted = true
    /// True when a picture is partly or fully outside the window.
    private(set) var hidesContent = false
    private(set) var viewSize: CGSize = .zero
    /// Parts of the view under bars, where a fitted canvas shouldn't put pictures.
    @ObservationIgnored private var insets = EdgeInsets()
    @ObservationIgnored private(set) var contentBounds: CGRect = .null

    init(margin: CGSize = CGSize(width: 36, height: 32)) { self.margin = margin }

    func resize(to size: CGSize, insets: EdgeInsets = EdgeInsets()) {
        viewSize = size
        self.insets = insets
        if isFitted { fit() } else { updateHidesContent() }
    }

    private var clearArea: CGRect {
        CGRect(
            x: insets.leading, y: insets.top, width: viewSize.width - insets.leading - insets.trailing,
            height: viewSize.height - insets.top - insets.bottom
        )
    }

    func setContentBounds(_ bounds: CGRect) {
        contentBounds = bounds
        updateHidesContent()
    }

    private func updateHidesContent() {
        let hides = !contentBounds.isNull
            && !clearArea.insetBy(dx: -1, dy: -1).contains(toView(contentBounds))
        if hides != hidesContent { hidesContent = hides }
    }

    func pan(by delta: CGSize) {
        offset.x += delta.width
        offset.y += delta.height
        isFitted = false
        updateHidesContent()
    }

    func zoom(by factor: CGFloat, at anchor: CGPoint? = nil) {
        let anchor = anchor ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let newZoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom * factor))
        offset.x = anchor.x - (anchor.x - offset.x) * newZoom / zoom
        offset.y = anchor.y - (anchor.y - offset.y) * newZoom / zoom
        zoom = newZoom
        isFitted = false
        updateHidesContent()
    }

    func fit() {
        let bounds = contentBounds
        let clearArea = clearArea
        guard !bounds.isNull, clearArea.width > 0, clearArea.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let area = clearArea.insetBy(dx: min(margin.width, clearArea.width / 8), dy: min(margin.height, clearArea.height / 8))
        let fitted = min(area.width / bounds.width, area.height / bounds.height, 1.25)
        zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, fitted))
        offset = CGPoint(x: area.midX - bounds.midX * zoom, y: area.midY - bounds.midY * zoom)
        isFitted = true
        updateHidesContent()
    }

    /// The view's coordinates to canvas coordinates.
    func toCanvas(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - offset.x) / zoom, y: (point.y - offset.y) / zoom)
    }

    func toCanvas(_ rect: CGRect) -> CGRect {
        CGRect(origin: toCanvas(rect.origin), size: CGSize(width: rect.width / zoom, height: rect.height / zoom))
    }

    /// Canvas coordinates to the view's coordinates.
    func toView(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * zoom + offset.x, y: rect.minY * zoom + offset.y,
               width: rect.width * zoom, height: rect.height * zoom)
    }
}

struct CanvasCameraEffect: ViewModifier {
    let camera: CanvasCamera

    func body(content: Content) -> some View {
        content
            .scaleEffect(camera.zoom, anchor: .topLeading)
            .offset(x: camera.offset.x, y: camera.offset.y)
    }
}
