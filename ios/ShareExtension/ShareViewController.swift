import AVFoundation
import UIKit
import UniformTypeIdentifiers
import os.log

private let log = Logger(subsystem: "co.snapwell.app.ShareExtension", category: "Share")

class ShareViewController: UIViewController {

    private let appGroupID = "group.co.snapwell"

    private var statusLabel: UILabel!
    private var spinner: UIActivityIndicatorView!
    private var iconLabel: UILabel!
    private var card: UIView!

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        processShareInput()
    }

    // MARK: - UI

    private func setupUI() {
        view.backgroundColor = UIColor.black.withAlphaComponent(0.5)

        card = UIView()
        card.backgroundColor = UIColor.systemBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        iconLabel = UILabel()
        iconLabel.text = "⊞"
        iconLabel.font = .systemFont(ofSize: 32, weight: .medium)
        iconLabel.textAlignment = .center
        iconLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iconLabel)

        spinner = UIActivityIndicatorView(style: .medium)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        card.addSubview(spinner)

        statusLabel = UILabel()
        statusLabel.text = "Saving to Snapwell…"
        statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
        statusLabel.textColor = .label
        statusLabel.textAlignment = .center
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 220),

            iconLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            iconLabel.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            spinner.topAnchor.constraint(equalTo: iconLabel.bottomAnchor, constant: 16),
            spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),

            statusLabel.topAnchor.constraint(equalTo: spinner.bottomAnchor, constant: 12),
            statusLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            statusLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -24),
        ])
    }

    // MARK: - Process Shared Input

    private struct ShareError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func processShareInput() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            completeWithError("Nothing to save")
            return
        }

        let providers = items.flatMap { $0.attachments ?? [] }
        log.info("[\(providers.count)] provider(s)")
        for (i, provider) in providers.enumerated() {
            log.info("  [\(i)] \(provider.registeredTypeIdentifiers.joined(separator: ", "))")
        }
        Task { await save(providers) }
    }

    /// Saves every shared photo and video. Links are only followed when there is no media,
    /// because apps attach a link to the same content beside it.
    private func save(_ providers: [NSItemProvider]) async {
        let media = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
        }
        var saved = 0
        var failures: [Error] = []

        if !media.isEmpty {
            let page = await webLinks(in: providers).first
            for (index, provider) in media.enumerated() {
                if media.count > 1 { statusLabel.text = "Saving \(index + 1) of \(media.count)…" }
                do {
                    try await saveMedia(from: provider, sourceURL: page)
                    saved += 1
                } catch {
                    failures.append(error)
                }
            }
        } else {
            let links = await webLinks(in: providers)
            guard !links.isEmpty else {
                completeWithError("This content doesn't contain an image, video, or link")
                return
            }
            for link in links {
                do {
                    try await saveLink(link)
                    saved += 1
                } catch {
                    failures.append(error)
                }
            }
        }

        for error in failures { log.error("Couldn't save: \(error.localizedDescription)") }
        if saved == 0 {
            completeWithError(failures.first?.localizedDescription ?? "Nothing to save")
        } else {
            completeWithSuccess(saved: saved, failed: failures.count)
        }
    }

    // MARK: - Links

    /// Shared URLs, or the first link in shared text (Pinterest and some other apps).
    private func webLinks(in providers: [NSItemProvider]) async -> [URL] {
        var links: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let link: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            if let link, isWebLink(link), !links.contains(link) { links.append(link) }
        }
        guard links.isEmpty else { return links }

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let text: String? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
            }
            guard let text, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { continue }
            let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            if let link = matches.lazy.compactMap(\.url).first(where: isWebLink) { return [link] }
        }
        return []
    }

    private func isWebLink(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    // MARK: - Media

    private func saveMedia(from provider: NSItemProvider, sourceURL: URL?) async throws {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            // A provider can offer a still beside an animated GIF, so ask for the GIF first.
            let subtypes: [UTType] = [.image, .jpeg, .png, .webP, .heic]
            for type in [.gif] + subtypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                guard let data = await loadData(from: provider, type: type) else { continue }
                if OriginalImage(data) != nil || UIImage(data: data) != nil {
                    try await saveImage(data, sourceURL: sourceURL)
                    return
                }
                // Some apps (e.g. X/Twitter) wrap image data in a binary plist
                if data.prefix(8) == Data("bplist00".utf8), let image = unarchiveImage(from: data)?.pngData() {
                    try await saveImage(image, sourceURL: sourceURL)
                    return
                }
                if let image = extractEmbeddedImage(from: data)?.pngData() {
                    try await saveImage(image, sourceURL: sourceURL)
                    return
                }
            }
            if let image = await loadImageObject(from: provider)?.pngData() {
                try await saveImage(image, sourceURL: sourceURL)
                return
            }
            throw ShareError("Couldn't read the image data")
        }

        let registeredExtension = provider.registeredTypeIdentifiers
            .compactMap { UTType($0) }
            .first { $0.conforms(to: .movie) }?
            .preferredFilenameExtension
        let video: URL? = await withCheckedContinuation { continuation in
            // The provided file is deleted when this callback returns.
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { source, _ in
                continuation.resume(returning: source.flatMap {
                    Self.stageVideo($0, move: false, fallbackExtension: registeredExtension)
                })
            }
        }
        guard let video else { throw ShareError("Couldn't read the video") }
        try await saveVideo(video, sourceURL: sourceURL)
    }

    private func loadData(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func loadImageObject(from provider: NSItemProvider) async -> UIImage? {
        if provider.canLoadObject(ofClass: UIImage.self) {
            let image: UIImage? = await withCheckedContinuation { continuation in
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    continuation.resume(returning: object as? UIImage)
                }
            }
            if let image { return image }
        }
        return await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                var image: UIImage?
                if let data = item as? Data {
                    image = UIImage(data: data)
                } else if let url = item as? URL, url.isFileURL {
                    image = UIImage(contentsOfFile: url.path)
                } else {
                    image = item as? UIImage
                }
                continuation.resume(returning: image)
            }
        }
    }

    /// Puts a video in the extension's temporary folder under an extension the apps can open.
    private nonisolated static func stageVideo(_ source: URL, move: Bool, fallbackExtension: String?) -> URL? {
        let candidates = [source.pathExtension.lowercased(), fallbackExtension?.lowercased() ?? "", "mp4"]
        guard let ext = candidates.first(where: MediaFormats.videos.contains) else { return nil }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        do {
            if move {
                try FileManager.default.moveItem(at: source, to: destination)
            } else {
                try FileManager.default.copyItem(at: source, to: destination)
            }
            return destination
        } catch {
            return nil
        }
    }

    // MARK: - Binary Plist / Embedded Image Parsing

    private func unarchiveImage(from data: Data) -> UIImage? {
        if let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: data) {
            return image
        }
        if let imageData = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSData.self, from: data) {
            return UIImage(data: imageData as Data)
        }
        if let url = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSURL.self, from: data),
           let fileURL = url as URL?,
           fileURL.isFileURL,
           let imageData = try? Data(contentsOf: fileURL) {
            return UIImage(data: imageData)
        }
        return nil
    }

    private func extractEmbeddedImage(from data: Data) -> UIImage? {
        let bytes = [UInt8](data)
        // JPEG: FF D8 FF
        if let offset = findSignature([0xFF, 0xD8, 0xFF], in: bytes) {
            let subdata = data.subdata(in: offset..<data.count)
            if let image = UIImage(data: subdata) { return image }
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if let offset = findSignature([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], in: bytes) {
            let subdata = data.subdata(in: offset..<data.count)
            if let image = UIImage(data: subdata) { return image }
        }
        return nil
    }

    private func findSignature(_ signature: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= signature.count else { return nil }
        outer: for i in 0...(bytes.count - signature.count) {
            for j in 0..<signature.count {
                if bytes[i + j] != signature[j] { continue outer }
            }
            return i
        }
        return nil
    }

    // MARK: - URL-based Loading

    private func saveLink(_ link: URL) async throws {
        log.info("URL: \(link.absoluteString)")
        guard !TwitterVideoService.isTwitterURL(link) else {
            statusLabel.text = "Downloading from X…"
            switch try await TwitterVideoService.extractMediaURL(from: link) {
            case .video(let url):
                try await saveDownloadedVideo(download(url), type: nil, sourceURL: link)
            case .image(let url):
                let (file, _) = try await download(url)
                defer { try? FileManager.default.removeItem(at: file) }
                try await saveImage(Data(contentsOf: file), sourceURL: link)
            }
            return
        }

        statusLabel.text = "Fetching page…"
        var next = link
        // A page can name another page as its image. Follow a few, then stop.
        for _ in 0..<3 {
            let (file, type) = try await download(next)
            if type?.conforms(to: .movie) == true {
                try await saveDownloadedVideo((file, type), type: type, sourceURL: link)
                return
            }
            defer { try? FileManager.default.removeItem(at: file) }
            let data = try Data(contentsOf: file)
            if OriginalImage(data) != nil || UIImage(data: data) != nil {
                try await saveImage(data, sourceURL: link)
                return
            }
            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { break }
            if let image = extractOGImage(from: html, pageURL: next) {
                log.info("Found og:image: \(image.absoluteString.prefix(80))")
                next = image
            } else if let image = await extractLargestImage(from: html, pageURL: next) {
                log.info("Found largest image: \(image.absoluteString.prefix(80))")
                next = image
            } else {
                break
            }
        }
        throw ShareError("This link doesn't contain an image")
    }

    private func download(_ url: URL) async throws -> (file: URL, type: UTType?) {
        let (file, response) = try await URLSession.shared.download(from: url)
        let http = response as? HTTPURLResponse
        log.info("fetch: HTTP \(http?.statusCode ?? 0), type=\(response.mimeType ?? "?")")
        if let http, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: file)
            throw ShareError("The link couldn't be opened (HTTP \(http.statusCode))")
        }
        return (file, response.mimeType.flatMap { UTType(mimeType: $0) })
    }

    private func saveDownloadedVideo(_ downloaded: (file: URL, type: UTType?), type: UTType?, sourceURL: URL) async throws {
        guard let video = Self.stageVideo(
            downloaded.file, move: true, fallbackExtension: type?.preferredFilenameExtension
        ) else { throw ShareError("Couldn't save the video") }
        try await saveVideo(video, sourceURL: sourceURL)
    }

    private func extractOGImage(from html: String, pageURL: URL) -> URL? {
        let pattern = #"<meta[^>]*property\s*=\s*"og:image"[^>]*content\s*=\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            let altPattern = #"<meta[^>]*content\s*=\s*"([^"]+)"[^>]*property\s*=\s*"og:image""#
            guard let altRegex = try? NSRegularExpression(pattern: altPattern, options: .caseInsensitive),
                  let altMatch = altRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let altRange = Range(altMatch.range(at: 1), in: html) else {
                return nil
            }
            return linkedImage(String(html[altRange]), on: pageURL)
        }
        return linkedImage(String(html[range]), on: pageURL)
    }

    private func linkedImage(_ address: String, on pageURL: URL) -> URL? {
        URL(string: address.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: pageURL)?.absoluteURL
    }

    /// Scans HTML for all `<img>` tags, scores them by size, and returns the URL of the largest.
    private func extractLargestImage(from html: String, pageURL: URL) async -> URL? {
        // Match all <img ...> tags
        guard let imgRegex = try? NSRegularExpression(
            pattern: #"<img\s[^>]*>"#,
            options: .caseInsensitive
        ) else { return nil }

        let matches = imgRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        guard !matches.isEmpty else { return nil }

        log.info("extractLargestImage: found \(matches.count) <img> tags")

        struct ImageCandidate {
            let url: URL
            let score: Int // pixel area, or 0 if unknown
        }

        let srcPattern = try? NSRegularExpression(
            pattern: #"src\s*=\s*"([^"]+)""#, options: .caseInsensitive)
        let widthPattern = try? NSRegularExpression(
            pattern: #"width\s*=\s*"(\d+)""#, options: .caseInsensitive)
        let heightPattern = try? NSRegularExpression(
            pattern: #"height\s*=\s*"(\d+)""#, options: .caseInsensitive)
        let srcsetPattern = try? NSRegularExpression(
            pattern: #"srcset\s*=\s*"([^"]+)""#, options: .caseInsensitive)

        let trackerNames: Set<String> = [
            "pixel", "spacer", "blank", "1x1", "tracking", "beacon", "clear"
        ]

        var candidates: [ImageCandidate] = []

        for match in matches {
            guard let tagRange = Range(match.range, in: html) else { continue }
            let tag = String(html[tagRange])
            let tagNS = tag as NSString
            let tagFullRange = NSRange(location: 0, length: tagNS.length)

            // Extract src (required)
            guard let srcMatch = srcPattern?.firstMatch(in: tag, range: tagFullRange),
                  let srcRange = Range(srcMatch.range(at: 1), in: tag) else { continue }
            let src = String(tag[srcRange])

            // Filter out data URIs and SVGs
            if src.hasPrefix("data:") { continue }
            if src.hasSuffix(".svg") || src.contains(".svg?") { continue }

            // Resolve relative URL
            guard let resolved = URL(string: src, relativeTo: pageURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }

            // Filter known trackers by filename
            let filename = resolved.lastPathComponent.lowercased()
            if trackerNames.contains(where: { filename.contains($0) }) { continue }

            // Extract width and height
            var width: Int?
            var height: Int?

            if let wMatch = widthPattern?.firstMatch(in: tag, range: tagFullRange),
               let wRange = Range(wMatch.range(at: 1), in: tag) {
                width = Int(tag[wRange])
            }
            if let hMatch = heightPattern?.firstMatch(in: tag, range: tagFullRange),
               let hRange = Range(hMatch.range(at: 1), in: tag) {
                height = Int(tag[hRange])
            }

            // Filter tiny images (both dimensions specified and both < 50px)
            if let w = width, let h = height, w < 50 && h < 50 { continue }

            // Compute score from explicit dimensions
            var score = 0
            if let w = width, let h = height {
                score = w * h
            } else if let w = width {
                score = w * w // rough estimate
            } else if let h = height {
                score = h * h
            }

            // Try srcset for size hints if no dimensions
            if score == 0, let srcsetMatch = srcsetPattern?.firstMatch(in: tag, range: tagFullRange),
               let srcsetRange = Range(srcsetMatch.range(at: 1), in: tag) {
                let srcset = String(tag[srcsetRange])
                // Parse entries like "image.jpg 800w" or "image.jpg 2x"
                let entries = srcset.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                var bestW = 0
                for entry in entries {
                    let parts = entry.split(separator: " ")
                    if parts.count >= 2, let descriptor = parts.last {
                        if descriptor.hasSuffix("w"), let w = Int(descriptor.dropLast()) {
                            bestW = max(bestW, w)
                        }
                    }
                }
                if bestW > 0 {
                    score = bestW * bestW
                }
            }

            candidates.append(ImageCandidate(url: resolved, score: score))
        }

        guard !candidates.isEmpty else { return nil }

        // Sort by score descending
        candidates.sort { $0.score > $1.score }

        log.info("extractLargestImage: \(candidates.count) candidates, top score=\(candidates[0].score)")

        // If the top candidate has a known size, use it directly
        if candidates[0].score > 0 {
            return candidates[0].url
        }

        // All candidates have unknown size — use HEAD requests to pick by Content-Length
        let topCandidates = Array(candidates.prefix(5))
        var bestURL = topCandidates[0].url
        var bestLength: Int64 = 0

        await withTaskGroup(of: (URL, Int64).self) { group in
            for candidate in topCandidates {
                let url = candidate.url
                group.addTask {
                    var request = URLRequest(url: url)
                    request.httpMethod = "HEAD"
                    request.timeoutInterval = 5
                    let response = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
                    return (url, response?.value(forHTTPHeaderField: "Content-Length").flatMap { Int64($0) } ?? 0)
                }
            }
            for await (url, length) in group where length > bestLength {
                bestLength = length
                bestURL = url
            }
        }
        log.info("extractLargestImage: HEAD tiebreak chose \(bestURL.absoluteString.prefix(80)), \(bestLength)b")
        return bestURL
    }

    // MARK: - Save to App Group Shared Container

    private func pendingDirectory() throws -> URL {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw ShareError("App Group not available")
        }
        return container.appendingPathComponent("pending", isDirectory: true)
    }

    private nonisolated static func makeID(prefix: String) -> String {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let chars = "abcdefghijklmnopqrstuvwxyz0123456789"
        return "\(prefix)_\(timestamp)_\(String((0..<7).map { _ in chars.randomElement()! }))"
    }

    /// Keeps the original file when the apps can open it, and converts anything else to PNG.
    private func saveImage(_ data: Data, sourceURL: URL?) async throws {
        let pendingDir = try pendingDirectory()
        try await Task.detached(priority: .userInitiated) {
            let media: Data
            let ext: String
            let size: (width: Int, height: Int)
            if let original = OriginalImage(data) {
                (media, ext, size) = (data, original.fileExtension, (original.width, original.height))
            } else if let image = UIImage(data: data), let png = image.pngData() {
                (media, ext) = (png, "png")
                size = (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
            } else {
                throw ShareError("Couldn't process the image")
            }
            let id = Self.makeID(prefix: "img")
            let sidecar = ShareSidecarMetadata(
                id: id, type: "image", width: size.width, height: size.height, createdAt: Date(), duration: nil,
                embeddedVideoMetadata: nil, sourceURL: sourceURL?.absoluteString
            )
            do {
                try ShareStagingStore.stage(
                    media: media, sidecar: sidecar.encoded(), id: id, mediaExtension: ext, in: pendingDir)
            } catch {
                throw ShareError("Couldn't save the image")
            }
        }.value
    }

    /// Takes over `videoURL`, a file in the extension's temporary folder.
    private func saveVideo(_ videoURL: URL, sourceURL: URL?) async throws {
        defer { try? FileManager.default.removeItem(at: videoURL) }
        let pendingDir = try pendingDirectory()

        let asset = AVURLAsset(url: videoURL)
        var width = 0
        var height = 0
        var duration: Double?
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            let size = try? await track.load(.naturalSize)
            let transform = try? await track.load(.preferredTransform)
            if let size, let transform {
                let transformed = size.applying(transform)
                width = Int(abs(transformed.width))
                height = Int(abs(transformed.height))
            }
        }
        let cmDuration = try? await asset.load(.duration)
        if let cmDuration, cmDuration.isValid && !cmDuration.isIndefinite {
            duration = CMTimeGetSeconds(cmDuration)
        }
        log.info("Video dimensions: \(width)x\(height), duration: \(duration ?? 0)s")

        let id = Self.makeID(prefix: "vid")
        let sidecar = ShareSidecarMetadata(
            id: id, type: "video", width: width, height: height, createdAt: Date(), duration: duration,
            embeddedVideoMetadata: try? await EmbeddedVideoMetadataReader.read(from: asset),
            sourceURL: sourceURL?.absoluteString
        )
        do {
            try ShareStagingStore.stage(movingFileAt: videoURL, sidecar: sidecar.encoded(), id: id, in: pendingDir)
        } catch {
            throw ShareError("Couldn't save the video")
        }
    }

    // MARK: - Completion

    private func completeWithSuccess(saved: Int, failed: Int) {
        spinner.stopAnimating()
        iconLabel.text = "✓"
        statusLabel.text = failed == 0 ? "Saved!" : "Saved \(saved); \(failed) failed"

        DispatchQueue.main.asyncAfter(deadline: .now() + (failed == 0 ? 0.6 : 2)) {
            self.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private func completeWithError(_ message: String) {
        log.error("Share failed: \(message)")
        spinner.stopAnimating()
        iconLabel.text = "✗"
        statusLabel.text = message
        statusLabel.numberOfLines = 0

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.extensionContext?.cancelRequest(
                withError: NSError(domain: "co.snapwell.share", code: 1)
            )
        }
    }
}

// MARK: - Sidecar Model (matches Mac app's MetadataSidecarService format)

private struct ShareSidecarMetadata: Encodable {
    let id: String
    let type: String
    let width: Int
    let height: Int
    let createdAt: Date
    let duration: Double?
    let embeddedVideoMetadata: EmbeddedVideoMetadata?
    let sourceURL: String?

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}
