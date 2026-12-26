import AVFoundation
import CoreGraphics
import Foundation

struct VideoMoment: Codable, Hashable, Sendable {
    let seconds: Double
    let title: String
    let detail: String
    let keywords: String

    var text: String { "\(title) \(detail) \(keywords)" }

    var timestamp: String {
        let tenths = Int((seconds * 10).rounded())
        let whole = tenths / 10
        let clock = String(format: "%d:%02d", whole / 60, whole % 60)
        return tenths % 10 == 0 ? clock : clock + String(format: ".%d", tenths % 10)
    }

    static func validated(_ moments: [Self]?, duration: Double?) -> [Self]? {
        var seen = Set<Double>()
        let valid = (moments ?? []).filter {
            $0.seconds.isFinite && $0.seconds >= 0 && $0.seconds < 1_000_000_000
                && $0.seconds < (duration ?? .infinity)
                && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seen.insert($0.seconds).inserted
        }.sorted { $0.seconds < $1.seconds }
        return valid.isEmpty ? nil : valid
    }
}

extension VideoMoment {
    // Older local analyses used the first line of OCR as the title. They have
    // no narrative detail. Keep those exact seek targets in the search index.
    private var hasDescription: Bool {
        !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sceneBoundary: Bool {
        !hasDescription && title.hasPrefix("Scene ") && Int(title.dropFirst(6)) != nil
    }

    private static let incidental: Set<String> = [
        "the", "and", "from", "with", "into", "this", "that", "for", "user", "screen", "page",
        "open", "opens", "opening", "close", "closes", "closing", "tap", "taps", "click", "clicks",
        "select", "selects", "selecting", "apply", "applying", "show", "shows", "view", "button",
        "panel", "menu", "dialog", "transition", "animation", "scroll", "scrolling", "through"
    ]

    private var subjects: Set<String> {
        Set(title.lowercased().split { !$0.isLetter && !$0.isNumber }
            .map { $0.count > 4 && $0.hasSuffix("s") ? String($0.dropLast()) : String($0) }
            .filter { $0.count > 2 && !Self.incidental.contains($0) })
    }

    private func continues(_ previous: Self) -> Bool {
        if title.caseInsensitiveCompare(previous.title) == .orderedSame { return true }
        let a = subjects, b = previous.subjects
        let common = a.intersection(b).count
        return common > 0 && common * 2 >= a.union(b).count
    }

    static func chapters(_ moments: [Self], duration: Double) -> [Self] {
        guard duration.isFinite, duration > 0 else { return [] }
        // Never manufacture a boundary to fill a long quiet interval.
        let spacing = min(12, max(1, duration / 10))
        let described = moments.filter { $0.hasDescription && $0.seconds < duration }
        guard let first = described.first else {
            // Nothing says what these are, so only clear cuts divide the video.
            guard let first = moments.first else { return [] }
            var starts = [first.seconds]
            for cut in moments.dropFirst() where cut.sceneBoundary && duration - cut.seconds >= spacing * 0.6 {
                if cut.seconds - starts[starts.count - 1] >= spacing { starts.append(cut.seconds) }
            }
            return starts.enumerated().map { index, start in
                Self(seconds: start, title: starts.count == 1 ? "" : "Chapter \(index + 1)", detail: "", keywords: "")
            }
        }
        // Coalesce adjacent steps with the same subject before considering spacing.
        var anchors = [Self(seconds: 0, title: first.title, detail: first.detail, keywords: first.keywords)]
        var last = first
        for moment in described.dropFirst() where !moment.continues(last) {
            last = moment
            guard moment.seconds - anchors[anchors.count - 1].seconds >= spacing,
                  duration - moment.seconds >= spacing * 0.6 else { continue }
            anchors.append(moment)
        }
        return anchors
    }
}

extension VideoMoment {
    /// Described moments survive a pass that only found scenes and text.
    static func merged(_ moments: [Self], keeping existing: [Self]) -> [Self] {
        var updated = moments
        for prior in existing where !prior.detail.isEmpty {
            if let index = updated.firstIndex(where: { abs($0.seconds - prior.seconds) < 0.1 }) {
                if updated[index].detail.isEmpty { updated[index] = prior }
            } else {
                updated.append(prior)
            }
        }
        return updated.sorted { $0.seconds < $1.seconds }
    }
}

/// The analysis fields two devices can both write. Used by every place that merges them.
struct SavedAnalysis: Equatable {
    var context: String
    var summary: String
    var patterns: [PatternTag]
    var moments: [VideoMoment]?

