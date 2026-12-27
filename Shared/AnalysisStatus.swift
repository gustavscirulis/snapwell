import SwiftUI

/// What the details in full screen show while an item is analyzed.
enum AnalysisPhase: Equatable {
    case idle
    /// Nothing is described yet, so placeholders stand in for the details.
    case analyzing
    /// The existing details stay until the new ones are ready.
    case updating
    case failed
    /// A new attempt failed, but the earlier details are still there.
    case updateFailed
}

extension MediaItem {
    var analysisPhase: AnalysisPhase {
        let described = analysisResult?.imageContext.isEmpty == false
        if isAnalyzing { return described ? .updating : .analyzing }
        if analysisError != nil { return described ? .updateFailed : .failed }
        return .idle
    }

    var analysisFailureTitle: String {
        isVideo ? "Couldn’t analyze this video" : "Couldn’t analyze this image"
    }
}

extension AIProvider {
    /// A readable reason for a request that didn't get through. Nil for every other error.
    func connectionMessage(for error: Error) -> String? {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return nil }
        switch error.code {
        case NSURLErrorNotConnectedToInternet:
            return "You appear to be offline. Reconnect, then try again."
        case NSURLErrorTimedOut:
            return "\(displayName) took too long to respond. Try again."
        case NSURLErrorCancelled, NSURLErrorNetworkConnectionLost:
            return "The connection to \(displayName) was interrupted. Try again."
        case NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed:
            return "Snapwell couldn’t connect to \(displayName). Check your connection and try again."
        default:
            return "\(displayName) couldn’t complete the analysis. Check your connection and try again."
        }
    }
}

// MARK: - Shimmer

/// A bright band that sweeps left to right. It starts and ends outside the view, so the loop is invisible.
private struct Shimmer: ViewModifier {
    let still: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cycle = 1.5
    private static let halfBand = 0.4
    private static let range = -0.6...1.6

    func body(content: Content) -> some View {
        if reduceMotion {
            content.foregroundStyle(.white.opacity(still))
        } else {
            TimelineView(.animation) { timeline in
                let progress = timeline.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
                let phase = Self.range.lowerBound + progress * (Self.range.upperBound - Self.range.lowerBound)
                content.foregroundStyle(
                    .linearGradient(
                        colors: [.white.opacity(0.5), .white, .white.opacity(0.5)],
                        startPoint: UnitPoint(x: phase - Self.halfBand, y: 0.5),
                        endPoint: UnitPoint(x: phase + Self.halfBand, y: 0.5)
                    )
                )
            }
        }
    }
}

extension View {
    /// For small labels over media.
    func shimmer(still: Double = 0.7) -> some View {
        modifier(Shimmer(still: still))
    }
}

/// One soft band of light that crosses a whole group, so everything in it lights up together.
private struct Sweep: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cycle = 2.4
    private static let halfBand = 0.35

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.75)
        } else {
            content.mask {
                TimelineView(.animation) { timeline in
                    let progress = timeline.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
                    let center = -Self.halfBand + progress * (1 + 2 * Self.halfBand)
                    LinearGradient(
                        colors: [.black.opacity(0.55), .black, .black.opacity(0.55)],
                        startPoint: UnitPoint(x: center - Self.halfBand, y: 0.5),
                        endPoint: UnitPoint(x: center + Self.halfBand, y: 0.5)
                    )
                }
                // Room for letters that reach outside their line.
                .padding(-4)
            }
        }
    }
}

extension View {
    func sweep() -> some View { modifier(Sweep()) }
}

// MARK: - Details

extension AnyTransition {
    /// Details rise into place one after another. What they replace fades out first.
    static func analysisDetail(_ order: Int, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 6)).animation(SnapSpring.standard.delay(0.04 * Double(order))),
            removal: .opacity.animation(.easeOut(duration: 0.15))
        )
    }
}

/// Stands in for the title, description and tags during the first analysis.
struct AnalysisPlaceholder: View {
    let titleFont: Font
    var tracking: CGFloat = 0
    let tagHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Analyzing…")
                .font(titleFont)
                .tracking(tracking)
                .foregroundStyle(.primary.opacity(0.85))
                .accessibilityIdentifier("detail-metadata-title")
            shapes
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sweep()
    }

    private var shapes: some View {
        VStack(alignment: .leading, spacing: 12) {
            line(0.94)
            line(0.61)
            HStack(spacing: 8) {
                ForEach([92, 112, 80] as [CGFloat], id: \.self) { width in
                    Capsule()
                        .frame(maxWidth: width)
                        .frame(height: tagHeight)
                }
            }
            .padding(.top, 14)
        }
        .foregroundStyle(.primary.opacity(0.14))
        .accessibilityHidden(true)
    }

    private func line(_ width: CGFloat) -> some View {
        GeometryReader { proxy in
            Capsule().frame(width: proxy.size.width * width)
        }
        .frame(height: 11)
    }
}

/// Why the analysis failed, and a way to try again.
struct AnalysisFailure: View {
    let message: String
    let onRetry: () -> Void

    #if os(macOS)
    private let textFont = Font.system(size: 14)
    private let buttonFont = Font.system(size: 12, weight: .medium)
    private let buttonHeight: CGFloat = 29
    #else
    private let textFont = Font.subheadline
    private let buttonFont = Font.footnote.weight(.medium)
    private let buttonHeight: CGFloat = 44
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(message)
                .font(textFont)
                .foregroundStyle(.secondary)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onRetry) {
                Label("Try Again", systemImage: "arrow.clockwise")
                    .font(buttonFont)
                    .padding(.horizontal, 12)
                    .frame(minHeight: buttonHeight)
                    .contentShape(Capsule())
            }
            .videoMetadataAction()
            .accessibilityHint("Analyzes this item again")
        }
    }
}
