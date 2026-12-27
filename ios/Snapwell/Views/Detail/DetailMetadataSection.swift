import AVFoundation
import SwiftUI
import UIKit

struct DetailMetadataSection: View {
    let item: MediaItem
    let compact: Bool
    var image: UIImage?
    var comments: [ImageComment] = []
    var onOpenComment: ((ImageComment) -> Void)?
    let chapterInset: CGFloat
    let player: AVPlayer?
    let scroll: ScrollViewProxy
    @Binding var chapterFrame: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chapters: [VideoMoment] {
        guard item.isVideo, let player else { return [] }
        return VideoMoment.chapters(item.videoMoments, duration: item.duration ?? player.currentItem?.duration.seconds ?? 0)
    }

    let onRetryAnalysis: () -> Void
    var onSearchPattern: ((String) -> Void)?

    var body: some View {
        Group {
            if !hasNarrative {
                record
            } else if compact {
                VStack(alignment: .leading, spacing: 28) {
                    narrative
                    record
                }
            } else {
                HStack(alignment: .top, spacing: 48) {
                    narrative
                        .frame(maxWidth: .infinity, alignment: .leading)
                    record
                        .frame(width: 250)
                }
            }
        }
    }

    @State private var showAllTags = false

    private var narrative: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch phase {
            case .analyzing:
                AnalysisPlaceholder(titleFont: .title3.weight(.semibold), tagHeight: 36)
                    .transition(.analysisDetail(0, reduceMotion: reduceMotion))
            case .failed:
                Text(item.analysisFailureTitle)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.analysisDetail(0, reduceMotion: reduceMotion))
                AnalysisFailure(message: item.analysisError ?? "", onRetry: onRetryAnalysis)
                    .padding(.top, 8)
                    .transition(.analysisDetail(1, reduceMotion: reduceMotion))
            case .idle, .updating, .updateFailed:
                if phase == .updating {
                    Text("Updating…")
                        .font(.footnote.weight(.medium))
                        .sweep()
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }
                if let description {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .contentTransition(.opacity)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.analysisDetail(0, reduceMotion: reduceMotion))
                }
                if phase == .updateFailed {
                    AnalysisFailure(message: "Couldn’t update these details. \(item.analysisError ?? "")", onRetry: onRetryAnalysis)
                        .padding(.top, description == nil ? 0 : 16)
                        .transition(.analysisDetail(1, reduceMotion: reduceMotion))
                }
            }

            if phase != .analyzing, let player, chapters.count > 1 {
                VideoChapterList(chapters: chapters, player: player, scroll: scroll)
                    .id(ObjectIdentifier(player))
                    // Keep the first preview aligned with the text, but let the
                    // scrolling viewport and its swipe target reach both edges.
                    .contentMargins(.horizontal, chapterInset, for: .scrollContent)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chapterFrame = $0 }
                    .onDisappear { chapterFrame = .zero }
                    .padding(.horizontal, -chapterInset)
                    .padding(.top, hasNarrativeLead ? 18 : 0)
                    .transition(.analysisDetail(1, reduceMotion: reduceMotion))
            }

            if phase != .analyzing, let patterns = item.analysisResult?.patterns, !patterns.isEmpty {
                Group {
                    if #available(iOS 26, *) {
                        GlassEffectContainer(spacing: 8) {
                            patternFlow(patterns)
                        }
                    } else {
                        patternFlow(patterns)
                    }
                }
                .padding(.top, chapters.count > 1 ? 16 : (hasNarrativeLead ? 24 : 0))
                .transition(.analysisDetail(2, reduceMotion: reduceMotion))
            }

            if !comments.isEmpty {
                ImageCommentList(
                    comments: comments, image: image.map { Image(uiImage: $0) }, aspectRatio: item.aspectRatio
                ) { onOpenComment?($0) }
                    .padding(.top, hasNarrativeLead || hasPatterns ? 28 : 0)
            }
        }
        .animation(SnapSpring.resolvedStandard, value: phase)
    }

    private var phase: AnalysisPhase { item.analysisPhase }

    private func patternFlow(_ patterns: [PatternTag]) -> some View {
        FlowLayout(spacing: 8) {
            let limit = item.isVideo && !showAllTags ? 4 : patterns.count
            ForEach(patterns.prefix(limit), id: \.name) { pattern in
                patternButton(pattern)
            }
            if item.isVideo && patterns.count > 4 {
                Button { showAllTags.toggle() } label: {
                    Text(showAllTags ? "Less" : "+\(patterns.count - 4) more")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .foregroundStyle(.secondary)
                }
                .videoMetadataAction()
            }
        }
    }

    @ViewBuilder
    private func patternButton(_ pattern: PatternTag) -> some View {
        let button = Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSearchPattern?(pattern.name)
        } label: {
            Text(pattern.name)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pattern: \(pattern.name)")
        .accessibilityHint("Searches for items with this pattern")

        if #available(iOS 26, *) {
            button.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            button.background(.ultraThinMaterial, in: Capsule())
        }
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
            ImageColorsRow(itemID: item.id, thumbnail: item.thumbnailURL)
            if let urlString = item.sourceURL, let url = URL(string: urlString) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Original")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    SourceLinkButton(url: url)
                }
                .font(.footnote)
                .padding(.vertical, 13)
            }
        }
    }

    private var description: String? {
        guard let result = item.analysisResult else { return nil }
        if item.isVideo { return result.videoOverview }
        let context = result.imageContext.trimmingCharacters(in: .whitespacesAndNewlines)
        return context.isEmpty || context == result.imageSummary ? nil : context
    }

    private var hasNarrativeLead: Bool {
        phase != .idle || description != nil
    }

    private var hasNarrative: Bool {
        chapters.count > 1 || hasNarrativeLead || hasPatterns || !comments.isEmpty
    }

    private var hasPatterns: Bool {
        !(item.analysisResult?.patterns.isEmpty ?? true)
    }

    private func recordRow(_ label: String, _ value: String, monospacedValue: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(monospacedValue ? .footnote.monospaced() : .footnote)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .padding(.vertical, 13)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.1))
                .frame(height: 1)
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

struct SourceLinkButton: View {
    let url: URL
    @Environment(\.openURL) private var openURL

    private var label: String {
        guard let host = url.host?.lowercased() else { return "View source" }
        if host == "x.com" || host.hasSuffix(".x.com") ||
            host == "twitter.com" || host.hasSuffix(".twitter.com") {
            return "View on X"
        }
        return "View source"
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            openURL(url)
        } label: {
            Label(label, systemImage: "arrow.up.right")
                .font(.footnote.weight(.medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityAddTraits(.isLink)
        .accessibilityHint("Opens the original source in your browser")
    }
}
