import Accelerate
import Combine
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Vision

/// How an image looks, measured on the device from its thumbnail.
struct ImageLook: Codable, Equatable, Sendable {
    /// Apple's description of style and composition, with a length of 1.
    let print: [Float]
    /// Share of the image in each colour, over a coarse grid of CIELAB colours.
    let colors: [Float]
    /// Mean and spread of lightness, and mean colourfulness and warmth, in CIELAB units.
    let lightness: Float
    let contrast: Float
    let colorfulness: Float
    let warmth: Float
    /// Date of the thumbnail this was measured from.
    let thumbnailDate: Date

    init?(print: [Float], image: CGImage, thumbnailDate: Date) {
        guard let pixels = Self.labPixels(of: image) else { return nil }
        let length = print.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { return nil }
        self.print = print.map { $0 / length }
        self.thumbnailDate = thumbnailDate
        colors = Self.histogram(of: pixels)

        let count = Float(pixels.count)
        let mean = pixels.reduce(0) { $0 + $1.x } / count
        lightness = mean
        contrast = (pixels.reduce(0) { $0 + ($1.x - mean) * ($1.x - mean) } / count).squareRoot()
        colorfulness = pixels.reduce(0) { $0 + ($1.y * $1.y + $1.z * $1.z).squareRoot() } / count
        warmth = pixels.reduce(0) { $0 + $1.z } / count
    }

    func printSimilarity(to other: ImageLook) -> Double {
        guard print.count == other.print.count else { return 0 }
        return Double(vDSP.dot(print, other.print))
    }

    /// 1 for the same colours and tone, 0 for nothing in common.
    func colorSimilarity(to other: ImageLook) -> Double {
        let shared = colors.count == other.colors.count ? vDSP.sum(vDSP.minimum(colors, other.colors)) : 0
        let steps = [
            (lightness - other.lightness) / 25, (contrast - other.contrast) / 12,
            (colorfulness - other.colorfulness) / 15, (warmth - other.warmth) / 15,
        ]
        let distance = steps.reduce(0) { $0 + $1 * $1 }
        return Double(0.5 * shared + 0.5 * exp(-distance / 2))
    }

    /// Such as a white screen beside a dark one.
    func clashes(with other: ImageLook) -> Bool {
        abs(lightness - other.lightness) > 25 || colorSimilarity(to: other) < 0.3
    }

    private static func labPixels(of image: CGImage) -> [SIMD3<Float>]? {
        let side = 32
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            let bounds = CGRect(x: 0, y: 0, width: side, height: side)
            context.interpolationQuality = .high
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(bounds)
            context.draw(image, in: bounds)
            return true
        }
        guard drawn else { return nil }

        func linear(_ byte: UInt8) -> Float {
            let value = Float(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        func curve(_ value: Float) -> Float { value > 0.008856 ? cbrt(value) : 7.787 * value + 16 / 116 }

        return stride(from: 0, to: bytes.count, by: 4).map { index in
            let red = linear(bytes[index]), green = linear(bytes[index + 1]), blue = linear(bytes[index + 2])
            let x: Float = curve((0.4124 * red + 0.3576 * green + 0.1805 * blue) / 0.95047)
            let y: Float = curve(0.2126 * red + 0.7152 * green + 0.0722 * blue)
            let z: Float = curve((0.0193 * red + 0.1192 * green + 0.9505 * blue) / 1.08883)
            return SIMD3(116 * y - 16, 500 * (x - y), 200 * (y - z))
        }
    }

    /// Each pixel counts towards the colours around it, so that a slightly different shade still overlaps.
    private static func histogram(of pixels: [SIMD3<Float>]) -> [Float] {
        let size = SIMD3(6, 9, 9)
        var bins = [Float](repeating: 0, count: size.x * size.y * size.z)
        let share = 1 / Float(pixels.count)
        for pixel in pixels {
            let position = SIMD3(pixel.x / 100 * 5, (pixel.y + 80) / 160 * 8, (pixel.z + 80) / 160 * 8)
                .clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(4.999, 7.999, 7.999))
            let base = position.rounded(.down)
            let fraction = position - base
            for corner in 0..<8 {
                let offset = SIMD3(corner & 1, (corner >> 1) & 1, (corner >> 2) & 1)
                var weight = share
                for axis in 0..<3 { weight *= offset[axis] == 1 ? fraction[axis] : 1 - fraction[axis] }
                let row = (Int(base.x) + offset.x) * size.y + Int(base.y) + offset.y
                bins[row * size.z + Int(base.z) + offset.z] += weight
            }
        }
        return bins
    }