    /// A newer analysis wins, unless it is an on-device video pass that would erase a description.
    func keepingDescription(of older: Self) -> Self {
        guard moments != nil, context.isEmpty, !older.context.isEmpty else { return self }
        var merged = older
        merged.moments = VideoMoment.merged(moments ?? [], keeping: older.moments ?? [])
        let names = Set(older.patterns.map(\.name))
        merged.patterns += patterns.filter { !names.contains($0.name) }
        return merged
    }

    init(context: String, summary: String, patterns: [PatternTag], moments: [VideoMoment]?) {
        self.context = context
        self.summary = summary
        self.patterns = patterns
        self.moments = moments
    }

    init(_ result: AnalysisResult) {
        self.init(context: result.imageContext, summary: result.imageSummary,
                  patterns: result.patterns, moments: result.moments)
    }

    init(json: [String: Any]) {
        context = json["imageContext"] as? String ?? ""
        summary = json["imageSummary"] as? String ?? ""
        patterns = (json["patterns"] as? [[String: Any]] ?? []).compactMap {
            guard let name = $0["name"] as? String, let confidence = $0["confidence"] as? Double else { return nil }
            return PatternTag(name: name, confidence: confidence)
        }
        moments = (json["moments"] as? [[String: Any]])?.compactMap {
            guard let seconds = $0["seconds"] as? Double, let title = $0["title"] as? String,
                  let detail = $0["detail"] as? String, let keywords = $0["keywords"] as? String else { return nil }
            return VideoMoment(seconds: seconds, title: title, detail: detail, keywords: keywords)
        }
    }

    func write(to json: inout [String: Any]) {
        json["imageContext"] = context
        json["imageSummary"] = summary
        json["patterns"] = patterns.map { ["name": $0.name, "confidence": $0.confidence] as [String: Any] }
        json["moments"] = moments?.map {
            ["seconds": $0.seconds, "title": $0.title, "detail": $0.detail, "keywords": $0.keywords] as [String: Any]
        }
    }
}

extension AnalysisResult {
    /// The result to store after reading another device's sidecar, or nil when nothing changes.
    static func reconciled(_ remote: SavedAnalysis, analyzedAt: Date?, with local: AnalysisResult?) -> AnalysisResult? {
        var merged = remote
        var date = analyzedAt ?? .now
        var provider = "synced"
        if let local {
            let current = SavedAnalysis(local)
            if let analyzedAt, analyzedAt > local.analyzedAt {
                merged = remote.keepingDescription(of: current)
                // Versions without moments drop them when they analyze a video again.
                if merged.moments == nil { merged.moments = current.moments }
            } else {
                merged = current.keepingDescription(of: remote)
                guard merged != current else { return nil }
                date = local.analyzedAt
            }
            // This device already tried. Two devices must not keep asking each other for a description.
            if local.provider != "synced", merged.context.isEmpty { provider = local.provider }
        }
        return AnalysisResult(imageContext: merged.context, imageSummary: merged.summary, patterns: merged.patterns,
                              moments: merged.moments, analyzedAt: date, provider: provider, model: "icloud-sync")
    }

