import SwiftUI

struct ChromeSettingsTab: View {
    @State private var state = ChromeSetup.state
    @State private var error: String?
    @State private var icon = AIAppSetup.appIcon([ChromeSetup.bundleID])

    private var status: String? {
        if let error { return error }
        return switch state {
        case .notConnected: nil
        case .needsExtension: "Add the Snapwell extension in Chrome to finish."
        case .connected: "Connected"
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button(state == .notConnected ? "Connect" : "Reconnect") { connect() }
                        .accessibilityLabel(state == .notConnected ? "Connect Chrome" : "Reconnect Chrome")
                } label: {
                    HStack(spacing: 10) {
                        Group {
                            if let icon {
                                Image(nsImage: icon).resizable()
                            } else {
                                Image(systemName: "globe")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Google Chrome")
                            if let status {
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } footer: {
                Text("Save the full height of any web page with one click.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            // The extension reports in from Chrome, so keep looking while this is open.
            while !Task.isCancelled {
                state = ChromeSetup.state
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func connect() {
        Task {
            do {
                guard try await ChromeSetup.connect() else { return }
                error = nil
                state = ChromeSetup.state
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
