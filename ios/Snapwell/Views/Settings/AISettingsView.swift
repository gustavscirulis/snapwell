import SwiftUI

struct AISettingsView: View {
    @Environment(AppState.self) private var appState
    @EnvironmentObject private var fileSystem: FileSystemManager
    @EnvironmentObject private var keySyncService: KeySyncService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system.rawValue

    // On by default, unlike on Mac, because iPhone videos have always played with sound.
    @AppStorage("videoAudioEnabled") private var playsVideoSound = true

    @State private var apiKeyInput = ""
    @State private var hasKey = false
    @State private var saveError: String?
    @State private var keyWarning: String?
    @State private var discoveryError: String?
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var showsRemoveConfirmation = false
    @State private var appleIntelligenceAvailability: AppleIntelligenceAvailability = .unknown

    private var provider: AIProvider {
        keySyncService.activeProvider.flatMap(AIProvider.init(rawValue:)) ?? .openai
    }

    private var appearanceSelection: Binding<String> {
        Binding(
            get: { (AppearanceMode(rawValue: appearanceMode) ?? .system).rawValue },
            set: { appearanceMode = $0 }
        )
    }

    private var providerBinding: Binding<String> {
        Binding(
            get: { provider.rawValue },
            set: { rawValue in
                guard let provider = AIProvider(rawValue: rawValue) else { return }
                keySyncService.selectProvider(provider, rootURL: fileSystem.rootURL)
            }
        )
    }

    private var providerOptions: [AIProvider] {
        ([.appleIntelligence] + AIProvider.allCases.filter { $0 != .appleIntelligence })
            .filter { $0.canAnalyzeOnCurrentPlatform || $0 == provider }
    }

    private var modelBinding: Binding<String> {
        Binding(
            get: { keySyncService.modelSelection(for: provider) },
            set: { model in
                keySyncService.setModel(model, for: provider, rootURL: fileSystem.rootURL)
            }
        )
    }

