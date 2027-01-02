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

    var id: String { image }

    #if os(macOS)
    static let all = [
        WhatsNewPage(
            image: "WhatsNewCanvas",
            imageDescription: "Posters arranged freely on a canvas",
            title: "Arrange images on a canvas",
            text: "Open a Space and click the canvas button. Move and resize images freely, or let Tidy Up line them up."),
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
            image: "WhatsNewVideo",
            imageDescription: "A video opened at the moment that matches a search for a cactus room",
            title: "Jump to the right moment in a video",
            text: "Search for a scene to open the video right there. For older videos, choose Redo Analysis first."),
        WhatsNewPage(
            image: "WhatsNewRelated",
            imageDescription: "Related images below the details of an image",
            title: "Find more images like this one",
            text: "Open an image and scroll down for related images, or ones with similar colors."),
        WhatsNewPage(
            image: "WhatsNewComments",
            imageDescription: "Search results with the comment that matches on each image",
            title: "Comment on details, find them later",
            text: "Touch and hold an image in full screen to comment on any part of it. Search finds your comments too."),
    ]
    #endif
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
