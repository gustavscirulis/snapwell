import Foundation
import Testing
@testable import Snapwell

@Suite("Cloud provider HTTP", .timeLimit(.minutes(1)))
struct CloudProviderHTTPTests {
    private static let providers: [AIProvider] = [.openai, .anthropic, .gemini, .openrouter]
    private static let analysis = #"{"imageContext":"An orange screen","imageSummary":"Orange Screen","patterns":[{"name":"Toolbar","confidence":0.9}]}"#

    @Test("Each provider sends authenticated image content and decodes its response", arguments: providers)
    func successfulRequest(provider: AIProvider) async throws {
        let fixture = HTTPFixture(steps: [.response(200, Self.envelope(provider))])
        defer { fixture.close() }
        let result = try await analyze(fixture.service(), provider: provider)
        #expect(result.imageSummary == "Orange Screen")
        #expect(result.imageContext == "An orange screen")
        #expect(result.patterns == [PatternTag(name: "Toolbar", confidence: 0.9)])
        #expect(result.provider == provider.rawValue)
        #expect(result.model == "test-model")
        let request = try #require(fixture.requests.first)
        #expect(fixture.requests.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encoded = try #require(String(data: data, encoding: .utf8))
        #expect(encoded.contains("aW1hZ2U="))
        #expect(encoded.contains("Test guidance"))
        switch provider {
        case .openai, .openrouter:
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-test-key")
            #expect(body["model"] as? String == "test-model")
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.first?["content"] as? String == "Test guidance")
            let content = try #require(messages.last?["content"] as? [[String: Any]])
            let image = try #require(content.first(where: { $0["type"] as? String == "image_url" })?["image_url"] as? [String: Any])
            #expect(image["url"] as? String == "data:image/jpeg;base64,aW1hZ2U=")
            if provider == .openrouter {
                #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
                #expect(request.value(forHTTPHeaderField: "HTTP-Referer") == "https://snapwell.co")
                let format = try #require(body["response_format"] as? [String: Any])
                #expect(format["type"] as? String == "json_schema")
            } else {
                #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
            }
        case .anthropic:
            #expect(request.url?.absoluteString == "https://api.anthropic.com/v1/messages")
            #expect(request.value(forHTTPHeaderField: "x-api-key") == "fake-test-key")
            #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
            #expect(body["system"] as? String == "Test guidance")
            #expect(body["model"] as? String == "test-model")
            let messages = try #require(body["messages"] as? [[String: Any]])
            let content = try #require(messages.first?["content"] as? [[String: Any]])
            let image = try #require(content.first?["source"] as? [String: Any])
            #expect(image["media_type"] as? String == "image/jpeg")
            #expect(image["data"] as? String == "aW1hZ2U=")
        case .gemini:
            #expect(request.url?.path == "/v1beta/models/test-model:generateContent")
            #expect(request.url?.host == "generativelanguage.googleapis.com")
            #expect(request.url?.query == nil, "Keys must stay out of the URL")
            #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "fake-test-key")
            let contents = try #require(body["contents"] as? [[String: Any]])
            let parts = try #require(contents.first?["parts"] as? [[String: Any]])
            let image = try #require(parts.last?["inlineData"] as? [String: Any])
            #expect(image["mimeType"] as? String == "image/jpeg")
            #expect(image["data"] as? String == "aW1hZ2U=")
        case .ollama, .appleIntelligence:
            Issue.record("Cloud test must not reach local providers")
        }
    }

    @Test("Permanent request, authentication and billing failures are never retried", arguments: providers, [400, 401, 402, 403])
    func unauthorized(provider: AIProvider, status: Int) async throws {
        let fixture = HTTPFixture(steps: [.response(status, #"{"error":{"message":"Invalid test request"}}"#)])
        defer { fixture.close() }
        do {
            _ = try await analyze(fixture.service(), provider: provider)
            Issue.record("Expected an authentication error")
        } catch AIAnalysisService.AnalysisError.apiError(let actualStatus, let message, let actualProvider) {
            #expect(actualStatus == status)
            #expect(actualProvider == provider)
            #expect(message.contains("Invalid test request"))
        }
        #expect(fixture.requests.count == 1)
    }

    @Test("Rate limits and transient server errors retry the same request", arguments: [429, 502, 503])
    func transientHTTP(status: Int) async throws {
        let fixture = HTTPFixture(steps: [.response(status, "busy"), .response(200, Self.envelope(.openai))])
        defer { fixture.close() }
        let result = try await analyze(fixture.service())
        #expect(result.imageSummary == "Orange Screen")
        #expect(fixture.requests.count == 2)
        #expect(try canonicalBody(fixture.requests.first) == canonicalBody(fixture.requests.last))
    }

    private static let video = #"{"imageContext":"A map turns.\n\nThen a form opens.","imageSummary":"World map","patterns":[{"name":"Map","confidence":0.9}],"chapters":[{"image":3,"title":"Sign up","detail":"A form opens"},{"image":1,"title":"World map","detail":"A map turns"},{"image":9,"title":"Nowhere","detail":""}]}"#

    @Test("A video is one request with separate screens, and one answer about the whole", arguments: providers)
    func wholeVideo(provider: AIProvider) async throws {
        let fixture = HTTPFixture(steps: [.response(200, Self.envelope(provider, text: Self.video))])
        defer { fixture.close() }
        let times = [2.0, 7.5, 12]
        let request = VideoPrompt.request(images: ["b25l", "dHdv", "dGhyZWU="], times: times, duration: 20,
                                          guidance: "Focus on maps", spaceContext: nil)
        let (result, chapters) = try await fixture.service().describeVideo(
            request, times: times, provider: provider, model: "test-model", apiKey: "fake-test-key")
        #expect(result.imageSummary == "World map")
        #expect(result.imageContext == "A map turns. Then a form opens.")
        #expect(chapters.map(\.seconds) == [0, 12])
        #expect(chapters.map(\.title) == ["World map", "Sign up"])
        #expect(fixture.requests.count == 1)
        let body = try #require(fixture.requests.first?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        for text in ["b25l", "dHdv", "dGhyZWU=", "Focus on maps", "image 2 at 0:07.5"] { #expect(body.contains(text)) }
    }

    @Test("A description without usable chapters becomes one chapter")
    func videoWithoutChapters() async throws {
        let fixture = HTTPFixture(steps: [.response(200, Self.envelope(.openai))])
        defer { fixture.close() }
        let request = VideoPrompt.request(images: ["b25l"], times: [1], duration: 5, guidance: nil, spaceContext: nil)
        let (_, chapters) = try await fixture.service().describeVideo(request, times: [1], provider: .openai, model: "test-model", apiKey: "fake-test-key")
        #expect(chapters.map(\.title) == ["Orange Screen"])
        #expect(chapters.map(\.seconds) == [0])
        let loose = #"{"chapters":[{"image":"2","title":"Later"},{"image":0,"title":"Start","detail":"Opens"}]}"#
        #expect(VideoPrompt.chapters(in: loose, times: [1, 4]).map(\.title) == ["Start", "Later"])
    }

    @Test("A video answer that was cut off is asked for once more with more room, then reported")
    func unusableVideoAnswer() async throws {
        let cut = Self.envelope(.openai, text: #"{"imageContext":"A map"#)
        let fixture = HTTPFixture(steps: [.response(200, cut), .response(200, cut)])
        defer { fixture.close() }
        let request = VideoPrompt.request(images: ["b25l"], times: [0], duration: 5, guidance: nil, spaceContext: nil)
        do {
            _ = try await fixture.service().describeVideo(request, times: [0], provider: .openai, model: "test-model", apiKey: "fake-test-key")
            Issue.record("Expected an unusable answer")
        } catch AIAnalysisService.AnalysisError.invalidAnalysisFormat {}
        let limits = try fixture.requests.map { request in
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
            return try #require(body?["max_completion_tokens"] as? Int)
        }
        #expect(limits == [2600, 5200])
    }

    @Test("Timeout recovers without changing the model or image")
    func transportRetry() async throws {
        let fixture = HTTPFixture(steps: [.failure(.timedOut), .response(200, Self.envelope(.gemini))])
        defer { fixture.close() }
        let result = try await analyze(fixture.service(), provider: .gemini)
        #expect(result.model == "test-model")
        #expect(fixture.requests.count == 2)
        #expect(try canonicalBody(fixture.requests.first) == canonicalBody(fixture.requests.last))
    }

    @Test("Retry budgets stop persistent failures after three requests")
    func exhaustedRetries() async throws {
        let fixture = HTTPFixture(steps: Array(repeating: .response(429, "busy"), count: 4))
        defer { fixture.close() }
        await #expect(throws: AIAnalysisService.AnalysisError.self) { try await analyze(fixture.service()) }
        #expect(fixture.requests.count == 3)
    }

    @Test("Malformed analysis gets one format retry independent of the network budget")
    func independentBudgets() async throws {
        let fixture = HTTPFixture(steps: [.response(503, "busy"), .response(200, Self.envelope(.openai, text: "not analysis")), .response(200, Self.envelope(.openai))])
        defer { fixture.close() }
        let result = try await analyze(fixture.service())
        #expect(result.imageSummary == "Orange Screen")
        #expect(fixture.requests.count == 3)
    }

    @Test("Repeated malformed analysis stops after its single format retry")
    func malformedAnalysis() async throws {
        let fixture = HTTPFixture(steps: Array(repeating: .response(200, Self.envelope(.openai, text: "not analysis")), count: 3))
        defer { fixture.close() }
        await #expect(throws: AIAnalysisService.AnalysisError.self) { try await analyze(fixture.service()) }
        #expect(fixture.requests.count == 2)
    }

    @Test("OpenRouter retries incomplete Gemini JSON with bounded output", arguments: [
        #"{"choices":[{"finish_reason":"length","message":{"content":""}}]}"#,
        #"{"choices":[{"native_finish_reason":"MAX_TOKENS","message":{"content":null}}]}"#,
        #"{"choices":[{"message":{"content":"{"}}]}"#
    ])
    func openRouterRecoversFromShortResponse(_ reply: String) async throws {
        let fixture = HTTPFixture(steps: [.response(200, reply), .response(200, Self.envelope(.openrouter))])
        defer { fixture.close() }
        let model = "google/gemini-3.8-flash"
        let result = try await fixture.service().analyzeEncodedImage(
            base64Image: "aW1hZ2U=", provider: .openrouter, model: model,
            apiKey: "fake-test-key", prompt: "Describe this interaction")
        #expect(result.imageSummary == "Orange Screen")
        let requests = fixture.requests
        #expect(requests.count == 2)
        var limits = [Int]()
        for request in requests {
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            limits.append(try #require(body["max_tokens"] as? Int))
            #expect(body["model"] as? String == model)
            #expect((body["reasoning"] as? [String: String])?["effort"] == "minimal")
            #expect(body["response_format"] != nil)
        }
        #expect(limits == [1200, 2400])
    }

    @Test("OpenRouter stops after one output-limit retry")
    func openRouterOutputLimit() async throws {
        let truncated = #"{"choices":[{"finish_reason":"length","message":{"content":""}}]}"#
        let fixture = HTTPFixture(steps: Array(repeating: .response(200, truncated), count: 3))
        defer { fixture.close() }
        do {
            _ = try await analyze(fixture.service(), provider: .openrouter)
            Issue.record("Expected an output limit error")
        } catch AIAnalysisService.AnalysisError.openRouterOutputLimit {
            #expect(fixture.requests.count == 2)
        }
    }

    @Test("Missing provider response content fails without inventing an analysis", arguments: providers)
    func missingContent(provider: AIProvider) async throws {
        let fixture = HTTPFixture(steps: [.response(200, "{}")])
        defer { fixture.close() }
        await #expect(throws: AIAnalysisService.AnalysisError.self) { try await analyze(fixture.service(), provider: provider) }
        #expect(fixture.requests.count == 1)
    }

    @Test("Cancelling retry backoff stops requests and preserves cancellation")
    func cancellationDuringBackoff() async throws {
        let fixture = HTTPFixture(steps: [.response(503, "busy"), .response(200, Self.envelope(.openai))])
        defer { fixture.close() }
        let (events, continuation) = AsyncStream<Void>.makeStream()
        let service = fixture.service { _ in
            continuation.yield(())
            try await Task.sleep(for: .seconds(30))
        }
        let task = Task { _ = try await analyze(service) }
        for await _ in events { break }
        task.cancel()
        continuation.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(fixture.requests.count == 1)
    }

    private func canonicalBody(_ request: URLRequest?) throws -> Data {
        let data = try #require(request?.httpBody)
        return try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: data), options: .sortedKeys)
    }

    private func analyze(_ service: AIAnalysisService, provider: AIProvider = .openai) async throws -> AnalysisResult {
        try await service.analyzeEncodedImage(base64Image: "aW1hZ2U=", provider: provider,
                                             model: "test-model", apiKey: "fake-test-key", prompt: "Test guidance")
    }

    private static func envelope(_ provider: AIProvider, text: String = analysis) -> String {
        let object: [String: Any]
        switch provider {
        case .anthropic: object = ["content": [["type": "thinking", "thinking": "internal"], ["type": "text", "text": text]]]
        case .gemini: object = ["candidates": [["content": ["parts": [["text": text]]]]]]
        default: object = ["choices": [["message": ["content": text]]]]
        }
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }
}

/// Every session has its own locked request queue; parallel tests cannot consume each other's responses.
private final class HTTPFixture: @unchecked Sendable {
    enum Step: Sendable { case response(Int, String), failure(URLError.Code) }
    let id = UUID().uuidString
    private let lock = NSLock()
    private var steps: [Step]
    private var recorded: [URLRequest] = []
    private var session: URLSession!
    var requests: [URLRequest] { lock.withLock { recorded } }

    init(steps: [Step]) {
        self.steps = steps
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["X-Snapwell-Test": id]
        configuration.protocolClasses = [CloudMockURLProtocol.self]
        session = URLSession(configuration: configuration)
        CloudMockURLProtocol.register(self)
    }

    func service(retryDelay: @escaping @Sendable (Int) async throws -> Void = { _ in }) -> AIAnalysisService {
        AIAnalysisService(session: session, retryDelay: retryDelay)
    }

    func close() {
        session.invalidateAndCancel()
        CloudMockURLProtocol.remove(id)
    }

    func consume(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
                if count == 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let step = lock.withLock { () -> Step in
            recorded.append(captured)
            return steps.isEmpty ? .failure(.resourceUnavailable) : steps.removeFirst()
        }
        switch step {
        case .failure(let code): throw URLError(code)
        case .response(let status, let body):
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                     headerFields: ["Content-Type": "application/json"])!, Data(body.utf8))
        }
    }
}

private final class CloudMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var fixtures: [String: HTTPFixture] = [:]
    static func register(_ fixture: HTTPFixture) { lock.withLock { fixtures[fixture.id] = fixture } }
    static func remove(_ id: String) { _ = lock.withLock { fixtures.removeValue(forKey: id) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let fixture = try #require(Self.lock.withLock { Self.fixtures[request.value(forHTTPHeaderField: "X-Snapwell-Test") ?? ""] })
            let (response, data) = try fixture.consume(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
