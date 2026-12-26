import AppKit
import CoreGraphics
import Foundation
#if SNAPWELL_FOUNDATION_MODELS_VISION
import FoundationModels
#endif

enum AppleIntelligenceAvailability: Equatable, Sendable {
    case ready
    case unsupportedOS
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case visionUnavailable
    case unknown

    var isReady: Bool { self == .ready }

    var isEligibleForDefault: Bool {
        switch self {
        case .ready, .appleIntelligenceNotEnabled, .modelNotReady:
            return true
        case .unsupportedOS, .deviceNotEligible, .visionUnavailable, .unknown:
            return false
        }
    }

    var statusTitle: String {
        switch self {
        case .ready: return "Ready"
        case .unsupportedOS: return "Requires macOS 27"
        case .deviceNotEligible: return "This Mac isn’t eligible"
        case .appleIntelligenceNotEnabled: return "Apple Intelligence is off"
        case .modelNotReady: return "Model not ready"
        case .visionUnavailable: return "Image understanding unavailable"
        case .unknown: return "Temporarily unavailable"
        }
    }

    var statusMessage: String {
        switch self {
        case .ready:
            return "Images and sampled video frames are analyzed privately on this Mac."
        case .unsupportedOS:
            return "Update to macOS 27 or later, or choose another provider."
        case .deviceNotEligible:
            return "Choose another provider to analyze media on this Mac."
        case .appleIntelligenceNotEnabled:
            return "Turn on Apple Intelligence in System Settings. Snapwell will start automatically when it becomes available."
        case .modelNotReady:
            return "Apple Intelligence may still be downloading. Snapwell will retry when the app becomes active."
        case .visionUnavailable:
            return "The installed system model can’t analyze images. Update macOS or choose another provider."
        case .unknown:
            return "Snapwell will retry when the app becomes active. You can also choose another provider."
        }
    }
}

struct AppleIntelligencePattern: Equatable, Sendable {
    let name: String
    let confidence: Double
}

struct AppleIntelligenceOutput: Equatable, Sendable {
    let imageContext: String
    let imageSummary: String
    let patterns: [AppleIntelligencePattern]
}

protocol AppleIntelligenceAnalyzing: Sendable {
    var availability: AppleIntelligenceAvailability { get }
    func analyze(image: CGImage, instructions: String) async throws -> AppleIntelligenceOutput
}

struct SystemAppleIntelligenceAnalyzer: AppleIntelligenceAnalyzing {
    static let shared = SystemAppleIntelligenceAnalyzer()

    var availability: AppleIntelligenceAvailability {
        #if SNAPWELL_FOUNDATION_MODELS_VISION
        if #available(macOS 27.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                return model.capabilities.contains(.vision) ? .ready : .visionUnavailable
            case .unavailable(.deviceNotEligible):
                return .deviceNotEligible
            case .unavailable(.appleIntelligenceNotEnabled):
                return .appleIntelligenceNotEnabled
            case .unavailable(.modelNotReady):
                return .modelNotReady
            case .unavailable:
                return .unknown
            }
        }
        #endif
        return .unsupportedOS
    }

    func analyze(image: CGImage, instructions: String) async throws -> AppleIntelligenceOutput {
        #if SNAPWELL_FOUNDATION_MODELS_VISION
        if #available(macOS 27.0, *) {
            guard availability == .ready else {
                throw AIAnalysisService.AnalysisError.appleIntelligenceUnavailable(availability)
            }

            let model = SystemLanguageModel.default
            let session = LanguageModelSession(
                model: model,
                instructions: Instructions(instructions)
            )
            do {
                let response = try await session.respond(
                    generating: AppleIntelligenceGeneratedAnalysis.self,
                    options: GenerationOptions(samplingMode: .greedy)
                ) {
                    "Analyze this image according to the instructions."
                    Attachment(image)
                }
                return AppleIntelligenceOutput(
                    imageContext: response.content.imageContext,
                    imageSummary: response.content.imageSummary,
                    patterns: response.content.patterns.map {
                        AppleIntelligencePattern(name: $0.name, confidence: $0.confidence)
                    }
                )
            } catch {
                let currentAvailability = availability
                if currentAvailability != .ready {
                    throw AIAnalysisService.AnalysisError.appleIntelligenceUnavailable(currentAvailability)
                }
                throw error
            }
        }
        #endif
        throw AIAnalysisService.AnalysisError.appleIntelligenceUnavailable(.unsupportedOS)
    }
}