    // MARK: - Storage

    private enum CodingKeys: String, CodingKey {
        case print, colors, tone, thumbnailDate
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func floats(_ key: CodingKeys) throws -> [Float] {
            let data = try container.decode(Data.self, forKey: key)
            guard data.count.isMultiple(of: MemoryLayout<Float>.stride) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Partial value")
            }
            var values = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.stride)
            _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0) }
            return values
        }
        print = try floats(.print)
        colors = try floats(.colors)
        let tone = try floats(.tone)
        guard tone.count == 4 else {
            throw DecodingError.dataCorruptedError(forKey: .tone, in: container, debugDescription: "Expected 4 values")
        }
        (lightness, contrast, colorfulness, warmth) = (tone[0], tone[1], tone[2], tone[3])
        thumbnailDate = try container.decode(Date.self, forKey: .thumbnailDate)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        func encode(_ values: [Float], forKey key: CodingKeys) throws {
            try container.encode(values.withUnsafeBytes { Data($0) }, forKey: key)
        }
        try encode(print, forKey: .print)
        try encode(colors, forKey: .colors)
        try encode([lightness, contrast, colorfulness, warmth], forKey: .tone)
        try container.encode(thumbnailDate, forKey: .thumbnailDate)
    }
}

/// Measures thumbnails that are on the device, in the background, and keeps the results in Caches.
@Observable
@MainActor
final class ImageLooks {
    static let shared = ImageLooks(fileURL: AutomationEnvironment.isEnabled ? nil : cacheURL)

    /// Changes when a round of measuring has finished.
    private(set) var revision = 0
    @ObservationIgnored private(set) var byItem: [String: ImageLook] = [:]
    @ObservationIgnored private var loading: Task<[String: ImageLook], Never>?
    @ObservationIgnored private var hasLoaded = false
    private let fileURL: URL?
    private let makePrint: @Sendable (CGImage) throws -> [Float]

