import SwiftUI

enum CanvasMotion {
    static func rearrange(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.42, dampingFraction: 0.86)
    }

    /// A thrown picture lands with a little life. One that was put down doesn't bounce.
    static func drop(thrown: Bool, reduced: Bool) -> Animation {
        reduced ? .easeOut(duration: 0.15) : .spring(response: 0.38, dampingFraction: thrown ? 0.78 : 0.88)
    }

    static let trail = Animation.spring(response: 0.22, dampingFraction: 0.8)
    static let swing = Animation.spring(response: 0.5, dampingFraction: 0.6)
}

/// Connects the toolbar to the open canvas. On the Mac the buttons live in the window's own toolbar,
/// because one that comes from the canvas would always be placed after the grid and canvas switch.
@Observable
@MainActor
final class CanvasToolbarState {
    enum Action { case tidyUp, showAll }

    var isAvailable = false
    var showsShowAll = false
    /// Set by a button, and cleared by the canvas once it's done.
    var requested: Action?
}

/// The move or resize in progress. Each card reads only what concerns it, so dragging one
/// picture doesn't redraw the others.
@Observable
@MainActor
final class CanvasInteraction {
    var heldIds: Set<String> = []
    /// The held picture under the pointer. The rest of a dragged selection trails behind it.
    var anchorId: String?
    var translation: CGSize = .zero
    var trailingTranslation: CGSize = .zero
    var swing: Double = 0
    var resizingId: String?
    var resizedRect: CGRect = .zero
    var selectionRect: CGRect?
    var hoveredId: String?

    @ObservationIgnored var grabPoint: CGPoint = .zero
    @ObservationIgnored var restingRect: CGRect = .zero
    @ObservationIgnored var selectionBefore: Set<String> = []
    @ObservationIgnored var selectableRects: [String: CGRect] = [:]
    @ObservationIgnored var swingReset: Task<Void, Never>?

    /// Lets go of everything without keeping the change.
    func cancel() {
        swingReset?.cancel()
        heldIds = []
        anchorId = nil
        translation = .zero
        trailingTranslation = .zero
        swing = 0
        resizingId = nil
        selectionRect = nil
        hoveredId = nil
    }
}

extension CanvasGeometry {
    static func cornerRadius(width: CGFloat) -> CGFloat { min(20, max(8, width * 0.06)) }
}

/// The curve that hugs a corner of a picture that can be resized.
struct CanvasCornerArc: Shape {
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
