import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import Snapwell

private final class FixtureBundleMarker {}

@Suite("Shared sidecar compatibility")
struct SharedSidecarTests {
    @Test func bothPlatformsReadAndPreserveTheSameSidecar() throws {
        let url = try #require(Bundle(for: FixtureBundleMarker.self).url(forResource: "sidecar", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let metadata = try decoder.decode(SidecarMetadata.self, from: data)
        #expect(metadata.id == "shared-video")
        #expect(metadata.type == "video")
        #expect(metadata.duration == 1)
        #expect(metadata.normalizedSpaceIDs == ["inspiration", "work"])
        #expect(metadata.patterns?.first?.confidence == 0.9)
        #expect(metadata.embeddedVideoMetadata == ["title": ["  Original title  "], "keywords": ["Sample, Video"]])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let actual = try #require(JSONSerialization.jsonObject(with: encoder.encode(metadata)) as? NSDictionary)
        let expected = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        #expect(actual == expected)
    }

    @Test func bothPlatformsPreserveSpacesAndGuidance() throws {
        let url = try #require(Bundle(for: FixtureBundleMarker.self).url(forResource: "spaces", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(SidecarSpacesFile.self, from: data)
        #expect(file.spaces.first?.id == "inspiration")
        #expect(file.spaces.first?.hideFromAllMedia == true)
        #expect(file.spaces.first?.useCustomPrompt == true)
        #expect(file.spaces.first?.symbolName == "sparkles")
        #expect(file.spaces.first?.isSymbolManuallySelected == true)
        #expect(file.useAllSpaceGuidance)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let actual = try #require(JSONSerialization.jsonObject(with: encoder.encode(file)) as? NSDictionary)
        let expected = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        #expect(actual == expected)
    }

    @Test func hostedTestsUseIsolatedStorageAndCredentials() throws {
        #expect(AutomationEnvironment.isEnabled)
        #expect(!AutomationEnvironment.usesFixtureProviders)
        #expect(Bundle.main.bundleIdentifier == "co.snapwell.automation")
        #expect(AutomationEnvironment.rootURL.pathComponents.contains("SnapwellAutomation"))
        let service = "isolation-" + UUID().uuidString
        try KeychainService.set(key: "test-only", forService: service)
        #expect(AutomationEnvironment.key(service) == "test-only")
        try KeychainService.delete(service: service)
        #expect(try KeychainService.get(service: service) == nil)
    }

    @Test func uiFixturesHaveOpaqueColoredMediaAndJPEGThumbnails() throws {
        for (red, green, blue) in [(UInt8(255), UInt8(149), UInt8(0)), (UInt8(0), UInt8(122), UInt8(255))] {
            let fixture = try AutomationFixtures.imageData(red: red, green: green, blue: blue)
            for (data, type) in [(fixture.png, UTType.png), (fixture.jpeg, UTType.jpeg)] {
                let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                #expect(CGImageSourceGetType(source) as String? == type.identifier)
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                #expect(image.width == 320)
                #expect(image.height == 240)
                var pixel = [UInt8](repeating: 0, count: 4)
                let drawn = pixel.withUnsafeMutableBytes { bytes in
                    guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                  bitsPerComponent: 8, bytesPerRow: 4,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                    else { return false }
                    context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    return true
                }
                #expect(drawn)
                #expect(pixel[3] == 255)
                #expect(abs(Int(pixel[0]) - Int(red)) <= 4)
                #expect(abs(Int(pixel[1]) - Int(green)) <= 4)
                #expect(abs(Int(pixel[2]) - Int(blue)) <= 4)
            }
        }
    }

}

enum GIFFixture {
    // One red pixel for 80 ms, then one blue pixel for 160 ms.
    static let data = Data(base64Encoded: "R0lGODlhAQABAIAAAP8AAAAA/yH5BAAIAAAALAAAAAABAAEAAAICRAEAIfkEABAAAAAsAAAAAAEAAQAAAgJMAQA7")!
}

@Suite("GIF playback")
struct GIFPlaybackTests {
    @Test("An existing GIF loops with its original delays and distinct frames")
    func existingOriginal() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).GIF")
        try GIFFixture.data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = await GIFDecoder(url: url)
        let decoder = try #require(source)
        var pixels: [Data] = []
        for delay in [80, 160, 80] {
            let frame = await decoder.next(maxPixels: 32)
            let (image, duration) = try #require(frame)
            #expect(duration == .milliseconds(delay))
            pixels.append(try #require(image.dataProvider?.data) as Data)
        }
        #expect(pixels[0] != pixels[1])
        #expect(pixels[0] == pixels[2])
    }
}