    init(
        fileURL: URL?,
        makePrint: @escaping @Sendable (CGImage) throws -> [Float] = ImageLooks.visionPrint
    ) {
        self.fileURL = fileURL
        self.makePrint = makePrint
    }

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "co.snapwell", isDirectory: true)
            .appendingPathComponent("image-looks-v1.plist")
    }

    /// Reads earlier measurements. Later calls return at once.
    func load() async {
        guard !hasLoaded else { return }
        if loading == nil {
            loading = Task.detached(priority: .userInitiated) { [fileURL] in
                guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [:] }
                return (try? PropertyListDecoder().decode([String: ImageLook].self, from: data)) ?? [:]
            }
        }
        let saved = await loading?.value ?? [:]
        guard !hasLoaded else { return }
        hasLoaded = true
        loading = nil
        byItem = saved
    }

    /// Measures new and changed thumbnails and forgets items that are gone. Never starts a download.
    func update(thumbnails: [String: URL]) async {
        await load()
        let known = byItem.mapValues(\.thumbnailDate)
        let outdated = await Self.outdated(thumbnails, known: known)
        let start = Date()
        var changed = false
        var failures = 0
        for (id, url, date) in outdated {
            guard !Task.isCancelled else { break }
            switch await Self.measure(url, date: date, makePrint: makePrint) {
            case .success(let look):
                failures = 0
                byItem[id] = look
                changed = true
            case .failure(.unreadable):
                break
            case .failure(.visionUnavailable):
                failures += 1
            }
            // Vision doesn't work everywhere, such as in some simulators or while the app is in the background.
            guard failures < 3 else { break }
            // Leaves room for whatever the user is doing.
            try? await Task.sleep(for: .milliseconds(10))
        }
        if !Task.isCancelled {
            for id in byItem.keys where thumbnails[id] == nil {
                byItem[id] = nil
                changed = true
            }
        }
        guard changed else { return }
        revision += 1
        Swift.print("[ImageLooks] \(byItem.count) looks, \(outdated.count) to measure, \(Date().timeIntervalSince(start)) s")
        await Self.save(byItem, to: fileURL)
    }

    private enum MeasuringError: Error {
        case unreadable, visionUnavailable
    }

    /// Downloaded thumbnails that are new, or have changed since they were measured.
    nonisolated static func outdated(
        _ thumbnails: [String: URL], known: [String: Date]
    ) async -> [(id: String, url: URL, date: Date)] {
        thumbnails.compactMap { id, url in
            guard !Task.isCancelled, ICloudFile.downloadState(of: url, isUsingiCloud: true) == .downloaded,
                  let date = ICloudFile.modificationDate(of: url), known[id] != date else { return nil }
            return (id, url, date)
        }
    }

    private nonisolated static func measure(
        _ url: URL, date: Date, makePrint: @Sendable (CGImage) throws -> [Float]
    ) async -> Result<ImageLook, MeasuringError> {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .failure(.unreadable) }
            guard let print = try? makePrint(image) else { return .failure(.visionUnavailable) }
            guard let look = ImageLook(print: print, image: image, thumbnailDate: date) else {
                return .failure(.unreadable)
            }
            return .success(look)
        }
    }

    private nonisolated static func save(_ looks: [String: ImageLook], to fileURL: URL?) async {
        guard let fileURL else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(looks).write(to: fileURL, options: .atomic)
        } catch {
            Swift.print("[ImageLooks] Couldn't save: \(error.localizedDescription)")
        }
    }

    @Sendable nonisolated static func visionPrint(of image: CGImage) throws -> [Float] {
        let request = VNGenerateImageFeaturePrintRequest()
        // Fixed, so that saved measurements stay comparable after a system update.
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFit
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let result = request.results?.first, result.elementType == .float else {
            throw CocoaError(.featureUnsupported)
        }
        var values = [Float](repeating: 0, count: result.elementCount)
        _ = values.withUnsafeMutableBytes { result.data.copyBytes(to: $0) }
        return values
    }
}

private struct ImageLooksUpdater: ViewModifier {
    let searchService: SearchIndexService
    @State private var arrivals = 0

    private struct Request: Equatable {
        let indexGeneration: Int
        let arrivals: Int
    }

    #if os(macOS)
    private let thumbnailsArrived = Notification.Name.thumbnailsRegenerated
    #else
    private let thumbnailsArrived = Notification.Name.libraryThumbnailsAvailable
    #endif

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: thumbnailsArrived).receive(on: RunLoop.main)) { _ in
                arrivals += 1
            }
            .task(
                id: Request(indexGeneration: searchService.generation, arrivals: arrivals), priority: .utility
            ) {
                // Lets launch finish, and gathers changes that come close together.
                try? await Task.sleep(for: .seconds(2))
                let allIDs = searchService.itemIDs
                guard !Task.isCancelled, !allIDs.isEmpty else { return }
                #if os(macOS)
                let folder = MediaStorageService.shared.thumbnailDir
                #else
                guard let folder = FileSystemManager.shared?.thumbnailsDir else { return }
                #endif
                func thumbnails(_ ids: some Sequence<String>) -> [String: URL] {
                    Dictionary(uniqueKeysWithValues: ids.map { ($0, folder.appendingPathComponent("\($0).jpg")) })
                }
                // Colors come first, because they are quick and every item has them.
                await ImagePalettes.shared.update(thumbnails: thumbnails(allIDs))
                let describedIDs = searchService.traits.byItem.keys
                guard !Task.isCancelled, !describedIDs.isEmpty else { return }
                await ImageLooks.shared.update(thumbnails: thumbnails(describedIDs))
            }
    }
}

extension View {
    /// Keeps `ImagePalettes` up to date with the library, and `ImageLooks` with its described items.
    func updatesImageLooks(for searchService: SearchIndexService) -> some View {
        modifier(ImageLooksUpdater(searchService: searchService))
    }
}
