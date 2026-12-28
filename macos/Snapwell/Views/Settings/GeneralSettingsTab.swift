import SwiftUI

struct GeneralSettingsTab: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(GridColumnPreferences.self) private var gridColumns
    @Environment(LibraryShufflePreferences.self) private var libraryShuffle
    @AppStorage(AppearanceMode.storageKey) private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("aiProvider") private var selectedProvider: String = AIProvider.openai.rawValue
    @AppStorage("openaiModel") private var openaiModel: String = ModelDiscoveryService.autoModelValue
    @AppStorage("anthropicModel") private var anthropicModel: String = ModelDiscoveryService.autoModelValue
    @AppStorage("geminiModel") private var geminiModel: String = ModelDiscoveryService.autoModelValue
    @AppStorage("openrouterModel") private var openrouterModel: String = ModelDiscoveryService.autoModelValue
    @AppStorage("ollamaModel") private var ollamaModel: String = ModelDiscoveryService.autoModelValue
    @AppStorage("videoAudioEnabled") private var videoAudioEnabled: Bool = false

    @State private var apiKeyInput: String = ""
    @State private var hasKey: Bool = false
    @State private var saveError: String?
    @State private var keyWarning: String?
    @State private var discoveryError: String?
    @State private var discoveredModels: [DiscoveredModel] = []
    @State private var isLoadingModels = false
    @State private var appleIntelligenceAvailability: AppleIntelligenceAvailability = .unknown

    private var provider: AIProvider {
        AIProvider(rawValue: selectedProvider) ?? .openai
    }

    private var appearanceSelection: Binding<String> {
        Binding(
            get: { (AppearanceMode(rawValue: appearanceMode) ?? .system).rawValue },
            set: { appearanceMode = $0 }
        )
    }

    private var keyPlaceholder: String {
        switch provider {
        case .openai: return "sk-..."
        case .anthropic: return "sk-ant-..."
        case .gemini: return "AIza..."
        case .openrouter: return "sk-or-..."
        case .ollama: return ""
        case .appleIntelligence: return ""
        }
    }

    private var providerOptions: [AIProvider] {
        ([.appleIntelligence] + AIProvider.allCases.filter { $0 != .appleIntelligence })
            .filter { $0.canAnalyzeOnCurrentPlatform || $0 == provider }
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Mode", selection: appearanceSelection) {
                    ForEach(AppearanceMode.allCases, id: \.rawValue) { mode in
                        Text(mode.label)
                            .accessibilityIdentifier("appearance-mode-\(mode.rawValue)")
                            .tag(mode.rawValue)
                    }
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("appearance-mode-picker")

                GridColumnChooser(preferences: gridColumns)
                LibraryShuffleToggle(preferences: libraryShuffle)
            }

            Section("AI Analysis") {
                Picker("Provider", selection: $selectedProvider) {
                    ForEach(providerOptions, id: \.rawValue) { p in
                        Text(p.displayName).tag(p.rawValue)
                    }
                }

                if provider == .ollama {
                    ollamaSettings
                } else if provider == .appleIntelligence {
                    appleIntelligenceSettings
                } else {
                    if hasKey {
                        LabeledContent("API Key") {
                            Button("Remove", role: .destructive) {
                                try? KeychainService.delete(service: provider.keychainService)
                                hasKey = false
                                apiKeyInput = ""
                                keyWarning = nil
                                discoveredModels = []
                                KeySyncService.syncToiCloud()
                            }
                        }
                    } else {
                        HStack {
                            SecureField("API Key", text: $apiKeyInput, prompt: Text(keyPlaceholder))
                                .textFieldStyle(.roundedBorder)
                            Button("Save") {
                                saveApiKey()
                            }
                            .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        Text("Snapwell sends media directly to your chosen AI provider. Your API key is stored securely in Keychain.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let keyWarning {
                        Text(keyWarning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    if let saveError {
                        Text(saveError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if hasKey {
                        modelPicker
                    }
                }
            }

            Section("Video") {
                VideoScreensSetting()
                Toggle("Play video with sound", isOn: $videoAudioEnabled)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            refreshAppleIntelligenceAvailability()
            checkForKey()
            Task { await loadModels() }
        }
        .onChange(of: selectedProvider) {
            checkForKey()
            // A key typed for one provider must not be saved for another.
            apiKeyInput = ""
            keyWarning = nil
            saveError = nil
            discoveredModels = []
            discoveryError = nil
            refreshAppleIntelligenceAvailability()
            Task { await loadModels() }
            configurationChanged()
        }
        .onChange(of: openaiModel) { configurationChanged() }
        .onChange(of: anthropicModel) { configurationChanged() }
        .onChange(of: geminiModel) { configurationChanged() }
        .onChange(of: openrouterModel) { configurationChanged() }
        .onChange(of: ollamaModel) { configurationChanged() }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                refreshAppleIntelligenceAvailability()
            }
        }
    }

    // MARK: - Apple Intelligence

    @ViewBuilder
    private var appleIntelligenceSettings: some View {
        LabeledContent("Status") {
            Label(
                appleIntelligenceAvailability.statusTitle,
                systemImage: appleIntelligenceAvailability == .ready
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(appleIntelligenceAvailability == .ready ? .green : .orange)
        }

        if appleIntelligenceAvailability != .ready {
            Text(appleIntelligenceAvailability.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Ollama

    @ViewBuilder
    private var ollamaSettings: some View {
        if isLoadingModels {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Checking Ollama…")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else if let discoveryError {
            Label(discoveryError, systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)

            HStack {
                Link("Get Ollama", destination: URL(string: "https://ollama.com/download")!)
                Button("Check Again") {
                    ModelDiscoveryService.shared.clearCache(for: .ollama)
                    Task { await loadModels() }
                }
            }
        } else if discoveredModels.isEmpty {
            Label("No installed vision models found.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)

            Text("Run `ollama pull gemma3:4b` in Terminal, then check again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Button("Check Again") {
                ModelDiscoveryService.shared.clearCache(for: .ollama)
                Task { await loadModels() }
            }
        } else {
            Label("Connected to Ollama", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            modelPicker
        }

        Text("Ollama runs models locally on this Mac. Items saved on iPhone or iPad are analyzed after they sync here.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: - Model Picker

    @ViewBuilder
    private var modelPicker: some View {
        let binding = modelBinding(for: provider)

        if isLoadingModels {
            HStack {
                ProgressView()
                    .controlSize(.small)
                Text("Loading models…")
                    .foregroundStyle(.secondary)
            }
        } else if !discoveredModels.isEmpty {
            Picker("Model", selection: binding) {
                let recommended = ModelDiscoveryService.shared.preferredModel(from: discoveredModels, for: provider)
                    ?? discoveredModels.first { provider != .openrouter || $0.supportsStructuredOutputs }
                Text("Recommended (\(recommended?.displayName ?? provider.defaultModel))")
                    .tag(ModelDiscoveryService.autoModelValue)
                Divider()
                let current = binding.wrappedValue
                if current != ModelDiscoveryService.autoModelValue,
                   !discoveredModels.contains(where: { $0.id == current }) {
                    Text("\(current) (Unavailable)").tag(current)
                }
                ForEach(discoveredModels) { model in
                    Text(modelPickerLabel(for: model))
                        .tag(model.id)
                        .disabled(provider == .openrouter && !model.supportsStructuredOutputs)
                }
            }

            if hasIncompatibleOpenRouterSelection(binding.wrappedValue) {
                Text("This model can’t return the structured analysis Snapwell requires. Choose a compatible OpenRouter model.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else if provider != .ollama {
            TextField("Model ID", text: binding)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Helpers

    private func modelBinding(for provider: AIProvider) -> Binding<String> {
        switch provider {
        case .openai: return $openaiModel
        case .anthropic: return $anthropicModel
        case .gemini: return $geminiModel
        case .openrouter: return $openrouterModel
        case .ollama: return $ollamaModel
        case .appleIntelligence: return .constant(AIProvider.appleIntelligence.defaultModel)
        }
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

    private func saveApiKey() {
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider.requiresAPIKey, !key.isEmpty else { return }
        keyWarning = validateKeyPrefix(key, provider: provider)
        do {
            try KeychainService.set(key: key, forService: provider.keychainService)
            hasKey = true
            apiKeyInput = ""
            saveError = nil
            ModelDiscoveryService.shared.clearCache(for: provider)
            Task { await loadModels() }
            NotificationCenter.default.post(name: .apiKeySaved, object: nil)
            KeySyncService.syncToiCloud()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func loadModels() async {
        let requestedProvider = provider
        guard requestedProvider != .appleIntelligence else { return }
        guard requestedProvider == .ollama || hasKey else { return }
        isLoadingModels = true
        discoveryError = nil
        defer {
            if provider == requestedProvider { isLoadingModels = false }
        }

        do {
            let models = try await ModelDiscoveryService.shared.fetchModels(for: requestedProvider)
            guard provider == requestedProvider else { return }
            discoveredModels = models
        } catch {
            guard provider == requestedProvider else { return }
            discoveredModels = []
            if requestedProvider == .ollama, let ollamaError = error as? OllamaError {
                discoveryError = ollamaError == .notRunning
                    ? "Ollama isn’t running. Open Ollama, then check again."
                    : ollamaError.localizedDescription
            } else {
                discoveryError = "Couldn’t load models. You can enter a model ID manually."
            }
        }
    }

    private func checkForKey() {
        hasKey = provider.requiresAPIKey && KeychainService.exists(service: provider.keychainService)
    }

    private func validateKeyPrefix(_ key: String, provider: AIProvider) -> String? {
        switch provider {
        case .openai where !key.hasPrefix("sk-"):
            return "OpenAI keys typically start with \"sk-\""
        case .anthropic where !key.hasPrefix("sk-ant-"):
            return "Anthropic keys typically start with \"sk-ant-\""
        case .gemini where !key.hasPrefix("AIza"):
            return "Gemini keys typically start with \"AIza\""
        case .openrouter where !key.hasPrefix("sk-or-"):
            return "OpenRouter keys typically start with \"sk-or-\""
        case .ollama:
            return nil
        case .appleIntelligence:
            return nil
        default:
            return nil
        }
    }

    private func configurationChanged() {
        KeySyncService.syncToiCloud()
        NotificationCenter.default.post(name: .apiKeySaved, object: nil)
    }

    private func refreshAppleIntelligenceAvailability() {
        appleIntelligenceAvailability = AIAnalysisService.shared.appleIntelligenceAvailability
    }
}
