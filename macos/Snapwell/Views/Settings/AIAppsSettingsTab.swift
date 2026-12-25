import SwiftUI

struct AIAppsSettingsTab: View {
    @Environment(LibraryBridgeServer.self) private var server
    @AppStorage(LibraryBridgeServer.enabledKey) private var isEnabled = false
    @State private var claudeStatus: String?
    @State private var chatGPTStatus: String?
    @State private var didCopy = false

    var body: some View {
        Form {
            Section {
                Toggle("Let AI apps search my library", isOn: $isEnabled)
                    .accessibilityIdentifier("ai-app-access-toggle")
            } footer: {
                Text("AI apps on this Mac can search and view your library, but can't change it. "
                     + "Anything they view is sent to the company that runs the app, such as Anthropic or OpenAI.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isEnabled, !server.isRunning {
                Text("Snapwell couldn't start sharing. Quit and reopen Snapwell, then try again.")
                    .foregroundStyle(.orange)
            }

            if isEnabled {
                Section("Connect") {
                    row("Claude", detail: claudeStatus ?? "Click Install when Claude opens.") {
                        Button("Add to Claude") { addToClaude() }
                    }
                    row("ChatGPT", detail: chatGPTStatus ?? "Click Allow, then reopen ChatGPT.") {
                        Button("Add to ChatGPT…") { addToChatGPT() }
                    }
                    row("Other apps", detail: "Add a local (STDIO) MCP server with this command.") {
                        Button(didCopy ? "Copied" : "Copy Command") {
                            AIAppSetup.copyHelperPath()
                            didCopy = true
                        }
                    }
                }

                Section {
                    Text("Then ask something like “Find onboarding screens in my Snapwell library.”")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: isEnabled) { _, enabled in server.setEnabled(enabled) }
    }

    private func row(_ title: String, detail: String, @ViewBuilder button: () -> some View) -> some View {
        LabeledContent {
            button()
        } label: {
            Text(title)
            Text(detail)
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
                chatGPTStatus = "Added. Quit and reopen ChatGPT to finish."
            } catch {
                chatGPTStatus = error.localizedDescription
            }
        }
    }
}