#if SNAPWELL_FOUNDATION_MODELS_VISION
@available(macOS 27.0, *)
@Generable
private struct AppleIntelligenceGeneratedPattern {
    @Guide(description: "A distinctive, searchable pattern name in one or two title-cased words")
    var name: String

    @Guide(description: "Confidence that the pattern is visibly present", .range(0.0...1.0))
    var confidence: Double
}

@available(macOS 27.0, *)
@Generable
private struct AppleIntelligenceGeneratedAnalysis {
    @Guide(description: "A detailed searchable description of the entire visible image")
    var imageContext: String

    @Guide(description: "A one or two word summary")
    var imageSummary: String

    @Guide(description: "Up to six distinctive visible patterns ordered by confidence", .maximumCount(6))
    var patterns: [AppleIntelligenceGeneratedPattern]
}
#endif

enum AIProvider: String, CaseIterable, Codable, Sendable {
    case openai
    case anthropic
    case gemini
    case openrouter
    case ollama
    case appleIntelligence = "apple_intelligence"

    var displayName: String {
        switch self {
        case .openai: return "OpenAI"
        case .anthropic: return "Anthropic Claude"
        case .gemini: return "Google Gemini"
        case .openrouter: return "OpenRouter"
        case .ollama: return "Ollama"
        case .appleIntelligence: return "Apple Intelligence"
        }
    }

    var keychainService: String { rawValue }

    var requiresAPIKey: Bool { self != .ollama && self != .appleIntelligence }

    var canAnalyzeOnCurrentPlatform: Bool {
        guard self == .appleIntelligence else { return true }
        if #available(macOS 27.0, *) { return true }
        return false
    }

    var isLocalProvider: Bool { !requiresAPIKey }

    static var credentialProviders: [AIProvider] {
        allCases.filter(\.requiresAPIKey)
    }

    static var hasAnyAPIKey: Bool {
        credentialProviders.contains { KeychainService.exists(service: $0.keychainService) }
    }

    static var hasAnyAIConfiguration: Bool {
        let selected = UserDefaults.standard.string(forKey: "aiProvider")
            .flatMap(AIProvider.init(rawValue:)) ?? .openai
        return selected.isLocalProvider || hasAnyAPIKey
    }

    var defaultModel: String {
        switch self {
        case .openai: return "gpt-5.6-luna"
        case .anthropic: return "claude-sonnet-5"
        case .gemini: return "gemini-3.5-flash"
        case .openrouter: return "google/gemini-3.5-flash"
        case .ollama: return "gemma3:4b"
        case .appleIntelligence: return "system"
        }
    }

    static func preferredInitialProvider(
        appleIntelligenceAvailability: AppleIntelligenceAvailability
    ) -> AIProvider {
        appleIntelligenceAvailability.isEligibleForDefault ? .appleIntelligence : .openai
    }

    @discardableResult
    static func initializeDefaultIfNeeded(
        defaults: UserDefaults = .standard,
        appleIntelligenceAvailability: AppleIntelligenceAvailability = SystemAppleIntelligenceAnalyzer.shared.availability
    ) -> AIProvider {
        let initializationKey = "aiProviderDefaultInitialization_v1"
        if let rawValue = defaults.string(forKey: "aiProvider"),
           let existing = AIProvider(rawValue: rawValue) {
            defaults.set(true, forKey: initializationKey)
            return existing
        }

        let selected = preferredInitialProvider(
            appleIntelligenceAvailability: appleIntelligenceAvailability
        )
        defaults.set(selected.rawValue, forKey: "aiProvider")
        defaults.set(selected.defaultModel, forKey: "\(selected.rawValue)Model")
        defaults.set(true, forKey: initializationKey)
        return selected
    }
}

// Import the PatternTag and AnalysisResult types from Models
// (They should already be available since they're in the same module)

final class AIAnalysisService: Sendable {
    static let shared = AIAnalysisService()

