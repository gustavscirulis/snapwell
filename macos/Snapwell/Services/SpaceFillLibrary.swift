import Foundation
import SwiftData

extension MetadataSidecarService {
    @MainActor var spaceFillFiles: SpaceFillFiles {
        SpaceFillFiles(root: storage.baseURL, isUsingiCloud: storage.isUsingiCloud)
    }
}

extension SpaceFiller {
    static let shared = SpaceFiller(
        store: SpaceFillStore(library: { MetadataSidecarService.shared.spaceFillFiles })
    )
}

extension SpaceFiller.Library {
    static func current(context: ModelContext) -> Self {
        Self(
            context: context,
            provider: { matchProvider() },
            providerAdvice: { providerAdvice() },
            saveMembership: { MetadataSidecarService.shared.writeSpaceMembership(for: $0, previous: $1) }
        )
    }

    private static var selectedProvider: AIProvider {
        UserDefaults.standard.string(forKey: "aiProvider").flatMap(AIProvider.init(rawValue:)) ?? .openai
    }

    @MainActor
    private static func providerAdvice() -> String {
        selectedProvider == .appleIntelligence
            ? AIAnalysisService.shared.appleIntelligenceAvailability.statusMessage
            : "Set up AI in Settings to use this."
    }

    @MainActor
    private static func matchProvider() -> SpaceMatchProvider? {
        let provider = selectedProvider
        if provider == .appleIntelligence {
            guard AIAnalysisService.shared.appleIntelligenceAvailability == .ready else { return nil }
            return SpaceMatchProvider(provider: provider, storedModel: provider.defaultModel, apiKey: "")
        }
        var apiKey = ""
        if provider.requiresAPIKey {
            guard let key = try? KeychainService.get(service: provider.keychainService) else { return nil }
            apiKey = key
        }
        return SpaceMatchProvider(
            provider: provider,
            storedModel: UserDefaults.standard.string(forKey: "\(provider.rawValue)Model")
                ?? ModelDiscoveryService.autoModelValue,
            apiKey: apiKey
        )
    }
}
