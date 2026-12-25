import SwiftUI

struct MCPSettingsTab: View {
    @Environment(LibraryBridgeServer.self) private var server
    @AppStorage(LibraryBridgeServer.enabledKey) private var isEnabled = false
    @State private var claudeStatus: String?
    @State private var chatGPTStatus: String?
    @State private var didCopy = false
    @State private var claudeIcon = AIAppSetup.appIcon(AIAppSetup.claudeBundleIDs)
    @State private var chatGPTIcon = AIAppSetup.appIcon(AIAppSetup.chatGPTBundleIDs)

    var body: some View {
        Form {
            Section {
                Toggle("MCP server", isOn: $isEnabled)
                    .accessibilityIdentifier("mcp-server-toggle")
                if isEnabled, !server.isRunning {
                    Text("Couldn't start. Quit and reopen Snapwell.")
                        .foregroundStyle(.orange)
                }
            } footer: {
                Text("AI apps you connect can search, add to and organise your library.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Apps") {
                row("Claude", icon: claudeIcon, status: claudeStatus) {
                    Button("Connect") { addToClaude() }
                        .accessibilityLabel("Connect Claude")
                }
                row("ChatGPT", icon: chatGPTIcon, status: chatGPTStatus) {
                    Button("Connect") { addToChatGPT() }
                        .accessibilityLabel("Connect ChatGPT")
                }
                row("Other apps", icon: nil, status: nil) {
                    Button(didCopy ? "Copied" : "Copy Command") {
                        AIAppSetup.copyHelperPath()
                        didCopy = true
                    }
                }
            }
            .disabled(!isEnabled)
        }
        .formStyle(.grouped)
        .onChange(of: isEnabled) { _, enabled in server.setEnabled(enabled) }
    }

    private func row(
        _ title: String, icon: NSImage?, status: String?, @ViewBuilder button: () -> some View
    ) -> some View {
        LabeledContent {
            button()
        } label: {
            HStack(spacing: 10) {
                Group {
                    if let icon {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 28, height: 28)
                .opacity(isEnabled ? 1 : 0.5)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let status {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func addToClaude() {
        Task {
            do {
                try await AIAppSetup.addToClaude()
                claudeStatus = "Click Install in Claude to finish."
            } catch {
                claudeStatus = error.localizedDescription
            }
        }
    }

    private func addToChatGPT() {
        Task {
            do {
                guard try await AIAppSetup.addToChatGPT() else { return }
                chatGPTStatus = "Quit and reopen ChatGPT to finish."
            } catch {
                chatGPTStatus = error.localizedDescription
            }
        }
    }
}
