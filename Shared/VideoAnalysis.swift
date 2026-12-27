import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// The most screens of one video that AI may look at. 0 keeps videos on this device.
enum VideoScreens {
    static let key = "videoScreens"
    static let range = 0...16
    static let standard = 4

    static var limit: Int {
        let saved = UserDefaults.standard.object(forKey: key) as? Int ?? standard
        return min(range.upperBound, max(range.lowerBound, saved))
    }
}

/// What to send to a provider in one request. Nil values use the defaults for a single image.
struct AnalysisRequest {
    let prompt: String
    let images: [String]
    var userText = "Analyze this image."
    var outputTokens: Int?
    var schema: [String: Any]?

    var openAIContent: [[String: Any]] {
        [["type": "text", "text": userText]] + images.map { image -> [String: Any] in
            ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + image]]
        }
    }

    var anthropicContent: [[String: Any]] {
        images.map { image -> [String: Any] in
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image]]
        } + [["type": "text", "text": userText]]
    }

    var geminiParts: [[String: Any]] {
        [["text": userText]] + images.map { image -> [String: Any] in
            ["inlineData": ["mimeType": "image/jpeg", "data": image]]
        }
    }
}

/// The question asked about a whole video, and how to read the answer.
enum VideoPrompt {
    static func request(images: [String], times: [Double], duration: Double,
                        guidance: String?, spaceContext: String?) -> AnalysisRequest {
        let focus = guidance?.isEmpty == false ? guidance! : AIAnalysisService.defaultGuidance
        var prompt = """
        You are an expert video analyst. You get still images from one video, in the order they appear.
        Work out what happens between them and describe the video as a whole.

        <output_format>
        Return a JSON object with this structure:
        {
          "imageContext": "Description of the whole video",
          "imageSummary": "Title of the whole video",
          "patterns": [
            {"name": "Element Name", "confidence": 0.95}
          ],
          "chapters": [
            {"image": 1, "title": "Chapter title", "detail": "What happens in it"}
          ]
        }
        </output_format>

        <rules>
        - imageSummary: 2 to 6 words that name the main subject or task of the whole video, such as "Filter search results"
        - imageContext: a detailed description, as thorough as for a single image. Open with one sentence on what the video shows and what happens in it. Then follow it from start to finish: the scenes or screens, the components in them, and every interaction, animation and transition. Write one paragraph
        - The person sees a video, not these images. Never mention the images, how many there are, or how they are arranged
        - If the images look alike, the video shows one scene that barely changes. Describe that scene once
        - chapters: start one only where the scene, subject or task clearly changes. The first starts at image 1. A video that stays on one scene or task has one chapter
        - chapters.image: the number of the first image that belongs to the chapter
        - chapters.title: 2 to 6 words that name the scene or task, different for every chapter. Never quote captions, fragments of text or button labels
        - chapters.detail: one or two sentences on what happens
        - Pattern names: 1-2 words, title case, not duplicating imageSummary. Up to 6, ordered by confidence (0.8–1.0)
        - Describe only what is visible. Do not invent gestures
        - Respond with valid JSON only — no markdown, code blocks, or explanations
        </rules>
        <analysis_focus>
        \(focus)
        </analysis_focus>
        """
        if let spaceContext, !spaceContext.isEmpty { prompt += "\n\n" + spaceContext }
        let positions = times.enumerated().map { "image \($0.offset + 1) at \(clock($0.element))" }.joined(separator: ", ")
        return AnalysisRequest(prompt: prompt, images: images,
                               userText: "Describe this video. It lasts \(clock(duration)): \(positions).",
                               outputTokens: 2400 + 200 * images.count, schema: schema)
    }

    private static func clock(_ seconds: Double) -> String {
        VideoMoment(seconds: seconds, title: "", detail: "", keywords: "").timestamp
    }

    static var schema: [String: Any] {
        var schema = AIAnalysisService.analysisJSONSchema
        var properties = schema["properties"] as? [String: Any] ?? [:]
        properties["chapters"] = [
            "type": "array",
            "items": [
                "type": "object",
                "additionalProperties": false,
                "properties": ["image": ["type": "integer"], "title": ["type": "string"], "detail": ["type": "string"]],
                "required": ["image", "title", "detail"]
            ] as [String: Any]
        ] as [String: Any]
        schema["properties"] = properties
        schema["required"] = ["imageContext", "imageSummary", "patterns", "chapters"]
        return schema
    }

