import SwiftUI

extension View {
    func onDoubleClick(handler: @escaping () -> Void) -> some View {
        modifier(DoubleClickHandler(handler: handler))
    }

    /// Runs on every plain click in the list row around this view, before the list changes its selection.
    func onListRowClick(handler: @escaping () -> Void) -> some View {
        overlay { ListRowClickListener(handler: handler) }
    }
}

struct DoubleClickHandler: ViewModifier {
    let handler: () -> Void

    func body(content: Content) -> some View {
        content.overlay {
            DoubleClickListeningViewRepresentable(handler: handler)
        }
    }
}

struct DoubleClickListeningViewRepresentable: NSViewRepresentable {
    let handler: () -> Void

    func makeNSView(context: Context) -> DoubleClickListeningView {
        DoubleClickListeningView(handler: handler)
    }

    func updateNSView(_ nsView: DoubleClickListeningView, context: Context) {
        nsView.handler = handler
    }
}

private struct ListRowClickListener: NSViewRepresentable {
    let handler: () -> Void

    func makeNSView(context: Context) -> ListRowClickListeningView {
        ListRowClickListeningView(handler: handler)
    }

    func updateNSView(_ nsView: ListRowClickListeningView, context: Context) {
        nsView.handler = handler
    }
}

private final class ListRowClickListeningView: DoubleClickListeningView {
    override func handles(_ event: NSEvent) -> Bool {
        // A Control-click opens the context menu.
        guard event.window === window, !event.modifierFlags.contains(.control) else { return false }
        var row: NSView = self
        while !(row is NSTableRowView), let parent = row.superview { row = parent }
        let area = row is NSTableRowView ? row : self
        return area.visibleRect.contains(area.convert(event.locationInWindow, from: nil))
    }
}

class DoubleClickListeningView: NSView {
    var handler: () -> Void
    private var monitor: Any?

    init(handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self else { return event }
                if self.handles(event) { self.handler() }
                return event
            }
        } else if window == nil {
            removeMonitor()
        }
    }

    func handles(_ event: NSEvent) -> Bool {
        event.clickCount == 2 && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func removeFromSuperview() {
        removeMonitor()
        super.removeFromSuperview()
    }

    // Transparent to hit testing — lets the Button underneath receive all clicks
    override func hitTest(_ aPoint: NSPoint) -> NSView? {
        return nil
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