    private let ollamaClient: OllamaClient
    private let appleIntelligenceAnalyzer: any AppleIntelligenceAnalyzing

    private let session: URLSession
    private let retryDelay: @Sendable (Int) async throws -> Void

    init(ollamaClient: OllamaClient = .shared,
         appleIntelligenceAnalyzer: any AppleIntelligenceAnalyzing = SystemAppleIntelligenceAnalyzer.shared,
         session: URLSession = .shared,
         retryDelay: @escaping @Sendable (Int) async throws -> Void = { attempt in
             try await Task.sleep(for: .seconds(Double(attempt) * 2.0))
         }) {
        self.ollamaClient = ollamaClient
        self.appleIntelligenceAnalyzer = appleIntelligenceAnalyzer
        self.session = session
        self.retryDelay = retryDelay
    }

    private let systemPrompt = """
    You are an expert image analyst.

    <output_format>
    Return a JSON object with this structure:
    {
      "imageContext": "Detailed description of the image",
      "imageSummary": "1-2 word summary",
      "patterns": [
        {"name": "Element Name", "confidence": 0.95}
      ]
    }
    </output_format>

    <rules>
    - imageSummary: 1-2 words only
    - imageContext: detailed description of the entire image, its purpose and characteristics
    - Pattern names: 1-2 words, title case, not duplicating imageSummary
    - Up to 6 unique patterns, ordered by confidence (0.8–1.0)
    - Respond with valid JSON only — no markdown, code blocks, or explanations
    </rules>
    """

    static let defaultGuidance = """
    For UI screenshots, app interfaces, and websites:

    Name components with the term a designer would use in a spec — the \
    conventional name for that thing, whatever it is. Match the level of \
    specificity in "kebab menu" and "segmented control" rather than "menu" and \
    "buttons," but never force an observed element into a familiar label: if it \
    has a well-known name, use it; if it doesn't, name it in the most conventional \
    terms available. Novel and domain-specific components matter most, since \
    they're the hardest to find later.

    imageContext: open with what the product is and what this screen does, then \
    walk the layout region by region and name every distinct component visible, \
    including small ones. Close with visual style, colour treatment, typography, \
    and component states such as loading, empty, selected, disabled, or in \
    progress. This text is searched, so name things explicitly rather than \
    describing them loosely.

    patterns: pick the six most distinctive and searchable. Prefer layout \
    structures, screen archetypes, and unusual components over elements present in \
    nearly every interface — a tag that narrows a search beats one that doesn't.

    For general scenes: apply the same approach. imageContext names subjects, \
    objects, materials, colours, setting, lighting, and composition in detail; \
    patterns capture the six most distinctive of those.

    Use specific, concrete language. Describe only what is visible — never infer \
    off-screen content or product identity.
    """

    private let maxRetries = 2

    var appleIntelligenceAvailability: AppleIntelligenceAvailability {
        appleIntelligenceAnalyzer.availability
    }

    func analyze(image: NSImage, provider: AIProvider, model: String, guidance: String? = nil, spaceContext: String? = nil) async throws -> AnalysisResult {
        #if SNAPWELL_AUTOMATION
        if AutomationEnvironment.usesFixtureProviders { return AutomationFixtures.analysis(provider: provider.rawValue, model: model) }
        #endif
        let prompt = buildPrompt(guidance: guidance, spaceContext: spaceContext)

        if provider == .appleIntelligence {
            guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw AnalysisError.imageConversionFailed
            }
            let output = try await appleIntelligenceAnalyzer.analyze(
                image: cgImage,
                instructions: prompt
            )
            return makeAnalysisResult(
                output,
                provider: provider.rawValue,
                model: provider.defaultModel
            )
        }

        let apiKey = try await authorize(provider: provider, model: model)
        guard let base64 = imageToBase64(image) else {
            throw AnalysisError.imageConversionFailed
        }

