import SwiftUI

/// Remembers whether this device should show what's new in version 2.0.
/// Only people who already used Snapwell here before updating see it, and only once.
struct WhatsNewStore {
    private static let key = "whatsNew_2.0"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Call early at launch, before anything else leaves traces that make a new user look like an existing one.
    func recordLaunch(isExistingUser: Bool) {
        guard defaults.string(forKey: Self.key) == nil else { return }
        defaults.set(isExistingUser ? "pending" : "done", forKey: Self.key)
    }

    var isPending: Bool { defaults.string(forKey: Self.key) == "pending" }

    /// Called when the tour opens, not when it closes, so that quitting halfway doesn't bring it back.
    func markShown() {
        defaults.set("done", forKey: Self.key)
    }

    /// For debug controls and automation.
    func showAgain() {
        defaults.set("pending", forKey: Self.key)
    }
}

struct WhatsNewPage: Identifiable, Equatable {
    let image: String
    let imageDescription: String
    let title: String
    let text: String
    /// The side to keep when there isn't room for the whole picture.
    var anchor = Alignment.center

    var id: String { image }

    #if os(macOS)
    static let all = [
        WhatsNewPage(
            image: "WhatsNewCanvas",
            imageDescription: "Posters arranged freely on a canvas",
            title: "Arrange images on a canvas",
            text: "Open a Space and click the canvas button. Move and resize images freely, or let Tidy Up line them up."),
        WhatsNewPage(
            image: "WhatsNewAIApps",
            imageDescription: "Claude finds images in Snapwell, and ChatGPT saves one to it",
            title: "Use your library in Claude and ChatGPT",
            text: "Ask them to find, add, or organize images for you. To connect them, open Settings > MCP."),
        WhatsNewPage(
            image: "WhatsNewWebPages",
            imageDescription: "A grid of web pages saved at their full height",
            title: "Save full-height web pages",
            text: "Save any page from Chrome or Dia with one click. Add the extension in Settings."),
        WhatsNewPage(
            image: "WhatsNewVideo",
            imageDescription: "A video opened at the moment that matches a search for a fireplace",
            title: "Jump to the right moment in a video",
            text: "Search for a scene to open the video right there. For older videos, choose Redo Analysis first."),
        WhatsNewPage(
            image: "WhatsNewRelated",
            imageDescription: "Related images below the details of an image",
            title: "Find more images like this one",
            text: "Open an image and scroll down for related images, or ones with similar colors."),
        WhatsNewPage(
            image: "WhatsNewComments",
            imageDescription: "A comment pinned to one part of an image",
            title: "Comment on details, find them later",
            text: "Press C while viewing an image to comment on any part of it. Search finds your comments too."),
    ]
    #else
    static let all = [
        WhatsNewPage(
            image: "WhatsNewCanvas",
            imageDescription: "Posters arranged freely on a canvas",
            title: "Arrange images on a canvas",
            text: "Open a Space and tap the canvas button. Hold an image to move it. Your Mac shows the same layout."),
        WhatsNewPage(
            image: "WhatsNewAIApps",
            imageDescription: "Claude finds images in Snapwell",
            title: "Use your library in Claude and ChatGPT",
            text: "Ask them on your Mac to find, add, or organize images. Connect them in Snapwell for Mac, in Settings > MCP.",
            anchor: .top),
        WhatsNewPage(
            image: "WhatsNewVideo",
            imageDescription: "A video opened at the moment that matches a search for a cactus room",
            title: "Jump to the right moment in a video",
            text: "Search for a scene to open the video right there. For older videos, choose Redo Analysis first.",
            anchor: .bottom),
        WhatsNewPage(
            image: "WhatsNewRelated",
            imageDescription: "Related images below the details of an image",
            title: "Find more images like this one",
            text: "Open an image and scroll down for related images, or ones with similar colors.",
            anchor: .top),
        WhatsNewPage(
            image: "WhatsNewComments",
            imageDescription: "Search results with the comment that matches on each image",
            title: "Comment on details, find them later",
            text: "Touch and hold an image in full screen to comment on any part of it. Search finds your comments too."),
    ]
    #endif
}

/// Names the tour in the colors of the launch label on snapwell.co.
struct WhatsNewLabel: View {
    private static let border = LinearGradient(
        colors: [
            Color(red: 1, green: 0.702, blue: 0.541), Color(red: 0.957, green: 0.561, blue: 0.694),
            Color(red: 0.718, green: 0.651, blue: 1), Color(red: 0.561, green: 0.816, blue: 1),
        ], startPoint: .leading, endPoint: .trailing)
    private static let text = LinearGradient(
        colors: [
            Color(red: 1, green: 0.816, blue: 0.71), Color(red: 1, green: 0.757, blue: 0.839),
            Color(red: 0.847, green: 0.808, blue: 1), Color(red: 0.765, green: 0.902, blue: 1),
        ], startPoint: .leading, endPoint: .trailing)

    var body: some View {
        Text("Introducing Snapwell 2")
            #if os(macOS)
            .font(.body.weight(.semibold))
            #else
            .font(.subheadline.weight(.semibold))
            #endif
            .foregroundStyle(Self.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background {
                Capsule()
                    .fill(Color(red: 0.082, green: 0.075, blue: 0.11))
                    .strokeBorder(Self.border, lineWidth: 1.5)
                    .shadow(color: Color(red: 0.776, green: 0.549, blue: 0.863).opacity(0.42), radius: 14)
            }
    }
}

/// The title of a page. Confetti lands on it, so its letters are also drawn on their own.
struct WhatsNewTitle: View {
    let text: String

    var body: some View {
        #if os(macOS)
        Text(text)
            .font(.largeTitle.weight(.semibold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        #else
        Text(text)
            .font(.title.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}

/// Throws confetti from the label once, on the first page. It lies where it landed when people come back to the page.
struct WhatsNewConfetti: ViewModifier {
    nonisolated static let space = "whatsNewPage"

    let confetti: Confetti
    let title: String
    let label: CGRect
    let titleFrame: CGRect

    @State private var size = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    // Little wider than the title, like on snapwell.co. Spread over the whole page it looks like snow.
    #if os(macOS)
    private static let burst = Confetti.Burst(count: 100, lean: 0, reach: 0.6)
    #else
    private static let burst = Confetti.Burst(count: 80, lean: 0.3, reach: 0.5)
    #endif

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .overlay { ConfettiView(confetti: confetti) }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                if case .active(let point) = phase { confetti.brush(at: point) }
            }
            #if os(iOS)
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded {
                confetti.brush(at: $0.location)
            })
            #endif
            .coordinateSpace(.named(Self.space))
            // Starts over until both are laid out, because it only sees the frames it started with.
            .task(id: [label, titleFrame]) {
                guard !reduceMotion, !confetti.hasStarted else { return }
                // The sheet slides in first.
                try? await Task.sleep(for: .seconds(0.7))
                guard !Task.isCancelled, !confetti.hasStarted, !label.isEmpty, !titleFrame.isEmpty else { return }
                confetti.start(Self.burst, from: label, onto: field, in: size)
            }
            .onChange(of: titleFrame) { confetti.move(onto: field, in: size) }
    }

    private var field: LetterField? {
        LetterField(
            text: WhatsNewTitle(text: title).environment(\.dynamicTypeSize, dynamicTypeSize), frame: titleFrame)
    }
}

struct WhatsNewPageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(.primary.opacity(index == current ? 0.9 : 0.25))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}
