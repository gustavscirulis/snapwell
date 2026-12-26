import SwiftUI

struct MCPSettingsTab: View {
    @Environment(LibraryBridgeServer.self) private var server
    @AppStorage(LibraryBridgeServer.enabledKey) private var isEnabled = false
    @State private var claude = Connection(app: .claude)
    @State private var chatGPT = Connection(app: .chatGPT)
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
                row("Claude", icon: claudeIcon, status: claude.status) {
                    connectControl("Claude", claude, connect: addToClaude)
                }
                row("ChatGPT", icon: chatGPTIcon, status: chatGPT.status) {
                    connectControl("ChatGPT", chatGPT, connect: addToChatGPT)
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
        .task {
            // The helper runs outside Snapwell, so look for its files while this tab is open.
            while !Task.isCancelled {
                let (newClaude, newChatGPT) = (claude.refreshed(), chatGPT.refreshed())
                if newClaude != claude { claude = newClaude }
                if newChatGPT != chatGPT { chatGPT = newChatGPT }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder
    private func connectControl(
        _ name: String, _ connection: Connection, connect: @escaping () -> Void
    ) -> some View {
        if connection.isConnected {
            HStack(spacing: 8) {
                // A Label in a form reserves a wide icon column.
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    Text("Connected")
                }
                Menu {
                    Button("Set Up Again", action: connect)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(name) options")
            }
        } else {
            Button("Connect", action: connect)
                .accessibilityLabel("Connect \(name)")
        }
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
            let started = Date.now
            do {
                try await AIAppSetup.addToClaude()
                claude.waitToConnect(since: started, hint: "Click Install in Claude to finish.")
            } catch {
                claude.message = error.localizedDescription
            }
        }
    }

    private func addToChatGPT() {
        Task {
            do {
                guard try await AIAppSetup.addToChatGPT() else { return }
                chatGPT.waitToConnect(since: .now, hint: "Reopen ChatGPT and start a chat to finish.")
            } catch {
                chatGPT.message = error.localizedDescription
            }
        }
    }
}

/// What the MCP tab shows for one app.
private struct Connection: Equatable {
    private(set) var app: AIAppActivity.App
    /// A setup hint or an error, shown in place of the last use.
    var message: String?
    private var connected: Date?
    private var used: Date?
    /// Set during setup, so that only a new connection counts.
    private var waitingSince: Date?

    init(app: AIAppActivity.App) {
        self.app = app
        self = refreshed()
    }

    var isConnected: Bool { connected != nil && waitingSince == nil }

    var status: String? {
        if let message { return message }
        guard isConnected, let used else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: used), to: calendar.startOfDay(for: .now)).day ?? 0
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return "Last used \(formatter.localizedString(from: DateComponents(day: -max(days, 0))))"
    }

    mutating func waitToConnect(since date: Date, hint: String) {
        waitingSince = date
        message = hint
        self = refreshed()
    }

    func refreshed() -> Connection {
        guard !AutomationEnvironment.isEnabled, let activity = LibraryBridge.activity else { return self }
        var updated = self
        updated.connected = activity.date(of: .connected, by: app)
        updated.used = activity.date(of: .used, by: app)
        if let waitingSince, let connected = updated.connected, connected >= waitingSince {
            updated.waitingSince = nil
            updated.message = nil
        }
        return updated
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