    /// An on-device pass adds to what a provider described earlier. A new description replaces it,
    /// unless it comes from a stand-in for the chosen provider.
    func preserveVideoLabels(from previous: AnalysisResult?, isStandIn: Bool = false) {
        guard provider == "local" || isStandIn, let previous, let current = moments else { return }
        if isStandIn, !previous.imageContext.isEmpty, let described = previous.moments {
            moments = described
        } else {
            moments = VideoMoment.merged(current, keeping: previous.moments ?? [])
        }
        if !previous.imageContext.isEmpty {
            imageSummary = previous.imageSummary
            imageContext = previous.imageContext
            provider = previous.provider
            model = previous.model
        }
        let names = Set(patterns.map(\.name))
        patterns += previous.patterns.filter { !names.contains($0.name) }
    }

    /// Whether to save this result although `current` may have arrived while it was being made.
    func canReplace(_ current: AnalysisResult?, readAt date: Date?, described context: String?) -> Bool {
        if current?.analyzedAt == date { return true }
        // Another device's scenes are no reason to throw away a description.
        guard let current, !imageContext.isEmpty else { return false }
        return current.imageContext.isEmpty || current.imageContext == context
    }

    /// The description of the whole video. Older analyses hold one paragraph per sample,
    /// so only the first is shown and the rest stays available for search.
    var videoOverview: String? {
        let paragraph = imageContext.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text == imageSummary ? nil : text
    }
}

extension MediaItem {
    /// Another device found chapters but couldn't describe them. A device with a provider still can.
    var awaitsDescription: Bool {
        guard isVideo, analysisError == nil, let result = analysisResult else { return false }
        return result.provider == "synced" && result.imageContext.isEmpty && result.moments != nil
    }

    var videoMoments: [VideoMoment] {
        guard isVideo else { return [] }
        return VideoMoment.validated(analysisResult?.moments, duration: duration) ?? []
    }

    func matchingMoments(_ query: String) -> [VideoMoment] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isVideo, !query.isEmpty, query.lowercased() != "video" else { return [] }
        return SearchIndexService.matchingMoments(videoMoments, query: query)
    }
}

/// Finds the parts of a video on this device, before anything is sent to a provider.
enum VideoSampler {
    struct Change {
        let seconds: Double
        let strength: Double
    }

    struct Section {
        let start: Double
        let samples: [Double]
        let isCut: Bool
        let priority: Int
    }

    // Compare tiny RGB thumbnails locally. Ignore low-level compression noise and
    // isolated cursor pixels, but keep changes in small areas such as a menu.
    static func thumbnail(_ image: CGImage) -> [UInt8]? {
        let side = 48
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
    }

