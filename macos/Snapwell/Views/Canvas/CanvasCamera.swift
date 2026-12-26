import AppKit
import SwiftUI

/// What part of a canvas is on screen. Only small views read it, so panning doesn't rebuild
/// every picture.
@Observable
@MainActor
final class CanvasCamera {
    static let zoomRange: ClosedRange<CGFloat> = 0.1...4

    private(set) var zoom: CGFloat = 1
    private(set) var offset: CGPoint = .zero
    /// True until someone pans or zooms. A fitted canvas stays fitted when the window resizes.
    @ObservationIgnored private(set) var isFitted = true
    /// True when a picture is partly or fully outside the window.
    private(set) var hidesContent = false
    @ObservationIgnored private(set) var viewSize: CGSize = .zero
    @ObservationIgnored private(set) var contentBounds: CGRect = .null

    func resize(to size: CGSize) {
        viewSize = size
        if isFitted { fit() } else { updateHidesContent() }
    }

    func setContentBounds(_ bounds: CGRect) {
        contentBounds = bounds
        updateHidesContent()
    }

    private func updateHidesContent() {
        let hides = !contentBounds.isNull
            && !CGRect(origin: .zero, size: viewSize).insetBy(dx: -1, dy: -1).contains(toView(contentBounds))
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
        guard !bounds.isNull, viewSize.width > 0, viewSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let area = CGRect(origin: .zero, size: viewSize).insetBy(dx: min(36, viewSize.width / 8), dy: min(32, viewSize.height / 8))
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

extension FocusedValues {
    /// Lets the Zoom commands act on the canvas in the front window.
    @Entry var canvasCamera: CanvasCamera?
}

/// Two-finger scrolling pans and pinching zooms, with the trackpad's own momentum. A mouse
/// wheel pans, and zooms while Command is down.
struct CanvasScrollReader: NSViewRepresentable {
    let isSuppressed: Bool
    let onPan: (CGSize) -> Void
    let onZoom: (CGFloat, CGPoint) -> Void
    let onSmartZoom: () -> Void

    func makeNSView(context: Context) -> CanvasScrollView {
        let view = CanvasScrollView()
        update(view)
        return view
    }

    func updateNSView(_ view: CanvasScrollView, context: Context) { update(view) }

    static func dismantleNSView(_ view: CanvasScrollView, coordinator: ()) { view.removeMonitor() }

    private func update(_ view: CanvasScrollView) {
        view.isSuppressed = isSuppressed
        view.onPan = onPan
        view.onZoom = onZoom
        view.onSmartZoom = onSmartZoom
    }
}

final class CanvasScrollView: NSView {
    var isSuppressed = false
    var onPan: (CGSize) -> Void = { _ in }
    var onZoom: (CGFloat, CGPoint) -> Void = { _, _ in }
    var onSmartZoom: () -> Void = {}
    private var monitor: Any?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify]) { [weak self] event in
            guard let self, self.handle(event) else { return event }
            return nil
        }
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard !isSuppressed, event.window === window else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return false }
        switch event.type {
        case .magnify:
            onZoom(max(0.2, 1 + event.magnification), point)
        case .smartMagnify:
            onSmartZoom()
        case .scrollWheel:
            let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            let delta = CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step)
            if event.modifierFlags.contains(.command) {
                onZoom(exp(min(60, max(-60, delta.height)) * 0.01), point)
            } else {
                onPan(delta)
            }
        default:
            return false
        }
        return true
    }
}
