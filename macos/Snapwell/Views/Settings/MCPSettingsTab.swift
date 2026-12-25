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
                    Button("Connect…") { isShowingOtherApps = true }
                        .accessibilityLabel("Connect other apps")
                }
            }
            .disabled(!isEnabled)
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingOtherApps) { OtherAppsSetup() }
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
    private enum Copied { case json, command }
    @Environment(\.dismiss) private var dismiss
    @State private var copied: Copied?
    private let json = (try? AIAppSetup.jsonConfiguration(helperPath: AIAppSetup.helperURL.path)) ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect another app")
                .font(.headline)
            Text("Paste this into the app's MCP settings, then restart the app.")

            Text(json)
                .font(.system(.subheadline, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))

            HStack {
                Button(copied == .command ? "Copied" : "Copy Command Only") {
                    AIAppSetup.copy(AIAppSetup.helperURL.path)
                    copied = .command
                }
                .help("For apps that ask for a command. Choose STDIO if asked for a type.")
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(copied == .json ? "Copied" : "Copy") {
                    AIAppSetup.copy(json)
                    copied = .json
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .multilineTextAlignment(.leading)
        .padding(20)
        // Fits the path in /Applications on one line.
        .frame(width: 580)
    }
}
