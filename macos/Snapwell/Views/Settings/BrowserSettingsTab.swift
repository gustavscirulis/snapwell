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

    private var status: String {
        let isAdding = access.addingUntil.map { $0 > .now } ?? false
        if access.isConnected, !isAdding { return "Ready. Click Snapwell in your browser's toolbar to save the whole page." }
        return "Click Add to Chrome on the page that opened to finish."
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 40, height: 40)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Snapwell browser extension")
                            .font(.headline)
                        Text("Adds a button to your browser that saves full-page screenshots to Snapwell.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }

            Section("Browsers") {
                ForEach(browsers) { browser in
                    LabeledContent {
                        Button("Add") { add(to: browser) }
                            .accessibilityLabel("Add to \(browser.name)")
                    } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: browser.icon)
                                .resizable()
                                .frame(width: 28, height: 28)
                                .accessibilityHidden(true)
                            Text(browser.name)
                        }
                    }
                }
                if browsers.isEmpty {
                    Text("Install Google Chrome or Dia to save pages from your browser.")
                        .foregroundStyle(.secondary)
                }
            }

            if access.isOn {
                Section {
                    LabeledContent(status) {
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
            try access.startAdding()
            guard let page = URL(string: PageCapture.storePage) else { return }
            NSWorkspace.shared.open(
                [page], withApplicationAt: browser.app, configuration: NSWorkspace.OpenConfiguration())
        }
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
