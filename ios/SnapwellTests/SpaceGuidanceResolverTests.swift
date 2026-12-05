import Testing
import Foundation
@testable import Snapwell

@Suite("Space Guidance Resolver", .tags(.model))
struct SpaceGuidanceResolverTests {

    @Test("Combines enabled space prompts in deterministic order")
    func combinesCustomPromptsInSpaceOrder() {
        let later = Space(id: "later", name: "Later", order: 2)
        later.customPrompt = "Later prompt"
        later.useCustomPrompt = true

        let earlier = Space(id: "earlier", name: "Earlier", order: 0)
        earlier.customPrompt = "Earlier prompt"
        earlier.useCustomPrompt = true

        let disabled = Space(id: "disabled", name: "Disabled", order: 1)
        disabled.customPrompt = "Disabled prompt"
        disabled.useCustomPrompt = false

        let result = SpaceGuidanceResolver.resolve(for: [later, disabled, earlier])

        #expect(result.guidance == "Earlier prompt\n\nLater prompt")
        #expect(result.spaceContext == #"This image belongs to collections called "Earlier", "Disabled", "Later". Use these as context to inform your analysis."#)
    }

    @Test("Falls back to all-space guidance only when no enabled space prompt exists")
    func fallsBackToAllSpaceGuidanceOnlyWithoutSpacePrompts() throws {
        let suiteName = "SpaceGuidanceResolverTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("Fallback guidance", forKey: "allSpacePrompt")
        defaults.set(true, forKey: "useAllSpacePrompt")

        let plainSpace = Space(id: "plain", name: "Plain", order: 0)
        let fallbackResult = SpaceGuidanceResolver.resolve(for: [plainSpace], defaults: defaults)
        #expect(fallbackResult.guidance == "Fallback guidance")

        let promptedSpace = Space(id: "prompted", name: "Prompted", order: 0)
        promptedSpace.customPrompt = "Space-specific guidance"
        promptedSpace.useCustomPrompt = true

        let promptResult = SpaceGuidanceResolver.resolve(for: [promptedSpace], defaults: defaults)
        #expect(promptResult.guidance == "Space-specific guidance")
    }
}