@Suite("Library download priorities")
struct LibraryDownloadTests {
    private func waitForRequests(_ count: Int, _ spy: SpyDownloadRequester) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while spy.requestedURLs.count < count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(spy.requestedURLs.count >= count)
    }

    @Test("Visible cards bypass four slow transfers and keep the fullscreen pause")
    func visiblePriority() async throws {
        let spy = SpyDownloadRequester()
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        let card = root.appendingPathComponent("card.jpg")
        let requester = DownloadRequester(
            cloudState: { _ in spy.requestedURLs.contains(card) ? .downloaded : .downloading },
            keepsThumbnails: { true }, request: spy.requestDownload
        )
        requester.enqueueDownloads((0..<10).map { root.appendingPathComponent("\($0).jpg") }, kind: .thumbnail)
        try await waitForRequests(4, spy)
        requester.beginForegroundTransfer()
        requester.enqueueDownloads([card], kind: .thumbnail)
        requester.beginVisibleThumbnail(card)
        defer { requester.endVisibleThumbnail(card) }
        try await Task.sleep(for: .milliseconds(350))
        #expect(spy.requestedURLs.count == 4)
        requester.endForegroundTransfer()
        try await waitForRequests(5, spy)
        #expect(spy.requestedURLs[4] == card)
    }

    @Test("With retention off, only still-visible previews are requested")
    func onDemand() async throws {
        let spy = SpyDownloadRequester()
        let requester = DownloadRequester(
            cloudState: { spy.requestedURLs.contains($0) ? .downloaded : .downloading },
            keepsThumbnails: { false }, keepsOriginals: { false }, request: spy.requestDownload
        )
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        let first = root.appendingPathComponent("first.jpg")
        let second = root.appendingPathComponent("second.jpg")
        requester.beginForegroundTransfer()
        requester.enqueueDownloads([root.appendingPathComponent("offscreen.jpg")], kind: .thumbnail)
        requester.enqueueDownloads([root.appendingPathComponent("original.png")], kind: .original)
        requester.beginVisibleThumbnail(first)
        requester.endVisibleThumbnail(first)
        requester.beginVisibleThumbnail(second)
        requester.beginVisibleThumbnail(second)
        requester.endVisibleThumbnail(second)
        defer { requester.endVisibleThumbnail(second) }
        requester.endForegroundTransfer()
        try await waitForRequests(1, spy)
        try await Task.sleep(for: .milliseconds(350))
        #expect(spy.requestedURLs == [second])
    }

    @Test("An on-demand thumbnail can retry after the request cooldown")
    func retryVisible() async throws {
        let spy = SpyDownloadRequester()
        let requester = DownloadRequester(
            now: { Date(timeIntervalSince1970: spy.requestedURLs.isEmpty ? 0 : 61) },
            cloudState: { _ in spy.requestedURLs.count >= 2 ? .downloaded : .downloading },
            keepsThumbnails: { false }, request: spy.requestDownload
        )
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("retry.jpg").standardizedFileURL
        requester.beginVisibleThumbnail(url)
        defer { requester.endVisibleThumbnail(url) }
        try await waitForRequests(2, spy)
        #expect(spy.requestedURLs == [url, url])
    }

    @Test("Show storage estimates only for complete, nonempty file sizes")
    func sizes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(repeating: 1, count: 100).write(to: dir.appendingPathComponent("one.jpg"))
        try Data(repeating: 2, count: 50).write(to: dir.appendingPathComponent(".two.jpg.icloud"))
        let partial = try #require(LibraryFileSizes(ContainerScanner.scanThumbnails(dir)))
        #expect(partial.estimatedBytes == nil)
        #expect(partial.remote == 1)
        try Data(repeating: 3, count: 200).write(to: dir.appendingPathComponent("two.jpg"))
        let complete = try #require(LibraryFileSizes(ContainerScanner.scanThumbnails(dir)))
        #expect(complete.estimatedBytes == 300)
        try Data().write(to: dir.appendingPathComponent("empty.jpg"))
        let invalid = try #require(LibraryFileSizes(ContainerScanner.scanThumbnails(dir)))
        #expect(invalid.estimatedBytes == nil)
        #expect(LibraryFileSizes([:])?.estimatedBytes == nil)
        #expect(LibraryFileSizes(nil) == nil)
    }
}
