import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Snapwell

@Suite("Image palettes")
@MainActor
struct ImagePaletteTests {
    private typealias Fill = (color: (UInt8, UInt8, UInt8), count: Int)

    private func palette(_ fills: Fill...) throws -> ImagePalette {
        var pixels: [UInt8] = []
        for fill in fills {
            for _ in 0..<fill.count { pixels += [fill.color.0, fill.color.1, fill.color.2, 255] }
        }
        return try #require(ImagePalette(rgba: pixels))
    }

    private func image(_ stripes: [(CGFloat, CGFloat, CGFloat)]) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let width = 200 / CGFloat(stripes.count)
        for (index, stripe) in stripes.enumerated() {
            context.setFillColor(red: stripe.0, green: stripe.1, blue: stripe.2, alpha: 1)
            context.fill(CGRect(x: CGFloat(index) * width, y: 0, width: width, height: 100))
        }
        return try #require(context.makeImage())
    }

    @Test("Flat colours keep their exact codes, most common first")
    func exactColors() throws {
        let palette = try #require(ImagePalette(image: image([(0, 0, 1), (0, 0, 1), (1, 1, 1), (1, 0.2, 0)])))
        #expect(palette.colors.map(\.hex) == ["#0000FF", "#FF3300", "#FFFFFF"])
        #expect(abs((palette.colors.first?.share ?? 0) - 0.5) < 0.02)
    }

    @Test("A small vivid accent is kept, and shades of the background aren't")
    func accents() throws {
        let palette = try palette(
            (color: (0, 0, 0), count: 9000), (color: (12, 12, 12), count: 150), (color: (248, 43, 0), count: 60))
        #expect(palette.colors.map(\.hex) == ["#000000", "#F82B00"])
    }

    @Test("Never more than six colours")
    func limit() throws {
        let colors: [(UInt8, UInt8, UInt8)] = [
            (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255), (0, 0, 0), (255, 255, 255),
        ]
        var pixels: [UInt8] = []
        for color in colors {
            for _ in 0..<100 { pixels += [color.0, color.1, color.2, 255] }
        }
        #expect(ImagePalette(rgba: pixels)?.colors.count == 6)
        #expect(ImagePalette(rgba: []) == nil)
    }

    @Test("Colour codes for copying")
    func codes() {
        let color = PaletteColor(red: 248, green: 43, blue: 0, share: 1)
        #expect(color.hex == "#F82B00")
        #expect(color.rgb == "rgb(248, 43, 0)")
        #expect(color.hsl == "hsl(10, 100%, 49%)")
        #expect(PaletteColor(red: 255, green: 0, blue: 1, share: 1).hsl == "hsl(0, 100%, 50%)")
        #expect(PaletteColor(red: 128, green: 128, blue: 128, share: 1).hsl == "hsl(0, 0%, 50%)")
    }

    @Test("Similar palettes match, and a shared background alone doesn't")
    func matching() async throws {
        let palettes: [String: ImagePalette] = [
            "blue": try palette((color: (31, 60, 238), count: 80), (color: (240, 244, 255), count: 20)),
            "bluer": try palette((color: (31, 69, 234), count: 70), (color: (243, 246, 255), count: 30)),
            "blue on white": try palette((color: (31, 60, 238), count: 4), (color: (240, 244, 255), count: 96)),
            "red on white": try palette((color: (240, 50, 10), count: 20), (color: (240, 244, 255), count: 80)),
            "white": try palette((color: (240, 244, 255), count: 100)),
        ]
        #expect(await ImagePalettes.closest(to: "blue", in: palettes) == ["bluer"])
        #expect(!(await ImagePalettes.closest(to: "red on white", in: palettes)).contains("white"))
        #expect(await ImagePalettes.closest(to: "missing", in: palettes).isEmpty)

        let blue = try #require(palettes["blue"]?.colors.first)
        #expect(Set(await ImagePalettes.closest(to: "blue", color: blue, in: palettes)) == ["bluer", "blue on white"])

        // Only the blue is in the other image.
        let two = [
            "sky": try palette((color: (31, 60, 238), count: 70), (color: (240, 50, 10), count: 30)),
            "bluer": try #require(palettes["bluer"]),
        ]
        #expect(await ImagePalettes.sharedColors(of: "sky", in: two).map(\.hex) == ["#1F3CEE"])
    }

    @Test("Palettes are measured once, saved, and forgotten with their item")
    func saving() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ image: CGImage, to url: URL) throws {
            let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
        let first = folder.appendingPathComponent("a.png")
        let second = folder.appendingPathComponent("b.png")
        try write(image([(0, 0, 1)]), to: first)
        try write(image([(1, 0, 0)]), to: second)
        let saved = folder.appendingPathComponent("palettes.plist")

        let palettes = ImagePalettes(fileURL: saved)
        await palettes.update(thumbnails: ["a": first, "b": second, "gone": folder.appendingPathComponent("gone.png")])
        #expect(Set(palettes.byItem.keys) == ["a", "b"])

        let reopened = ImagePalettes(fileURL: saved)
        await reopened.update(thumbnails: ["a": first, "b": second])
        #expect(reopened.byItem == palettes.byItem)
        #expect(reopened.revision == 0)

        // A new thumbnail, as after an item is replaced.
        try write(image([(0, 1, 0)]), to: first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: first.path)
        #expect(await reopened.palette(for: "a", thumbnail: first)?.colors.map(\.hex) == ["#00FF00"])

        await reopened.update(thumbnails: ["b": second])
        #expect(Set(reopened.byItem.keys) == ["b"])
    }
}
