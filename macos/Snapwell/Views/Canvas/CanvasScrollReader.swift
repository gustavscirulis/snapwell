import AppKit
import SwiftUI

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