    static func difference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        var sum = 0
        for offset in stride(from: 0, to: lhs.count, by: 4) {
            var delta = 0
            for channel in offset..<(offset + 3) {
                delta = max(delta, abs(Int(lhs[channel]) - Int(rhs[channel])))
            }
            if delta >= 20 { sum += min(120, delta) }
        }
        return Double(sum) / (120 * Double(lhs.count / 4))
    }

    static func scan(asset: AVAsset, duration: Double) async throws -> [Section] {
        let probe = AVAssetImageGenerator(asset: asset)
        probe.appliesPreferredTrackTransform = true
        probe.maximumSize = CGSize(width: 96, height: 96)
        probe.requestedTimeToleranceBefore = .zero
        probe.requestedTimeToleranceAfter = .zero
        // Sampling cadence controls detection resolution, never the number of chapters.
        let step = max(0.2, duration / 600)
        let times = (0..<min(600, Int(ceil(duration / step)))).map {
            CMTime(seconds: Double($0) * step, preferredTimescale: 600)
        }
        var frames: [(seconds: Double, pixels: [UInt8])] = []
        for await frame in probe.images(for: times) {
            try Task.checkCancellation()
            guard case let .success(requested, image, _) = frame,
                  let pixels = thumbnail(image) else { continue }
            frames.append((requested.seconds, pixels))
        }
        try Task.checkCancellation()
        // Missing frames must not turn a failed rescan into a single static chapter.
        guard frames.count >= min(2, times.count), frames.count * 5 >= times.count * 4 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        frames.sort { $0.seconds < $1.seconds }
        var changes = [Change]()
        var previous: [UInt8]?
        var prior: [UInt8]?
        for (seconds, pixels) in frames {
            try Task.checkCancellation()
            let strength = previous.map { difference($0, pixels) } ?? 0
            if let prior, strength > 0.03, difference(prior, pixels) < 0.005 {
                // A one-frame flash returning to the same scene is not two cuts.
                changes.removeLast()
                changes.append(Change(seconds: seconds, strength: 0))
            } else {
                changes.append(Change(seconds: seconds, strength: strength))
            }
            prior = previous
            previous = pixels
        }
        try Task.checkCancellation()
        return sections(changes: changes, duration: duration)
    }

    static func sections(changes: [Change], duration: Double) -> [Section] {
        // A sharp isolated spike is a cut. Otherwise keep a burst of motion
        // together until the screen settles, even if it runs for a long time.
        let threshold = 0.009
        var candidates: [(start: Double, score: Double, cut: Bool)] = []
        var lastMotion = -Double.infinity
        for (i, change) in changes.enumerated() where change.strength >= threshold {
            let before = i > 0 ? changes[i - 1] : Change(seconds: 0, strength: 0)
            let after = i + 1 < changes.count ? changes[i + 1].strength : 0
            let cut = change.strength >= 0.24 && change.strength > 2.5 * max(before.strength, after)
            let onset = before.seconds - lastMotion >= 0.5
            lastMotion = change.seconds
            guard cut || onset else { continue }
            let start = cut ? change.seconds : before.seconds
            guard start >= 0.5, duration - start >= 0.4 else { continue }
            let score = cut ? 1 + change.strength : max(change.strength, after)
            candidates.append((start, score, cut))
        }

        // Keep the strongest distinct transitions.
        var selected: [(start: Double, cut: Bool, priority: Int)] = [(0, false, 0)]
        for candidate in candidates.sorted(by: {
            $0.score == $1.score ? $0.start < $1.start : $0.score > $1.score
        }) {
            guard selected.allSatisfy({ abs($0.start - candidate.start) >= 0.6 }) else { continue }
            selected.append((candidate.start, candidate.cut, selected.count))
            if selected.count == 48 { break }
        }
        selected.sort { $0.start < $1.start }
        return selected.enumerated().map { index, boundary in
            let start = boundary.start
            let end = index + 1 < selected.count ? selected[index + 1].start : duration
            let movement = changes.filter { $0.seconds > start && $0.seconds < end && $0.strength >= threshold }
            // Include the interaction itself even when followed by a long idle period.
            // The first sample of a new scene may be later than the actual cut.
            // End the old scene at its last known frame.
            let nextIsCut = index + 1 < selected.count && selected[index + 1].cut
            let last = nextIsCut ? (changes.last { $0.seconds < end }?.seconds ?? start)
                                 : end - min(0.08, (end - start) / 8)
            let middle = movement.isEmpty ? start + (end - start) / 3 : movement[movement.count / 2].seconds
            let settled = movement.last.map { $0.seconds + 0.2 } ?? start + 2 * (end - start) / 3
            return Section(start: start, samples: [start, min(middle, last), min(settled, last), last],
                           isCut: boundary.cut, priority: boundary.priority)
        }
    }

    /// Four frames of a section side by side, to read their text in one go.
    static func sheet(generator: AVAssetImageGenerator, section: Section, end: Double) async throws -> CGImage {
        var canvas: CGContext?
        for (index, seconds) in section.samples.enumerated() {
            guard let image = try await frame(generator, at: seconds, from: section.start, to: end) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            if canvas == nil {
                canvas = CGContext(data: nil, width: image.width * 2, height: image.height * 2,
                                   bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            }
            guard let canvas else { throw CocoaError(.fileReadCorruptFile) }
            let w = canvas.width / 2, h = canvas.height / 2
            canvas.draw(image, in: CGRect(x: index % 2 * w, y: (1 - index / 2) * h, width: w, height: h))
        }
        guard let image = canvas?.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}

extension AIAnalysisService {
    enum VideoReadError: LocalizedError {
        case unreadable
        var errorDescription: String? { "Snapwell couldn’t read this video. Try downloading it again or choose another file." }
    }

    typealias VideoDescription = (result: AnalysisResult, chapters: [VideoMoment])

    func analyzeVideo(url: URL, provider: AIProvider, model: String, apiKey: String = "", screens: Int = VideoScreens.limit,
                      guidance: String? = nil, spaceContext: String? = nil) async throws -> AnalysisResult {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else {
            try Task.checkCancellation()
            throw VideoReadError.unreadable
        }
        let sections: [VideoSampler.Section]
        do {
            sections = try await VideoSampler.scan(asset: asset, duration: duration)
        } catch {
            try Task.checkCancellation()
            throw VideoReadError.unreadable
        }

        // Ask before reading text, so a provider that fails is reported right away.
        var description: VideoDescription?
        var times = [Double]()
        if provider == .appleIntelligence {
            if appleIntelligenceAvailability == .ready {
                let limit = screens > 0 ? screens : VideoScreens.standard
                let frames = try await VideoSampler.keyFrames(asset: asset, sections: sections, duration: duration, limit: limit)
                times = frames.map(\.seconds)
                description = try await describeOnDevice(frames, guidance: guidance, spaceContext: spaceContext)
            }
        } else if screens > 0 {
            let frames = try await VideoSampler.keyFrames(asset: asset, sections: sections, duration: duration, limit: screens)
            guard !frames.isEmpty else { throw VideoReadError.unreadable }
            times = frames.map(\.seconds)
            do {
                description = try await describe(frames, duration: duration, provider: provider, model: model, apiKey: apiKey,
                                                 guidance: guidance, spaceContext: spaceContext)
            } catch where frames.count > 1 && Self.acceptsOneImage(error) {
                times = [times[times.count / 2]]
                description = try await describe([frames[frames.count / 2]], duration: duration, provider: provider, model: model,
                                                 apiKey: apiKey, guidance: guidance, spaceContext: spaceContext)
            }
        }

        let lines = try await recognizedLines(asset: asset, sections: sections, duration: duration)
        let moments = VideoSampler.moments(sections: sections, lines: lines, times: times, chapters: description?.chapters ?? [])
        let result = description?.result ?? AnalysisResult(imageContext: "", imageSummary: moments.first?.title ?? "Video",
                                                           patterns: [], provider: "local", model: "Vision")
        result.moments = moments
        return result
    }

    /// Some Ollama models, such as Llama 3.2 Vision, refuse more than one image.
    private static func acceptsOneImage(_ error: Error) -> Bool {
        #if os(macOS)
        guard case .apiError(_, let message)? = error as? OllamaError else { return false }
        return message.localizedCaseInsensitiveContains("one image") || message.localizedCaseInsensitiveContains("single image")
        #else
        return false
        #endif
    }

    private func recognizedLines(asset: AVAsset, sections: [VideoSampler.Section], duration: Double) async throws -> [[String]] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var recognized = [(pixels: [UInt8], lines: [String])]()
        var all = [[String]]()
        for (index, section) in sections.enumerated() {
            let end = index + 1 < sections.count ? sections[index + 1].start : duration
            guard let sheet = try? await VideoSampler.sheet(generator: generator, section: section, end: end) else {
                try Task.checkCancellation()
                throw VideoReadError.unreadable
            }
            let pixels = VideoSampler.thumbnail(sheet)
            if let pixels, let match = recognized.first(where: { VideoSampler.difference($0.pixels, pixels) < 0.001 }) {
                all.append(match.lines)
            } else {
                let lines = VideoSampler.recognizedLines(sheet)
                if let pixels { recognized.append((pixels, lines)) }
                all.append(lines)
            }
            try Task.checkCancellation()
        }
        return all
    }

    /// One request with every key screen, so the answer covers the whole video.
    private func describe(_ frames: [(seconds: Double, image: CGImage)], duration: Double, provider: AIProvider, model: String,
                          apiKey: String, guidance: String?, spaceContext: String?) async throws -> VideoDescription {
        #if SNAPWELL_AUTOMATION
        if AutomationEnvironment.usesFixtureProviders {
            let result = AutomationFixtures.analysis(provider: provider.rawValue, model: model)
            return (result, [VideoMoment(seconds: 0, title: result.imageSummary, detail: result.imageContext, keywords: "")])
        }
        #endif
        let images = frames.compactMap { VideoSampler.base64JPEG($0.image) }
        guard images.count == frames.count else { throw AnalysisError.imageConversionFailed }
        let key = try await authorize(provider: provider, model: model, apiKey: apiKey)
        let request = VideoPrompt.request(images: images, times: frames.map(\.seconds), duration: duration,
                                          guidance: guidance, spaceContext: spaceContext)
        return try await describeVideo(request, times: frames.map(\.seconds), provider: provider, model: model, apiKey: key)
    }

    /// Provider boundary for videos, shared with the deterministic HTTP tests.
    func describeVideo(_ request: AnalysisRequest, times: [Double], provider: AIProvider, model: String,
                       apiKey: String) async throws -> VideoDescription {
        try await send(request, provider: provider, model: model, apiKey: apiKey) { text in
            let result = try parseResponse(text, provider: provider.rawValue, model: model)
            guard !result.imageContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AnalysisError.invalidAnalysisFormat(provider: provider.rawValue, model: model)
            }
            // Lines separate the samples of older analyses, see `videoOverview`.
            result.imageContext = result.imageContext.split(whereSeparator: \.isNewline).joined(separator: " ")
            let chapters = VideoPrompt.chapters(in: text, times: times)
            let whole = VideoMoment(seconds: 0, title: result.imageSummary, detail: result.imageContext, keywords: "")
            return (result, chapters.isEmpty ? [whole] : chapters)
        }
    }

    /// The system model sees one screen at a time. Nil when it couldn't describe any.
    private func describeOnDevice(_ frames: [(seconds: Double, image: CGImage)], guidance: String?,
                                  spaceContext: String?) async throws -> VideoDescription? {
        let moment = """
        This is one moment of a video. Describe the scene and what is happening, not the image itself.
        For imageSummary name the scene or task in 2–6 words. Begin imageContext with one concise sentence.
        """
        let prompt = buildPrompt(guidance: guidance, spaceContext: [spaceContext, moment].compactMap { $0 }.joined(separator: "\n"))
        var results = [AnalysisResult](), chapters = [VideoMoment](), patterns = [String: [Double]]()
        for frame in frames {
            try Task.checkCancellation()
            guard let result = try? await analyzeWithAppleIntelligence(frame.image, instructions: prompt),
                  !result.imageSummary.isEmpty, !result.imageContext.isEmpty else { continue }
            results.append(result)
            for pattern in result.patterns { patterns[pattern.name, default: []].append(pattern.confidence) }
            if chapters.last?.title.caseInsensitiveCompare(result.imageSummary) == .orderedSame { continue }
            chapters.append(VideoMoment(seconds: chapters.isEmpty ? 0 : frame.seconds, title: result.imageSummary,
                                        detail: result.imageContext, keywords: ""))
        }
        try Task.checkCancellation()
        guard let first = results.first else { return nil }
        return (Self.mergeFrameResults(allPatterns: patterns, contexts: results.map(\.imageContext), summaries: [first.imageSummary],
                                       provider: first.provider, model: first.model), chapters)
    }
}
