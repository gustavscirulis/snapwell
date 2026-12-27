import AppKit
import SwiftUI

/// Shown instead of the library while its files can't be reached.
struct LibraryUnavailableView: View {
    @Environment(LibraryAvailability.self) private var availability
    @State private var confirmsOpening = false

    private var isICloudUnavailable: Bool { availability.state == .iCloudUnavailable }

    var body: some View {
        ContentUnavailableView {
            Label(
                isICloudUnavailable ? "iCloud Drive isn’t available" : "Snapwell can’t find your library",
                systemImage: isICloudUnavailable ? "icloud.slash" : "questionmark.folder"
            )
        } description: {
            Text(isICloudUnavailable
                 ? "Your library is in iCloud. Sign in to iCloud and turn on iCloud Drive for Snapwell in System Settings."
                 : "The library’s folders are missing. If you moved them, put them back and try again. If you have a backup, start with an empty library and restore it in Settings > Backup.")
        } actions: {
            Button("Try Again") { availability.check() }
                .buttonStyle(.borderedProminent)
            Button(isICloudUnavailable ? "Use a Library on This Mac…" : "Start with an Empty Library…") {
                confirmsOpening = true
            }
            .buttonStyle(.link)
        }
        .confirmationDialog("Start without your existing library?", isPresented: $confirmsOpening) {
            Button("Start Empty Library") { availability.openAnyway() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isICloudUnavailable
                 ? "Your items stay in iCloud and come back when iCloud is available again."
                 : "Snapwell will stop listing the items whose files are missing.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            availability.check()
        }
    }
}
