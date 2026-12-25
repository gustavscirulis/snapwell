import SwiftUI

struct MCPSettingsTab: View {
    @Environment(LibraryBridgeServer.self) private var server
    @AppStorage(LibraryBridgeServer.enabledKey) private var isEnabled = false
    @State private var claudeStatus: String?
    @State private var chatGPTStatus: String?
    @State private var isShowingOtherApps = false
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
                    Button("Set Up") { isShowingOtherApps = true }
                        .accessibilityLabel("Set up other apps")
                        .popover(isPresented: $isShowingOtherApps, arrowEdge: .bottom) { OtherAppsSetup() }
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

private struct OtherAppsSetup: View {
    private enum Copied { case command, json }
    @State private var copied: Copied?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Snapwell in the other app")
                .font(.headline)

            option(
                "If it has a form for adding MCP servers",
                detail: "Name it Snapwell, choose STDIO or Local, and paste this as the command. Leave everything else empty.",
                button: copied == .command ? "Copied" : "Copy Command"
            ) {
                AIAppSetup.copy(AIAppSetup.helperURL.path)
                copied = .command
            }

            option(
                "If it uses a JSON file, like Cursor",
                detail: "Paste this into the app's MCP settings file. If the file already lists servers, add only the \u{201C}snapwell\u{201D} part.",
                button: copied == .json ? "Copied" : "Copy JSON"
            ) {
                guard let json = try? AIAppSetup.jsonConfiguration(helperPath: AIAppSetup.helperURL.path) else { return }
                AIAppSetup.copy(json)
                copied = .json
            }

            Text("Then restart the app.")
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 360)
    }

    private func option(
        _ title: String, detail: String, button: String, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
        }
    }
}