    private var keyPlaceholder: String {
        switch provider {
        case .openai: "sk-..."
        case .anthropic: "sk-ant-..."
        case .gemini: "AIza..."
        case .openrouter: "sk-or-..."
        case .ollama: ""
        case .appleIntelligence: ""
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Mode", selection: appearanceSelection) {
                        ForEach(AppearanceMode.allCases, id: \.rawValue) { mode in
                            Text(mode.label)
                                .tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("appearance-mode-picker")
                    .accessibilityValue((AppearanceMode(rawValue: appearanceMode) ?? .system).label)

                    GridColumnChooser(preferences: appState.gridColumns)
                    LibraryShuffleToggle(preferences: appState.libraryShuffle)
                }

                Section("Video") {
                    VideoScreensSetting()
                    Toggle("Play video with sound", isOn: $playsVideoSound)
                }

                if fileSystem.isUsingiCloud, let root = fileSystem.rootURL {
                    Section("iCloud") {
                        LibraryDownloadSettings(root: root)
                    }
                }

                Section("Backup") {
                    NavigationLink("Back Up and Restore") {
                        LibraryBackupSettings(controller: .shared)
                            .navigationTitle("Backup")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                    .accessibilityIdentifier("backup-settings")
                }

                Section {
                    Picker("Provider", selection: providerBinding) {
                        ForEach(providerOptions, id: \.rawValue) { option in
                            Text(option == .ollama ? "Ollama — Mac only" : option.displayName)
                                .tag(option.rawValue)
                        }
                    }
                } header: {
                    Text("Provider")
                } footer: {
                    if provider == .ollama {
                        Text("Ollama was selected on your Mac. Choose a cloud provider here if you want this device to analyze new items immediately.")
                    } else if provider == .appleIntelligence {
                        Text("Apple Intelligence analyzes media on-device without an API key.")
                    } else {
                        Text("Snapwell sends media directly to the provider you choose. Your API key is stored securely in Keychain.")
                    }
                }

                if provider == .ollama {
                    Section {
                        Label("Analyzed on your Mac", systemImage: "desktopcomputer")
                        LabeledContent("Model", value: ollamaModelLabel)
                    } header: {
                        Text("Local Analysis")
                    } footer: {
                        Text("Ollama runs on your Mac. Items you save on this device will be analyzed after they sync to Snapwell on your Mac.")
                    }
                } else if provider == .appleIntelligence {
                    appleIntelligenceSection
                } else {
                    Section("API Key") {
                        if hasKey {
                            Label("API Key Saved", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .accessibilityLabel("\(provider.displayName) API key saved")

                            Button("Remove API Key", role: .destructive) {
                                showsRemoveConfirmation = true
                            }
                        } else {
                            SecureField(keyPlaceholder, text: $apiKeyInput)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onSubmit(saveAPIKey)

                            Button("Save API Key") {
                                saveAPIKey()
                            }
                            .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if let keyWarning {
                            Label(keyWarning, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }

                        if let saveError {
                            Label(saveError, systemImage: "xmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }

                    if hasKey {
                        modelSection
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: provider) {
            refreshAppleIntelligenceAvailability()
            guard provider != .ollama && provider != .appleIntelligence else {
                hasKey = false
                discoveredModels = []
                discoveryError = nil
                isLoadingModels = false
                return
            }
            hasKey = keySyncService.hasAPIKey(for: provider)
            apiKeyInput = ""
            keyWarning = nil
            saveError = nil
            await loadModels(for: provider)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshAppleIntelligenceAvailability()
            }
        }
        .confirmationDialog(
            "Remove \(provider.displayName) API Key?",
            isPresented: $showsRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove API Key", role: .destructive) {
                removeAPIKey()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("AI analysis with this provider will stop until you save another key.")
        }
        // Presented sheets do not reliably inherit a changed root override until
        // they are presented again, so keep Settings in sync while it is open.
        .preferredColorScheme(AppearanceMode.colorScheme(for: appearanceMode))
    }

    @ViewBuilder
    private var appleIntelligenceSection: some View {
        if appleIntelligenceAvailability == .ready {
            Section("On-device Analysis") {
                appleIntelligenceStatusRow
            }
        } else {
            Section {
                appleIntelligenceStatusRow
            } header: {
                Text("On-device Analysis")
            } footer: {
                Text(appleIntelligenceAvailability.statusMessage)
            }
        }
    }

    private var appleIntelligenceStatusRow: some View {
        LabeledContent("Status") {
            Label(
                appleIntelligenceAvailability.statusTitle,
                systemImage: appleIntelligenceAvailability == .ready
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(appleIntelligenceAvailability == .ready ? .green : .orange)
        }
    }

    @ViewBuilder
    private var modelSection: some View {
        Section {
            if isLoadingModels {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Loading available models…")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            } else if !discoveredModels.isEmpty {
                let current = keySyncService.modelSelection(for: provider)
                Picker("Model", selection: modelBinding) {
                    Text(recommendedLabel)
                        .tag(ModelDiscoveryService.autoModelValue)

                    if current != ModelDiscoveryService.autoModelValue,
                       !discoveredModels.contains(where: { $0.id == current }) {
                        Text(current).tag(current)
                    }

                    ForEach(discoveredModels) { model in
                        Text(modelPickerLabel(for: model))
                            .tag(model.id)
                            .disabled(provider == .openrouter && !model.supportsStructuredOutputs)
                    }
                }

                if hasIncompatibleOpenRouterSelection(current) {
                    Text("This model can’t return the structured analysis Snapwell requires. Choose a compatible OpenRouter model.")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else {
                TextField("Model ID", text: modelBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Text("Use “auto” to let Snapwell choose the recommended model.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let discoveryError {
                Label(discoveryError, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Model")
        } footer: {
            Text("Recommended automatically chooses a current vision-capable model and can recover if that model is retired.")
        }
    }

    private var recommendedLabel: String {
        let preferred = ModelDiscoveryService.shared.preferredModel(from: discoveredModels, for: provider)
            ?? discoveredModels.first(where: {
                provider != .openrouter || $0.supportsStructuredOutputs
            })
        return "Recommended (\(preferred?.displayName ?? provider.defaultModel))"
    }

    private func modelPickerLabel(for model: DiscoveredModel) -> String {
        guard provider == .openrouter, !model.supportsStructuredOutputs else {
            return model.displayName
        }
        return "\(model.displayName) — Structured output unavailable"
    }

    private func hasIncompatibleOpenRouterSelection(_ modelID: String) -> Bool {
        guard provider == .openrouter else { return false }
        return discoveredModels.contains {
            $0.id == modelID && !$0.supportsStructuredOutputs
        }
    }

    private var ollamaModelLabel: String {
        let model = keySyncService.activeModel ?? ModelDiscoveryService.autoModelValue
        return model == ModelDiscoveryService.autoModelValue ? "Recommended" : model
    }

    private func saveAPIKey() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        keyWarning = validateKeyPrefix(key, provider: provider)
        do {
            try keySyncService.saveAPIKey(key, for: provider, rootURL: fileSystem.rootURL)
            ModelDiscoveryService.shared.clearCache(for: provider)
            apiKeyInput = ""
            saveError = nil
            hasKey = true
            Task { await loadModels(for: provider) }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func removeAPIKey() {
        do {
            try keySyncService.removeAPIKey(for: provider, rootURL: fileSystem.rootURL)
            ModelDiscoveryService.shared.clearCache(for: provider)
            apiKeyInput = ""
            saveError = nil
            keyWarning = nil
            discoveryError = nil
            discoveredModels = []
            hasKey = false
        } catch {
            saveError = error.localizedDescription
        }
    }

    @MainActor
    private func loadModels(for requestedProvider: AIProvider) async {
        guard requestedProvider != .appleIntelligence else { return }
        guard keySyncService.hasAPIKey(for: requestedProvider) else {
            discoveredModels = []
            discoveryError = nil
            isLoadingModels = false
            return
        }

        isLoadingModels = true
        discoveryError = nil
        defer {
            if provider == requestedProvider {
                isLoadingModels = false
            }
        }

        do {
            let models = try await ModelDiscoveryService.shared.fetchModels(for: requestedProvider)
            guard provider == requestedProvider else { return }
            discoveredModels = models
            if models.isEmpty {
                discoveryError = "No compatible vision models were returned. Enter a model ID manually."
            }
        } catch {
            guard provider == requestedProvider else { return }
            discoveredModels = []
            discoveryError = "Couldn’t load models. You can enter a model ID manually."
        }
    }

    private func validateKeyPrefix(_ key: String, provider: AIProvider) -> String? {
        switch provider {
        case .openai where !key.hasPrefix("sk-"):
            "OpenAI keys typically start with “sk-”."
        case .anthropic where !key.hasPrefix("sk-ant-"):
            "Anthropic keys typically start with “sk-ant-”."
        case .gemini where !key.hasPrefix("AIza"):
            "Gemini keys typically start with “AIza”."
        case .openrouter where !key.hasPrefix("sk-or-"):
            "OpenRouter keys typically start with “sk-or-”."
        case .ollama:
            nil
        case .appleIntelligence:
            nil
        default:
            nil
        }
    }

    private func refreshAppleIntelligenceAvailability() {
        appleIntelligenceAvailability = AIAnalysisService.shared.appleIntelligenceAvailability
    }
}

#Preview {
    AISettingsView()
        .environment(AppState())
        .environmentObject(FileSystemManager())
        .environmentObject(KeySyncService.shared)
}
