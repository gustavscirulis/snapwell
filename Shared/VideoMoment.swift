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
        guard let first = moments.first, duration.isFinite, duration > 0 else { return [] }
        // Coalesce adjacent steps with the same subject before considering
        // spacing. Never manufacture a boundary to fill a long quiet interval.
        let spacing = min(12, max(1, duration / 10))
        var anchors = [first]
        var lastAction = first.hasDescription ? first : nil
        for moment in moments.dropFirst() where moment.seconds < duration {
            if moment.hasDescription {
                if let lastAction, moment.continues(lastAction) { continue }
                lastAction = moment
            } else if moment.sceneBoundary {
                lastAction = nil
            } else { continue }
            guard let prior = anchors.last else { continue }
            if moment.seconds - prior.seconds < spacing {
                // Prefer a named destination to an unlabeled cut just before it.
                if !prior.hasDescription && moment.hasDescription {
                    anchors[anchors.count - 1] = Self(seconds: prior.seconds, title: moment.title,
                        detail: moment.detail, keywords: moment.keywords)
                }
                continue
            }
            guard duration - moment.seconds >= spacing * 0.6 else { continue }
            anchors.append(moment)
        }
        return anchors.enumerated().map { index, anchor in
            guard !anchor.hasDescription else { return anchor }
            return Self(seconds: anchor.seconds, title: anchors.count == 1 ? "" : "Chapter \(index + 1)",
                        detail: "", keywords: "")
        }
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
            if local.provider == "local", merged.context.isEmpty { provider = "local" }
        }
        return AnalysisResult(imageContext: merged.context, imageSummary: merged.summary, patterns: merged.patterns,
                              moments: merged.moments, analyzedAt: date, provider: provider, model: "icloud-sync")
    }

    // When a cache is evicted or guidance changes, a budget-limited rebuild
    // must not erase richer chapters already saved by either device.
    func preserveVideoLabels(from previous: AnalysisResult?) {
        guard let previous, let current = moments else { return }
        let updated = VideoMoment.merged(current, keeping: previous.moments ?? [])
        guard updated != current || provider == "local" else { return }
        moments = updated
        if provider == "local", !previous.imageContext.isEmpty {
            imageSummary = previous.imageSummary
            imageContext = previous.imageContext
            provider = previous.provider
            model = previous.model
        }
        let names = Set(patterns.map(\.name))
        patterns += previous.patterns.filter { !names.contains($0.name) }
    }

    /// Older analyses concatenate a paragraph per sample. Keep the original text
    /// available for search, but only display a short opening sentence.
    var videoOverview: String? {
        let paragraph = imageContext.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text != imageSummary else { return nil }
        var sentence = text
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { part, _, _, stop in
            if let part { sentence = part }
            stop = true
        }
        guard sentence.count > 180 else { return sentence }
        let prefix = sentence.prefix(179)
        return String(prefix.prefix(upTo: prefix.lastIndex(of: " ") ?? prefix.endIndex)) + "…"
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

/// Sample a sequence per request so even single-image providers can see motion.
/// Build one sheet at a time to keep decoded memory independent of movie length.
enum VideoSampler {
    static let instructions = """
    This is a sequence from one video, in reading order (top left, top right,
    bottom left, bottom right). Describe the scene and what visibly changes
    between frames. Name the interaction, animation or transition in imageSummary
    and patterns when visible. Do not describe the layout of the frames or
    invent gestures. For imageSummary name the task or destination in 2–6 words,
    such as "Filter search results". Keep one title across steps of the same task.
    Never quote captions, fragments of text, or individual button labels as a title.
    Describe the specific step in imageContext instead. Begin imageContext
    with one concise sentence describing the scene and its main action.
    """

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

        // Spend the provider budget on the strongest distinct transitions.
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

    static func append(_ moment: VideoMoment, isCut: Bool, to moments: inout [VideoMoment]) {
        guard !isCut, let previous = moments.last,
              previous.title.caseInsensitiveCompare(moment.title) == .orderedSame else {
            moments.append(moment)
            return
        }
        // Keep the first seek target and all search terms when a task resumes after a pause.
        let details = previous.detail == moment.detail ? previous.detail : previous.detail + "\n" + moment.detail
        moments[moments.count - 1] = VideoMoment(seconds: previous.seconds, title: previous.title,
            detail: details, keywords: previous.keywords + " " + moment.keywords)
    }

    static func sheet(generator: AVAssetImageGenerator, section: Section, end: Double) async throws -> CGImage {
        var canvas: CGContext?
        for (index, seconds) in section.samples.enumerated() {
            try Task.checkCancellation()
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            let image: CGImage
            do {
                image = try await generator.image(at: time).image
            } catch {
                try Task.checkCancellation()
                // A video track can start after the audio or have gaps. Retry within this interval.
                generator.requestedTimeToleranceBefore = CMTime(seconds: seconds - section.start, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: max(0, end - seconds - 1.0 / 600), preferredTimescale: 600)
                defer {
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                }
                image = try await generator.image(at: time).image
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

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension AIAnalysisService {
    enum VideoReadError: Error { case unreadable }

    func analyzeVideo(url: URL, provider: AIProvider, model: String, apiKey: String = "", mode: VideoMode = .balanced, retryRejectedModel: Bool = false,
                      guidance: String? = nil, spaceContext: String? = nil) async throws -> AnalysisResult {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else {
            try Task.checkCancellation()
            throw VideoReadError.unreadable
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let sections: [VideoSampler.Section]
        do {
            sections = try await VideoSampler.scan(asset: asset, duration: duration)
        } catch {
            try Task.checkCancellation()
            throw VideoReadError.unreadable
        }
        // The default still-image prompt asks for an exhaustive inventory. For
        // four-frame sheets, focus on the action and preserve custom guidance.
        let videoGuidance = guidance?.isEmpty == false ? guidance : """
        Describe one interaction or scene in at most three short sentences. Name the
        relevant controls, subjects and transitions. Avoid repeating static details.
        """
        var moments = [VideoMoment]()
        var patterns = [String: [Double]]()
        let cloud = provider.requiresAPIKey
        let checkpoint = cloud && mode != .local ? try? VideoCheckpoint(
            url: url, provider: provider.rawValue, model: model, guidance: videoGuidance ?? "", context: spaceContext
        ) : nil
        let charge = checkpoint.map { VideoCharge(fingerprint: $0.fingerprint, mode: mode) }
        var canLabel = cloud ? checkpoint != nil : (provider != .appleIntelligence || appleIntelligenceAvailability == .ready)
        if mode == .local && provider != .appleIntelligence { canLabel = false }
        let limit = cloud ? mode.requestLimit : 16
        var labeled = false
        var failure: Error?
        // Preserve the fine sampling grid for OCR and cached results. Distribute
        // new label requests among distinct transitions, strongest first.
        var targets = [Double]()
        for candidate in sections.sorted(by: { $0.priority < $1.priority }) {
            if targets.count >= limit { break }
            let spacing = min(12, max(1, duration / 10))
            if candidate.start > 0 && duration - candidate.start < spacing * 0.6 { continue }
            if targets.allSatisfy({ abs(candidate.start - $0) >= spacing }) { targets.append(candidate.start) }
        }
        var previousAction: String?
        var recognized = [(pixels: [UInt8], lines: [String])]()
        for (index, section) in sections.enumerated() {
            try Task.checkCancellation()
            let end = index + 1 < sections.count ? sections[index + 1].start : duration
            guard let sheet = try? await VideoSampler.sheet(generator: generator, section: section, end: end) else {
                try Task.checkCancellation()
                throw VideoReadError.unreadable
            }
            let pixels = VideoSampler.thumbnail(sheet)
            let lines: [String]
            if let pixels, let match = recognized.first(where: { VideoSampler.difference($0.pixels, pixels) < 0.001 }) {
                lines = match.lines
            } else {
                lines = VideoSampler.recognizedLines(sheet)
                if let pixels { recognized.append((pixels, lines)) }
            }
            if section.isCut { previousAction = nil }
            var label = checkpoint?.read(section)
            if label == nil, canLabel, targets.contains(section.start) {
                var context = [spaceContext, VideoSampler.instructions].compactMap { $0 }.joined(separator: "\n")
                if let previousAction {
                    context += "\nReuse the previous title for steps within the same task: \(String(previousAction.prefix(80)).debugDescription)"
                }
                do {
                    try Task.checkCancellation()
                    label = try await VideoCharge.$current.withValue(charge) {
                        #if os(macOS)
                        let result = try await analyze(image: NSImage(cgImage: sheet, size: .zero), provider: provider,
                                                       model: model, guidance: videoGuidance, spaceContext: context)
                        #else
                        let result = try await analyze(image: UIImage(cgImage: sheet), provider: provider, model: model,
                                                       apiKey: apiKey, guidance: videoGuidance, spaceContext: context)
                        #endif
                        let title = result.imageSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { throw VideoReadError.unreadable }
                        return VideoLabel(title: title, detail: result.imageContext, patterns: result.patterns)
                    }
                    if let label { try checkpoint?.save(label, for: section) }
                } catch {
                    try Task.checkCancellation()
                    if let failure = error as? AnalysisError, case .apiError(let status, _, _) = failure,
                       retryRejectedModel, !labeled, status == 400 || status == 404 {
                        throw failure
                    }
                    if provider != .appleIntelligence && (error is AnalysisError || error is URLError) {
                        failure = error
                    }
                    // Stop sending this recording. Keep reading successful checkpoints and local text.
                    canLabel = false
                }
            }
            try Task.checkCancellation()
            if let label { labeled = true; previousAction = label.title }
            for pattern in label?.patterns ?? [] {
                patterns[pattern.name, default: []].append(pattern.confidence)
            }
            let fallback = section.isCut || index == 0 ? "Scene" : "Interaction"
            let title = label?.title ?? "\(fallback) \(index + 1)"
            let terms = (label?.patterns.map(\.name) ?? []) + lines
            let moment = VideoMoment(seconds: section.start, title: title, detail: label?.detail ?? "",
                                     keywords: terms.joined(separator: " "))
            VideoSampler.append(moment, isCut: section.isCut, to: &moments)
        }
        guard !moments.isEmpty else { throw VideoReadError.unreadable }
        // Report a provider that never answered, so the video can be retried instead of looking finished.
        if !labeled, let failure { throw failure }
        let result = Self.mergeFrameResults(allPatterns: patterns, contexts: moments.compactMap { $0.detail.isEmpty ? nil : $0.detail },
                                            summaries: moments.map(\.title), provider: labeled ? provider.rawValue : "local",
                                            model: labeled ? model : "Vision")
        result.moments = moments
        return result
    }
}
