import UniformTypeIdentifiers
import ImageIO
import SwiftUI

/// Decode one frame at a time away from the UI, without expanding an entire GIF into memory.
actor GIFDecoder {
    private let source: CGImageSource
    private let count: Int
    private var index = 0

    init?(url: URL) async {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 1 else { return nil }
        self.source = source
        count = CGImageSourceGetCount(source)
    }

    func next(maxPixels: Int) -> (CGImage, Duration)? {
        guard !Task.isCancelled else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
        else { return nil }
        index = (index + 1) % count
        return (frame, .seconds(delay < 0.011 ? 0.1 : delay))
    }
}

/// Keep the poster mounted for layout, transitions and gestures. Hide it behind transparent frames.
private struct GIFPlayback: ViewModifier {
    let url: URL?
    let preview: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @State private var frame: CGImage?

    func body(content: Content) -> some View {
        let activeURL = scenePhase == .active && !(preview && reduceMotion) ? url : nil
        content
            .opacity(frame == nil ? 1 : 0)
            .overlay {
                GeometryReader { geometry in
                    if let frame {
                        Image(decorative: frame, scale: scale)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                            .clipped()
                    }
                    Color.clear.task(id: activeURL) {
                        frame = nil
                        guard let activeURL else { return }
                        if preview {
                            do { try await Task.sleep(for: .milliseconds(200)) }
                            catch { return }
                            guard ICloudFile.downloadState(of: activeURL, isUsingiCloud: true) == .downloaded else { return }
                        }
                        guard let decoder = await GIFDecoder(url: activeURL) else { return }
                        let size = geometry.size
                        let limit = preview ? Int(max(size.width, size.height) * scale) : 4096
                        while !Task.isCancelled {
                            let start = ContinuousClock.now
                            guard let (image, delay) = await decoder.next(maxPixels: max(1, limit)),
                                  !Task.isCancelled else { return }
                            frame = image
                            do { try await Task.sleep(until: start + delay, clock: .continuous) }
                            catch { return }
                        }
                    }
                }
                .allowsHitTesting(false)
            }
    }
}

extension View {
    @ViewBuilder
    func gifPlayback(_ url: URL?, preview: Bool = false) -> some View {
        if let url {
            modifier(GIFPlayback(url: url, preview: preview)).id(url)
        } else {
            self
        }
    }
}

extension NSItemProvider {
    @MainActor
    func loadGIFData() async -> Data? {
        await withCheckedContinuation { continuation in
            _ = loadDataRepresentation(for: .gif) { data, _ in
                continuation.resume(returning: data?.isGIF == true ? data : nil)
            }
        }
    }
}
