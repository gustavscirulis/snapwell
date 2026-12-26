import SwiftUI

/// Adds the extension that saves full-page captures.
struct BrowserSettingsTab: View {
    private struct Browser: Identifiable {
        let id: String
        let name: String
        let app: URL
        let icon: NSImage
    }

    private let access = PageCaptureAccess.shared
    @State private var browsers = Self.installedBrowsers()
    @State private var error: String?

    private func status(of browser: Browser) -> String? {
        if access.isAdding(browser.id) {
            return PageCapture.isPublished
                ? "Click Add to Chrome on the store page."
                : "Turn on Developer mode, click Load unpacked and choose the extension folder."
        }
        return access.addedBrowsers.contains(browser.id) ? "Click Snapwell in the toolbar to save a page." : nil
    }

    var body: some View {
        Form {
            Section {
                ForEach(browsers) { browser in
                    LabeledContent {
                        if access.isAdding(browser.id) {
                            Button(PageCapture.isPublished ? "Open Store Page" : "Open Extensions") { openPage(in: browser) }
                        } else if access.addedBrowsers.contains(browser.id) {
                            Label("Added", systemImage: "checkmark")
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Add") { add(to: browser) }
                                .accessibilityLabel("Add to \(browser.name)")
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: browser.icon)
                                .resizable()
                                .frame(width: 28, height: 28)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(browser.name)
                                if let status = status(of: browser) {
                                    Text(status)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if browsers.isEmpty {
                    Text("Install Google Chrome or Dia to save pages from your browser.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Add Snapwell to your browser to save the full height of any web page with one click.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if access.isOn {
                Section {
                    LabeledContent("Save pages from browsers") {
                        Button("Turn Off") { run { try access.turnOff() } }
                    }
                    if access.waitingBrowser != nil {
                        LabeledContent("Another browser wants to save pages to Snapwell.") {
                            Button("Allow") { run { try access.allowWaitingBrowser() } }
                        }
                    }
                }
            }
            if let error {
                Text(error)
                    .foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
        .onAppear { access.refresh() }
    }

    private func add(to browser: Browser) {
        run {
            try access.startAdding(browser.id)
            openPage(in: browser)
        }
    }

    /// Until the extension is in the store, it's loaded from a folder on the extensions page.
    private func openPage(in browser: Browser) {
        let address = PageCapture.isPublished
            ? "https://chromewebstore.google.com/detail/\(PageCapture.storeExtensionID)" : "chrome://extensions"
        guard let page = URL(string: address) else { return }
        NSWorkspace.shared.open(
            [page], withApplicationAt: browser.app, configuration: NSWorkspace.OpenConfiguration())
    }

    private func run(_ action: () throws -> Void) {
        do {
            try action()
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        PageCaptureServer.shared.update()
    }

    /// The default browser comes first.
    private static func installedBrowsers() -> [Browser] {
        let defaultBrowser = URL(string: "https://snapwell.co")
            .flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        return [("com.google.Chrome", "Google Chrome"), ("company.thebrowser.dia", "Dia")]
            .compactMap { id, name in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map {
                    Browser(id: id, name: name, app: $0, icon: NSWorkspace.shared.icon(forFile: $0.path))
                }
            }
            .sorted { first, _ in first.app == defaultBrowser }
    }
}