    /// Chapters in time order, with the first one at the opening. Entries that make no sense are left out.
    static func chapters(in text: String, times: [Double]) -> [VideoMoment] {
        let answer = (try? JSONSerialization.jsonObject(with: AIAnalysisService.responseJSON(text))) as? [String: Any]
        var starts = [Int: VideoMoment]()
        for entry in answer?["chapters"] as? [[String: Any]] ?? [] {
            // Not every provider enforces the schema.
            let number = entry["image"] as? Int ?? (entry["image"] as? String).flatMap { Int($0) }
            let title = (entry["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (entry["detail"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let number, !title.isEmpty, number <= times.count else { continue }
            let index = max(0, number - 1)
            guard times.indices.contains(index), starts[index] == nil else { continue }
            starts[index] = VideoMoment(seconds: times[index], title: title, detail: detail.isEmpty ? title : detail, keywords: "")
        }
        var chapters = starts.sorted { $0.key < $1.key }.map(\.value)
        if let first = chapters.first {
            chapters[0] = VideoMoment(seconds: 0, title: first.title, detail: first.detail, keywords: "")
        }
        return chapters
    }
}

extension VideoSampler {
    /// Times worth showing to AI, most useful first: each distinct part of the video once it has
    /// settled, strongest changes first, then the times furthest from those already listed.
    static func keyTimes(_ sections: [Section], duration: Double) -> [Double] {
        let spacing = min(12, max(1, duration / 10))
        var starts = [Double](), times = [Double]()
        for section in sections.sorted(by: { $0.priority < $1.priority }) {
            if section.start > 0 && duration - section.start < spacing * 0.6 { continue }
            guard starts.allSatisfy({ abs(section.start - $0) >= spacing }) else { continue }
            starts.append(section.start)
            times.append(section.samples[2])
        }
        // Samples follow changes. Even steps cover long shots without any.
        var rest = sections.flatMap(\.samples) + (0..<32).map { (Double($0) + 0.5) * duration / 32 }
        while times.count < 4 * VideoScreens.range.upperBound {
            func distance(_ time: Double) -> Double { times.map { abs($0 - time) }.min() ?? .infinity }
            guard let next = rest.max(by: { distance($0) < distance($1) }), distance(next) >= 0.4 else { break }
            times.append(next)
            rest.removeAll { $0 == next }
        }
        return times
    }

    /// Up to `limit` single frames in time order. Frames that look like a neighbour are left out.
    static func keyFrames(asset: AVAsset, sections: [Section], duration: Double, limit: Int) async throws -> [(seconds: Double, image: CGImage)] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var frames: [(seconds: Double, image: CGImage, pixels: [UInt8])] = []
        for seconds in keyTimes(sections, duration: duration).prefix(max(8, 4 * limit)) where frames.count < limit {
            let index = sections.lastIndex { $0.start <= seconds } ?? 0
            let end = index + 1 < sections.count ? sections[index + 1].start : duration
            guard let image = try await frame(generator, at: seconds, from: sections[index].start, to: end),
                  let pixels = thumbnail(image) else { continue }
            let position = frames.firstIndex { $0.seconds > seconds } ?? frames.count
            let neighbours = [position - 1, position].filter(frames.indices.contains)
            guard neighbours.allSatisfy({ difference(frames[$0].pixels, pixels) >= 0.009 }) else { continue }
            frames.insert((seconds, image, pixels), at: position)
        }
        return frames.map { ($0.seconds, $0.image) }
    }

    /// The frame at a time, or the closest one in the interval. A track can start late or have gaps.
    static func frame(_ generator: AVAssetImageGenerator, at seconds: Double, from start: Double, to end: Double) async throws -> CGImage? {
        try Task.checkCancellation()
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        if let image = try? await generator.image(at: time).image { return image }
        try Task.checkCancellation()
        generator.requestedTimeToleranceBefore = CMTime(seconds: seconds - start, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: max(0, end - seconds - 1.0 / 600), preferredTimescale: 600)
        defer {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
        }
        let image = try? await generator.image(at: time).image
        try Task.checkCancellation()
        return image
    }

    static func base64JPEG(_ image: CGImage) -> String? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? (data as Data).base64EncodedString() : nil
    }

    /// Chapters start with the part of the video their first screen is from, unless AI saw an earlier
    /// screen of that part. Every part keeps its recognized text for search.
    static func moments(sections: [Section], lines: [[String]], times: [Double], chapters: [VideoMoment]) -> [VideoMoment] {
        var moments = sections.enumerated().map { index, section in
            VideoMoment(seconds: section.start,
                        title: "\(section.isCut || index == 0 ? "Scene" : "Interaction") \(index + 1)",
                        detail: "", keywords: lines[index].joined(separator: " "))
        }
        for chapter in chapters {
            let index = sections.lastIndex { $0.start <= chapter.seconds } ?? 0
            let seen = times.contains { $0 >= sections[index].start && $0 < chapter.seconds }
            if !seen, moments[index].detail.isEmpty {
                moments[index] = VideoMoment(seconds: sections[index].start, title: chapter.title,
                                             detail: chapter.detail, keywords: moments[index].keywords)
            } else {
                moments.append(chapter)
            }
        }
        return moments.sorted { $0.seconds < $1.seconds }
    }

    static func recognizedLines(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch { return [] }
        var seen = Set<String>()
        return (request.results ?? []).compactMap { observation -> String? in
            guard let match = observation.topCandidates(1).first, match.confidence >= 0.4 else { return nil }
            let line = match.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 2, seen.insert(line.lowercased()).inserted else { return nil }
            return String(line.prefix(90))
        }.prefix(24).map { $0 }
    }
}