        return try await analyzeEncodedImage(
            base64Image: base64, provider: provider, model: model, apiKey: apiKey, prompt: prompt
        )
    }

    /// The key for a request, after checking that the model can answer in the required format.
    func authorize(provider: AIProvider, model: String, apiKey: String = "") async throws -> String {
        var apiKey = apiKey
        if provider.requiresAPIKey {
            guard let storedKey = try KeychainService.get(service: provider.keychainService) else {
                throw AnalysisError.noAPIKey
            }
            apiKey = storedKey
        }
        if provider == .openrouter,
           await ModelDiscoveryService.shared.structuredOutputSupport(for: model, provider: provider) == false {
            throw AnalysisError.unsupportedStructuredOutputs(model: model)
        }
        return apiKey
    }

    func analyzeWithAppleIntelligence(_ image: CGImage, instructions: String) async throws -> AnalysisResult {
        makeAnalysisResult(try await appleIntelligenceAnalyzer.analyze(image: image, instructions: instructions))
    }

    /// Provider transport boundary, shared by image preparation and deterministic HTTP tests.
    func analyzeEncodedImage(base64Image: String, provider: AIProvider, model: String,
                             apiKey: String, prompt: String) async throws -> AnalysisResult {
        try await send(AnalysisRequest(prompt: prompt, images: [base64Image]),
                       provider: provider, model: model, apiKey: apiKey) {
            try parseResponse($0, provider: provider.rawValue, model: model)
        }
    }

    /// Sends one request, with any number of images, and retries it like every other analysis.
    func send<T>(_ analysis: AnalysisRequest, provider: AIProvider, model: String, apiKey: String,
                 parse: (String) throws -> T) async throws -> T {
        try await retryAnalysis { formatRetry in
            var analysis = analysis
            // The answer may have been cut off.
            if formatRetry, let tokens = analysis.outputTokens { analysis.outputTokens = tokens * 2 }
            if provider == .ollama {
                return try parse(try await ollamaClient.analyze(model: model, request: analysis))
            }
            let request = buildProviderRequest(provider: provider, apiKey: apiKey, model: model, analysis: analysis)
            return try parse(try await sendProviderRequest(request, formatRetry: formatRetry))
        }
    }

    /// Retries transient transport failures with backoff and malformed model output once.
    /// The budgets are independent so a format retry does not consume a network retry.
    func performWithAnalysisRetries<T>(
        operation: () async throws -> T
    ) async throws -> T {
        try await retryAnalysis { _ in try await operation() }
    }

    private func retryAnalysis<T>(operation: (Bool) async throws -> T) async throws -> T {
        var transientRetryCount = 0
        var formatRetryCount = 0

        while true {
            do {
                try Task.checkCancellation()
                return try await operation(formatRetryCount > 0)
            } catch {
                try Task.checkCancellation()
                if let analysisError = error as? AnalysisError, formatRetryCount == 0 {
                    switch analysisError {
                    case .invalidAnalysisFormat, .openRouterOutputLimit:
                        formatRetryCount += 1
                        continue
                    default:
                        break
                    }
                }

                guard isRetryable(error), transientRetryCount < maxRetries else {
                    throw error
                }
                transientRetryCount += 1
                try await retryDelay(transientRetryCount)
                print("[Analysis] Retry attempt \(transientRetryCount)")
            }
        }
    }

    func isRetryable(_ error: Error) -> Bool {
        // NSURLError connection lost, timed out, network connection lost
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return [-1001, -1005, -1009].contains(nsError.code)
        }
        // 502/503/429 from API
        if case AnalysisError.apiError(let code, _, _) = error {
            return [429, 502, 503].contains(code)
        }
        return false
    }

    /// Merge analysis results from multiple video frames. Averages confidence per pattern,
    /// filters below 0.7, caps at 10, sorts descending.
    static func mergeFrameResults(
        allPatterns: [String: [Double]],
        contexts: [String],
        summaries: [String],
        provider: String,
        model: String
    ) -> AnalysisResult {
        let mergedPatterns = allPatterns.map { name, confidences in
            PatternTag(name: name, confidence: confidences.reduce(0, +) / Double(confidences.count))
        }
        .filter { $0.confidence >= 0.7 }
        .sorted { $0.confidence > $1.confidence }
        .prefix(10)

        return AnalysisResult(
            imageContext: contexts.joined(separator: "\n\n"),
            imageSummary: summaries.first ?? "Video",
            patterns: Array(mergedPatterns),
            provider: provider,
            model: model
        )
    }

    // MARK: - Provider Request Infrastructure

    private struct ProviderRequest {
        let url: URL
        let headers: [String: String]
        let body: [String: Any]
        let provider: AIProvider
        let extractText: ([String: Any]) throws -> String
    }

    private func buildProviderRequest(
        provider: AIProvider, apiKey: String, model: String,
        analysis: AnalysisRequest
    ) -> ProviderRequest {
        switch provider {
        case .openai:
            return ProviderRequest(
                url: URL(string: "https://api.openai.com/v1/chat/completions")!,
                headers: ["Authorization": "Bearer \(apiKey)"],
                body: [
                    "model": model,
                    "messages": [
                        ["role": "system", "content": analysis.prompt],
                        ["role": "user", "content": analysis.openAIContent]
                    ],
                    "max_completion_tokens": analysis.outputTokens ?? 800
                ],
                provider: provider,
                extractText: Self.extractOpenAIText
            )
        case .anthropic:
            return ProviderRequest(
                url: URL(string: "https://api.anthropic.com/v1/messages")!,
                headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"],
                body: [
                    "model": model,
                    // Recent Claude models think by default and count thinking against
                    // max_tokens, so this must stay well above the 1024 thinking floor.
                    "max_tokens": max(2000, analysis.outputTokens ?? 0),
                    "system": analysis.prompt,
                    "messages": [
                        ["role": "user", "content": analysis.anthropicContent]
                    ]
                ],
                provider: provider,
                extractText: Self.extractAnthropicText
            )
        case .gemini:
            return ProviderRequest(
                url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!,
                headers: ["x-goog-api-key": apiKey],
                body: [
                    "contents": [
                        ["parts": analysis.geminiParts]
                    ],
                    "systemInstruction": ["parts": [["text": analysis.prompt]]],
                    "generationConfig": ["maxOutputTokens": analysis.outputTokens ?? 800]
                ],
                provider: provider,
                extractText: { json in
                    let candidates = json["candidates"] as? [[String: Any]]
                    let content = candidates?.first?["content"] as? [String: Any]
                    let parts = content?["parts"] as? [[String: Any]]
                    guard let text = parts?.first?["text"] as? String else {
                        throw AnalysisError.invalidResponse
                    }
                    return text
                }
            )
        case .openrouter:
            return ProviderRequest(
                url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!,
                headers: [
                    "Authorization": "Bearer \(apiKey)",
                    "HTTP-Referer": "https://snapwell.co",
                    "X-Title": "Snapwell"
                ],
                body: Self.openRouterRequestBody(model: model, analysis: analysis),
                provider: provider,
                extractText: Self.extractOpenAIText
            )
        case .ollama:
            preconditionFailure("Ollama requests use OllamaClient")
        case .appleIntelligence:
            preconditionFailure("Apple Intelligence requests use the on-device analyzer")
        }
    }

    func makeAnalysisResult(
        _ output: AppleIntelligenceOutput,
        provider: String = AIProvider.appleIntelligence.rawValue,
        model: String = AIProvider.appleIntelligence.defaultModel
    ) -> AnalysisResult {
        let patterns = output.patterns
            .filter { $0.confidence >= 0.7 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(6)
            .map { PatternTag(name: $0.name, confidence: $0.confidence) }

        return AnalysisResult(
            imageContext: output.imageContext,
            imageSummary: output.imageSummary,
            patterns: Array(patterns),
            provider: provider,
            model: model
        )
    }

    static var analysisJSONSchema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "imageContext": ["type": "string"],
                "imageSummary": ["type": "string"],
                "patterns": [
                    "type": "array",
                    "maxItems": 6,
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "name": ["type": "string"],
                            "confidence": [
                                "type": "number",
                                "minimum": 0,
                                "maximum": 1
                            ]
                        ],
                        "required": ["name", "confidence"]
                    ]
                ]
            ],
            "required": ["imageContext", "imageSummary", "patterns"]
        ]
    }

    static func openRouterRequestBody(
        model: String,
        base64Image: String,
        prompt: String,
        userText: String = "Analyze this image."
    ) -> [String: Any] {
        openRouterRequestBody(model: model, analysis: AnalysisRequest(prompt: prompt, images: [base64Image], userText: userText))
    }

    private static func openRouterRequestBody(model: String, analysis: AnalysisRequest) -> [String: Any] {
        [
            "model": model,
            "messages": [
                ["role": "system", "content": analysis.prompt],
                ["role": "user", "content": analysis.openAIContent]
            ],
            "max_tokens": analysis.outputTokens ?? 1200,
            "response_format": [
                "type": "json_schema",
                "json_schema": [
                    "name": "snapwell_image_analysis",
                    "strict": true,
                    "schema": analysis.schema ?? analysisJSONSchema
                ]
            ],
            "provider": ["require_parameters": true]
        ]
    }

    /// Shared text extractor for OpenAI-compatible response formats (OpenAI, OpenRouter)
    private static func extractOpenAIText(_ json: [String: Any]) throws -> String {
        let choices = json["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let content = message?["content"] as? String else {
            throw AnalysisError.invalidResponse
        }
        return content
    }

    /// Pulls the human-readable reason out of a provider error body. The result is persisted
    /// to MediaItem.analysisError and written to sidecar JSON, so it is length-capped.
    static func providerErrorMessage(from body: String) -> String? {
        var extracted: String?

        if let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = json["error"] as? [String: Any], let msg = error["message"] as? String {
                extracted = msg
            } else if let msg = json["message"] as? String {
                extracted = msg
            }
        }

        let candidate = (extracted ?? body).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }
        guard candidate.count > 300 else { return candidate }
        return candidate.prefix(300).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Text extractor for the Anthropic Messages format. Scans for the first text block
    /// rather than taking content[0] — thinking-enabled models emit a thinking block first.
    static func extractAnthropicText(_ json: [String: Any]) throws -> String {
        let content = json["content"] as? [[String: Any]] ?? []
        guard let text = content.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AnalysisError.invalidResponse
        }
        return text
    }

    private func sendProviderRequest(_ req: ProviderRequest, formatRetry: Bool) async throws -> String {
        var request = URLRequest(url: req.url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in req.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        var body = req.body
        if req.provider == .openrouter, let model = body["model"] as? String,
           model.hasPrefix("google/gemini-3"), model.contains("-flash") {
            // Reasoning and visible JSON share the same billable output budget.
            body["reasoning"] = ["effort": "minimal"]
            if formatRetry, body["max_tokens"] as? Int == 1200 { body["max_tokens"] = 2400 }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        try validateHTTPResponse(response, data: data, provider: req.provider)

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AnalysisError.invalidResponse
        }
        if req.provider == .openrouter, let choices = json["choices"] as? [[String: Any]],
           let choice = choices.first,
           choice["finish_reason"] as? String == "length" || choice["native_finish_reason"] as? String == "MAX_TOKENS" {
            throw AnalysisError.openRouterOutputLimit
        }
        return try req.extractText(json)
    }

    // MARK: - Helpers

    func buildPrompt(guidance: String? = nil, spaceContext: String? = nil) -> String {
        let effectiveGuidance = (guidance?.isEmpty == false ? guidance : nil) ?? Self.defaultGuidance
        var result = systemPrompt + "\n<analysis_focus>\n" + effectiveGuidance + "\n</analysis_focus>"
        if let spaceContext, !spaceContext.isEmpty {
            result += "\n\n" + spaceContext
        }
        return result
    }

    /// Max dimension recommended by Anthropic — larger images are resized server-side anyway.
    private let maxImageDimension: CGFloat = 1568

    private func imageToBase64(_ image: NSImage) -> String? {
        guard let tiffData = image.tiffRepresentation,
              let bitmapRep = NSBitmapImageRep(data: tiffData) else {
            return nil
        }

        let w = CGFloat(bitmapRep.pixelsWide)
        let h = CGFloat(bitmapRep.pixelsHigh)
        let longest = max(w, h)

        let targetRep: NSBitmapImageRep
        if longest > maxImageDimension {
            let scale = maxImageDimension / longest
            let newW = Int(w * scale)
            let newH = Int(h * scale)
            guard let resized = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: newW,
                pixelsHigh: newH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: resized)
            NSGraphicsContext.current?.imageInterpolation = .high
            bitmapRep.draw(in: NSRect(x: 0, y: 0, width: newW, height: newH))
            NSGraphicsContext.restoreGraphicsState()
            targetRep = resized
        } else {
            targetRep = bitmapRep
        }

        guard let jpegData = targetRep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            return nil
        }
        return jpegData.base64EncodedString()
    }

    private func validateHTTPResponse(_ response: URLResponse, data: Data, provider: AIProvider) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AnalysisError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw AnalysisError.apiError(statusCode: httpResponse.statusCode, message: body, provider: provider)
        }
    }

    /// The JSON in a model's answer, without the Markdown fence some models add.
    static func responseJSON(_ text: String) -> Data {
        // Strip markdown code fences if present
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            // Remove opening fence (with optional language tag)
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            // Remove closing fence
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return Data(cleaned.utf8)
    }

    func parseResponse(_ text: String, provider: String, model: String) throws -> AnalysisResult {
        let data = Self.responseJSON(text)

        struct AIResponse: Decodable {
            let imageContext: String
            let imageSummary: String
            let patterns: [PatternEntry]

            struct PatternEntry: Decodable {
                let name: String
                let confidence: Double
            }
        }

        let decoded: AIResponse
        do {
            decoded = try JSONDecoder().decode(AIResponse.self, from: data)
        } catch {
            print("[Analysis] Invalid response format from \(provider)/\(model): \(error)")
            throw AnalysisError.invalidAnalysisFormat(provider: provider, model: model)
        }

        let patterns = decoded.patterns
            .filter { $0.confidence >= 0.7 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(6)
            .map { PatternTag(name: $0.name, confidence: $0.confidence) }

        return AnalysisResult(
            imageContext: decoded.imageContext,
            imageSummary: decoded.imageSummary,
            patterns: patterns,
            provider: provider,
            model: model
        )
    }

    enum AnalysisError: LocalizedError {
        case noAPIKey
        case imageConversionFailed
        case invalidResponse
        case apiError(statusCode: Int, message: String, provider: AIProvider)
        case parseFailed
        case openRouterOutputLimit
        case invalidAnalysisFormat(provider: String, model: String)
        case unsupportedStructuredOutputs(model: String)
        case appleIntelligenceUnavailable(AppleIntelligenceAvailability)

        var errorDescription: String? {
            switch self {
            case .noAPIKey: return "No API key configured"
            case .imageConversionFailed: return "Failed to convert image for analysis"
            case .invalidResponse: return "Invalid response from AI provider"
            case .apiError(let code, let message, let provider):
                let detail = AIAnalysisService.providerErrorMessage(from: message)
                switch code {
                case 401, 403: return "Your API key is invalid or unauthorized. Check your key in Settings."
                case 402: return "Insufficient credits. Check your account balance with your AI provider."
                case 429:
                    if provider == .gemini {
                        return "Rate limit exceeded. Gemini Flash models have a free tier — try switching to a Flash model in Settings."
                    }
                    return "Rate limit exceeded. Wait a moment and try again."
                case 500...599:
                    let base = "The AI provider is experiencing issues (HTTP \(code)). Try again later."
                    return detail.map { "\(base) \($0)" } ?? base
                default:
                    if let detail {
                        return "API request failed with HTTP \(code): \(detail)"
                    }
                    return "API request failed with HTTP \(code). Check your provider settings."
                }
            case .parseFailed: return "Failed to parse AI response"
            case .openRouterOutputLimit:
                return "OpenRouter reached the response limit before finishing the analysis. Try shorter guidance or another model."
            case .invalidAnalysisFormat(let provider, let model):
                let providerName = AIProvider(rawValue: provider)?.displayName ?? provider
                return "\(providerName) returned an analysis that Snapwell couldn’t read for \(model). Try again or choose a different model."
            case .unsupportedStructuredOutputs:
                return "This OpenRouter model can’t return the structured analysis Snapwell requires. Choose a different model in Settings."
            case .appleIntelligenceUnavailable(let availability):
                return "\(availability.statusTitle). \(availability.statusMessage)"
            }
        }
    }
}
