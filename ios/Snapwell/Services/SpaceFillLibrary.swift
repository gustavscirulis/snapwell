import Foundation
import SwiftData

extension SidecarWriteService {
    static func spaceFillFiles(rootURL: URL, isUsingiCloud: Bool) -> SpaceFillFiles {
        SpaceFillFiles(root: rootURL, isUsingiCloud: isUsingiCloud)
    }
}

extension SpaceFiller {
    static let shared = SpaceFiller(store: SpaceFillStore(library: {
        guard let fileSystem = FileSystemManager.shared, let rootURL = fileSystem.rootURL else { return nil }
        return SidecarWriteService.spaceFillFiles(rootURL: rootURL, isUsingiCloud: fileSystem.isUsingiCloud)
    }))
}

extension SpaceFiller.Library {
    @MainActor
    static func current(context: ModelContext, keySyncService: KeySyncService) -> Self {
        Self(
            context: context,
            provider: { selectedProvider(keySyncService) },
            providerAdvice: {
                keySyncService.activeProvider == AIProvider.appleIntelligence.rawValue
                    ? AIAnalysisService.shared.appleIntelligenceAvailability.statusMessage
                    : "Set up AI in Settings to use this."
            },
            saveMembership: { item, previous in
                guard let rootURL = FileSystemManager.shared?.rootURL else { return }
                SidecarWriteService.writeSpaceMembership(for: item, previous: previous, rootURL: rootURL)
            }
        )
    }

    @MainActor
    private static func selectedProvider(_ settings: KeySyncService) -> SpaceMatchProvider? {
        guard let provider = settings.activeProvider.flatMap(AIProvider.init(rawValue:)),
              provider.canAnalyzeOnCurrentPlatform else { return nil }
        if provider == .appleIntelligence {
            guard AIAnalysisService.shared.appleIntelligenceAvailability == .ready else { return nil }
            return SpaceMatchProvider(provider: provider, storedModel: provider.defaultModel, apiKey: "")
        }
        guard settings.isUnlocked, let apiKey = settings.activeAPIKey() else { return nil }
        return SpaceMatchProvider(
            provider: provider,
            storedModel: settings.activeModel ?? ModelDiscoveryService.autoModelValue,
            apiKey: apiKey
        )
    }
}
