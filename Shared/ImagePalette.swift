import CoreGraphics
import Foundation

/// One of an image's main colours.
struct PaletteColor: Hashable, Sendable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    /// How much of the image is this colour, from 0 to 1.
    let share: Double
    /// The colour in Oklab, where distances follow what people see.
    let lab: SIMD3<Double>

    init(red: UInt8, green: UInt8, blue: UInt8, share: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.share = share
        lab = Self.oklab(red, green, blue)
    }

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    var rgb: String { "rgb(\(red), \(green), \(blue))" }

    var hsl: String {
        let (r, g, b) = (Double(red) / 255, Double(green) / 255, Double(blue) / 255)
        let high = max(r, g, b), low = min(r, g, b)
        let range = high - low
        let lightness = (high + low) / 2
        let saturation = range == 0 ? 0 : range / (1 - abs(2 * lightness - 1))
        var hue = 0.0
        if range > 0 {
            if high == r {
                hue = (g - b) / range + (g < b ? 6 : 0)
            } else if high == g {
                hue = (b - r) / range + 2
            } else {
                hue = (r - g) / range + 4
            }
        }
        func whole(_ value: Double) -> Int { Int(value.rounded()) }
        return "hsl(\(whole(hue * 60) % 360), \(whole(saturation * 100))%, \(whole(lightness * 100))%)"
    }

    /// Distance to a colour in another image. Hue counts more than lightness.
    fileprivate func distance(to other: PaletteColor) -> Double {
        Self.length(lab - other.lab, scale: SIMD3(1, 2.6, 2.6))
    }

    /// A small vivid accent says more about an image than its area suggests.
    fileprivate var weight: Double {
        share.squareRoot() * (0.35 + min(1, Self.chroma(lab) / 0.12))
    }

    fileprivate static func chroma(_ lab: SIMD3<Double>) -> Double {
        (lab.y * lab.y + lab.z * lab.z).squareRoot()
    }

    fileprivate static func length(_ vector: SIMD3<Double>, scale: SIMD3<Double>) -> Double {
        let scaled = vector * scale
        return (scaled * scaled).sum().squareRoot()
    }

    private static let linear: [Double] = (0...255).map { byte in
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    fileprivate static func oklab(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> SIMD3<Double> {
        let r = linear[Int(red)], g = linear[Int(green)], b = linear[Int(blue)]
        let long: Double = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let medium: Double = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let short: Double = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let lightness: Double = 0.2104542553 * long + 0.793617785 * medium - 0.0040720468 * short
        let greenRed: Double = 1.9779984951 * long - 2.428592205 * medium + 0.4505937099 * short
        let blueYellow: Double = 0.0259040371 * long + 0.7827717662 * medium - 0.808675766 * short
        return SIMD3(lightness, greenRed, blueYellow)
    }
}

extension PaletteColor: Codable {
    private enum CodingKeys: String, CodingKey {
        case red, green, blue, share
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            red: try container.decode(UInt8.self, forKey: .red),
            green: try container.decode(UInt8.self, forKey: .green),
            blue: try container.decode(UInt8.self, forKey: .blue),
            share: try container.decode(Double.self, forKey: .share)
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(red, forKey: .red)
        try container.encode(green, forKey: .green)
        try container.encode(blue, forKey: .blue)
        try container.encode(share, forKey: .share)
    }
}

/// The main colours of an image, most common first.
struct ImagePalette: Codable, Equatable, Sendable {
    static let maximumColors = 6

    let colors: [PaletteColor]

    init(colors: [PaletteColor]) {
        self.colors = colors
    }

    init?(image: CGImage) {
        guard let pixels = Self.pixels(of: image) else { return nil }
        self.init(rgba: pixels)
    }

    // MARK: - Comparing

    /// 1 for the same colours in similar amounts, 0 for nothing in common. Each image must have the other's
    /// main colours, so a white background alone doesn't make two images similar.
    func similarity(to other: ImagePalette) -> Double {
        min(Self.coverage(of: self, by: other), Self.coverage(of: other, by: self))
    }

    /// How clearly the image has this colour, from 0 to 1.
    func presence(of color: PaletteColor) -> Double {
        colors.map { own in
            let distance = own.distance(to: color)
            return distance < 0.14 ? Self.closeness(distance) * min(1, own.share.squareRoot() * 2 + 0.3) : 0
        }.max() ?? 0
    }

    private static func closeness(_ distance: Double) -> Double {
        exp(-(distance / 0.13) * (distance / 0.13))
    }

    private static func coverage(of palette: ImagePalette, by other: ImagePalette) -> Double {
        var covered = 0.0
        var total = 0.0
        for color in palette.colors {
            let best = other.colors.map { candidate in
                closeness(color.distance(to: candidate)) * min(1, (candidate.share / color.share).squareRoot() * 1.5)
            }.max() ?? 0
            covered += color.weight * best
            total += color.weight
        }
        return total > 0 ? covered / total : 0
    }

    // MARK: - Finding the colours

    /// Pixels with nearly the same colour.
    private struct Shade {
        let key: Int
        let count: Double
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let lab: SIMD3<Double>
    }

    private struct Group {
        var shades: [Shade]
        var count: Double
        var center: SIMD3<Double>

        init(_ shades: [Shade]) {
            self.shades = shades
            count = shades.reduce(0) { $0 + $1.count }
            center = shades.reduce(into: SIMD3<Double>()) { $0 += $1.lab * $1.count } / count
        }

        /// A shade that is really in the image: common in this group, and lively rather than muddy.
        func typicalShade(isAccent: Bool) -> Shade {
            let candidates = shades.sorted(by: ImagePalette.moreCommon).prefix(64)
            let isVivid = PaletteColor.chroma(center) > 0.03
            var best = candidates[0]
            var bestScore = -1.0
            for shade in candidates {
                let nearby = candidates.reduce(0.0) { sum, other in
                    let distance = PaletteColor.length(other.lab - shade.lab, scale: SIMD3(1, 2.6, 2.6))
                    return distance < 0.05 ? sum + other.count : sum
                }
                let chroma = PaletteColor.chroma(shade.lab)
                let score: Double = if !isVivid {
                    nearby * shade.count.squareRoot()
                } else if isAccent {
                    nearby.squareRoot() * chroma * chroma * chroma
                } else {
                    nearby * shade.count.squareRoot() * chroma
                }
                if score > bestScore {
                    bestScore = score
                    best = shade
                }
            }
            return best
        }
    }

    /// `rgba` has four bytes for each pixel. The last one is ignored.
    init?(rgba: [UInt8]) {
        let total = Double(rgba.count / 4)
        guard total > 0 else { return nil }
        let shades = Self.shades(in: rgba)
        let groups = Self.joined(Self.clustered(shades), total: total)

        let found = groups.map { group in
            let shade = group.typicalShade(isAccent: group.count < total * 0.04)
            return PaletteColor(red: shade.red, green: shade.green, blue: shade.blue, share: group.count / total)
        }.sorted(by: Self.larger)

        var remaining = found.enumerated().filter { index, color in
            // Soft edges and gradients add small amounts of shades that are already there.
            let repeatsLargerColor = found[..<index].contains { Self.haveSameHue($0.lab, color.lab) }
            if color.share >= 0.02, color.share >= 0.04 || !repeatsLargerColor { return true }
            return color.share >= 0.003 && PaletteColor.chroma(color.lab) > 0.09 && !repeatsLargerColor
        }.map(\.element)
        // Noise can leave nothing that stands out.
        if remaining.isEmpty { remaining = Array(found.prefix(1)) }

        // Each time, take the colour that adds most to the ones already chosen.
        var chosen: [PaletteColor] = []
        while chosen.count < Self.maximumColors, !remaining.isEmpty {
            let scores = remaining.map { color in
                color.weight * chosen.reduce(0.3) { min($0, Self.contrast($1.lab, color.lab)) }
            }
            let best = scores.indices.reduce(0) { scores[$1] > scores[$0] ? $1 : $0 }
            chosen.append(remaining.remove(at: best))
        }
        colors = chosen.sorted(by: Self.larger)
    }

    /// Distance between colours within one image. Hue separates colours, while shading mostly doesn't.
    private static func contrast(_ first: SIMD3<Double>, _ second: SIMD3<Double>) -> Double {
        PaletteColor.length(first - second, scale: SIMD3(0.8, 4, 4))
    }

    private static func haveSameHue(_ first: SIMD3<Double>, _ second: SIMD3<Double>) -> Bool {
        let chromas = (PaletteColor.chroma(first), PaletteColor.chroma(second))
        if chromas.0 > 0.03, chromas.1 > 0.03 {
            return (first.y * second.y + first.z * second.z) / (chromas.0 * chromas.1) > 0.94
        }
        return PaletteColor.length(first - second, scale: SIMD3(0.35, 2, 2)) < 0.12
    }

    // Ties are settled by the colour itself, so that the same image always gives the same palette.
    private static func moreCommon(_ first: Shade, _ second: Shade) -> Bool {
        first.count == second.count ? first.key < second.key : first.count > second.count
    }

    private static func larger(_ first: PaletteColor, _ second: PaletteColor) -> Bool {
        first.share == second.share ? first.hex < second.hex : first.share > second.share
    }

    private static func shades(in rgba: [UInt8]) -> [Shade] {
        var sums: [Int: SIMD4<Int>] = [:]
        for index in stride(from: 0, to: rgba.count - 3, by: 4) {
            let red = Int(rgba[index]), green = Int(rgba[index + 1]), blue = Int(rgba[index + 2])
            sums[(red >> 3) << 10 | (green >> 3) << 5 | blue >> 3, default: SIMD4()] &+= SIMD4(red, green, blue, 1)
        }
        return sums.map { key, sum in
            func mean(_ value: Int) -> UInt8 { UInt8((Double(value) / Double(sum.w)).rounded()) }
            let red = mean(sum.x), green = mean(sum.y), blue = mean(sum.z)
            return Shade(
                key: key, count: Double(sum.w), red: red, green: green, blue: blue,
                lab: PaletteColor.oklab(red, green, blue)
            )
        }.sorted(by: moreCommon)
    }

    /// Groups shades around the most common one and those furthest from the others.
    private static func clustered(_ shades: [Shade]) -> [Group] {
        var centers = [shades[0].lab]
        var distances = shades.map { contrast($0.lab, shades[0].lab) }
        while centers.count < min(20, shades.count) {
            let scores = zip(shades, distances).map { $0.count.squareRoot() * $1 }
            let furthest = scores.indices.reduce(0) { scores[$1] > scores[$0] ? $1 : $0 }
            guard scores[furthest] > 0 else { break }
            let center = shades[furthest].lab
            centers.append(center)
            for index in shades.indices { distances[index] = min(distances[index], contrast(shades[index].lab, center)) }
        }

        var groups: [Group] = []
        for _ in 0..<8 {
            var members = [[Shade]](repeating: [], count: centers.count)
            for shade in shades {
                var nearest = 0
                var nearestDistance = Double.infinity
                for (index, center) in centers.enumerated() {
                    let distance = contrast(shade.lab, center)
                    if distance < nearestDistance {
                        nearestDistance = distance
                        nearest = index
                    }
                }
                members[nearest].append(shade)
            }
            groups = members.filter { !$0.isEmpty }.map(Group.init)
            centers = groups.map(\.center)
        }
        return groups
    }

    /// Joins groups that look like one colour, closest first.
    private static func joined(_ groups: [Group], total: Double) -> [Group] {
        func isAccent(_ group: Group) -> Bool {
            group.count < total * 0.02 && PaletteColor.chroma(group.center) > 0.06
        }
        var groups = groups
        while true {
            var closest: (first: Int, second: Int)?
            var closestDistance = 0.125
            for first in groups.indices {
                for second in groups.indices.dropFirst(first + 1) {
                    // The light and dark parts of a small button are one accent.
                    let isOneAccent = isAccent(groups[first]) && isAccent(groups[second])
                        && haveSameHue(groups[first].center, groups[second].center)
                    let distance = isOneAccent ? 0 : contrast(groups[first].center, groups[second].center)
                    if distance < closestDistance {
                        closestDistance = distance
                        closest = (first, second)
                    }
                }
            }
            guard let closest else { return groups }
            groups[closest.first] = Group(groups[closest.first].shades + groups[closest.second].shades)
            groups.remove(at: closest.second)
        }
    }

    /// A small sRGB copy. It isn't smoothed, because that would mix neighbouring colours into new ones.
    private static func pixels(of image: CGImage) -> [UInt8]? {
        let scale = min(1, 96 / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.interpolationQuality = .none
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(bounds)
            context.draw(image, in: bounds)
            return true
        }
        return drawn ? bytes : nil
    }
}
