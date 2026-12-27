import ImageIO
import SwiftUI

/// Says that something just added was already in the library.
struct DuplicateNotice: View {
    let matches: [DuplicateCheck.Match]
    /// The one the library already had, for the first match.
    let existing: MediaItem
    let thumbnails: URL
    /// Gets the frame of the picture where full screen expects it, and the picture.
    let onShow: (CGRect, CGImage?) -> Void
    let onRemoveNew: () -> Void
    let onDismiss: () -> Void

    @State private var picture: CGImage?
    @State private var pictureFrame: CGRect = .zero
    @State private var isHovered = false
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    #if os(macOS)
    @Environment(\.appearsActive) private var isActive
    #else
    @Environment(\.scenePhase) private var scenePhase
    private var isActive: Bool { scenePhase == .active }
    #endif

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                summary
                buttons
            }
            VStack(alignment: .leading, spacing: 10) {
                summary
                buttons
            }
        }
        .padding(9)
        .modifier(NoticeBackground())
        .padding(.horizontal, 12)
        .onHover { isHovered = $0 }
        #if os(iOS)
        .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.height > 20 { onDismiss() } })
        .accessibilityAction(.escape, onDismiss)
        #endif
        .task(id: Request(matches: matches, isWaiting: isHovered || !isActive)) {
            // Such as when a browser saved it while another app is in front.
            guard !isHovered, isActive else { return }
            // VoiceOver needs longer to reach the buttons.
            try? await Task.sleep(for: .seconds(isVoiceOverOn ? 40 : 12))
            if !Task.isCancelled { onDismiss() }
        }
        .task(id: existing.id) {
            picture = await Self.load(thumbnails.appendingPathComponent("\(existing.id).jpg"))
        }
        .onChange(of: matches, initial: true) { AccessibilityNotification.Announcement(title).post() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("duplicate-notice")
    }

    private struct Request: Equatable {
        let matches: [DuplicateCheck.Match]
        let isWaiting: Bool
    }

    private var summary: some View {
        HStack(spacing: 12) {
            Color.secondary.opacity(0.2)
                .overlay {
                    if let picture {
                        Image(decorative: picture, scale: 1).resizable().scaledToFill()
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .onGeometryChange(for: CGRect.self) { Self.frame(of: $0) } action: {
                    pictureFrame = $0
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.semibold)
                #if os(macOS)
                Text(details).foregroundStyle(.secondary)
                #endif
            }
            .font(.callout)
            .lineLimit(2)
            .accessibilityElement(children: .combine)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Button("Show") { onShow(pictureFrame, picture) }
                .accessibilityHint("Opens the one that was already in your library")
                .accessibilityIdentifier("duplicate-show")
            Button("Remove New", action: onRemoveNew)
                .accessibilityHint("Moves the one you just added to the Trash")
                .accessibilityIdentifier("duplicate-remove-new")
            #if os(macOS)
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .help("Keep both")
            #endif
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        #if os(macOS)
        .controlSize(.large)
        #else
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        #endif
        .fixedSize()
    }

    private nonisolated static func frame(of proxy: GeometryProxy) -> CGRect {
        #if os(macOS)
        proxy.frame(in: .named(DetailCoordinateSpace.splitViewRoot))
        #else
        proxy.frame(in: .global)
        #endif
    }

    private var title: String { Self.title(for: matches) }

    static func title(for matches: [DuplicateCheck.Match]) -> String {
        guard matches.allSatisfy(\.isExact) else { return "Similar to one in your library" }
        return matches.count > 1 ? "\(matches.count) already in your library" : "Already in your library"
    }

    #if os(macOS)
    private var details: String {
        let isThisYear = Calendar.current.isDate(existing.createdAt, equalTo: .now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.day().month(.wide)
        let date = existing.createdAt.formatted(isThisYear ? style : style.year())
        return (["Added \(date)"] + existing.orderedSpaces.prefix(1).map(\.name)).joined(separator: " · ")
    }
    #endif

    private nonisolated static func load(_ url: URL) async -> CGImage? {
        guard ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

private struct NoticeBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26, iOS 26, *) {
            content
                .glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
        } else {
            material(content, shape)
        }
    }

    private func material(_ content: Content, _ shape: RoundedRectangle) -> some View {
        content
            .background(.regularMaterial, in: shape)
            .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
    }
}
