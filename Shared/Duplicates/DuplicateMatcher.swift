import Accelerate
import CoreGraphics
import Foundation

/// A grayscale copy of an image, small enough to compare quickly.
struct GrayImage: Sendable {
    let width: Int
    let height: Int
    private(set) var pixels: [Float]

    /// Fits what `DuplicateMatcher` needs to look closely at a small part of an image.
    static let sourceArea = 160_000

    init(width: Int, height: Int, pixels: [Float]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height)
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    /// Transparent areas become white.
    init?(_ image: CGImage, area: Int = GrayImage.sourceArea) {
        let scale = min(1, (Double(area) / Double(image.width * image.height)).squareRoot())
        let width = max(8, Int((Double(image.width) * scale).rounded()))
        let height = max(8, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 255, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.interpolationQuality = .high
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.draw(image, in: bounds)
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, pixels: vDSP.integerToFloatingPoint(bytes, floatingPointType: Float.self))
    }

    func resized(width newWidth: Int, height newHeight: Int) -> GrayImage {
        guard newWidth != width || newHeight != height else { return self }
        var source = pixels
        var result = [Float](repeating: 0, count: newWidth * newHeight)
        source.withUnsafeMutableBytes { source in
            result.withUnsafeMutableBytes { result in
                var from = vImage_Buffer(
                    data: source.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                    rowBytes: width * MemoryLayout<Float>.stride)
                var to = vImage_Buffer(
                    data: result.baseAddress, height: vImagePixelCount(newHeight), width: vImagePixelCount(newWidth),
                    rowBytes: newWidth * MemoryLayout<Float>.stride)
                _ = vImageScale_PlanarF(&from, &to, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return GrayImage(width: newWidth, height: newHeight, pixels: result)
    }

    /// Keeps the shape. Very narrow images end up slightly larger.
    func resized(area: Int, canEnlarge: Bool = true) -> GrayImage {
        var scale = (Double(area) / Double(width * height)).squareRoot()
        if !canEnlarge { scale = min(1, scale) }
        return resized(
            width: max(8, Int((Double(width) * scale).rounded())), height: max(8, Int((Double(height) * scale).rounded())))
    }

    /// Without a strip along every edge.
    func trimmed(by share: Double) -> GrayImage {
        let left = Int((Double(width) * share).rounded()), top = Int((Double(height) * share).rounded())
        let newWidth = width - 2 * left, newHeight = height - 2 * top
        guard newWidth >= 8, newHeight >= 8 else { return self }
        var result: [Float] = []
        result.reserveCapacity(newWidth * newHeight)
        for row in top..<(top + newHeight) {
            let start = row * width + left
            result += pixels[start..<(start + newWidth)]
        }
        return GrayImage(width: newWidth, height: newHeight, pixels: result)
    }

    /// Each pixel becomes the mean of the square around it.
    func averaged(over size: Int) -> [Float] { Self.averaged(pixels, width: width, height: height, over: size) }

    static func averaged(_ pixels: [Float], width: Int, height: Int, over size: Int) -> [Float] {
        let kernel = [Float](repeating: 1 / Float(size), count: size)
        var source = pixels
        var result = [Float](repeating: 0, count: pixels.count)
        source.withUnsafeMutableBytes { source in
            result.withUnsafeMutableBytes { result in
                let rowBytes = width * MemoryLayout<Float>.stride
                var from = vImage_Buffer(
                    data: source.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                    rowBytes: rowBytes)
                var to = vImage_Buffer(
                    data: result.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                    rowBytes: rowBytes)
                _ = vImageSepConvolve_PlanarF(
                    &from, &to, nil, 0, 0, kernel, UInt32(size), kernel, UInt32(size), 0, 0,
                    vImage_Flags(kvImageEdgeExtend))
            }
        }
        return result
    }
}

/// How two versions of the same picture fit together.
struct DuplicateMatch: Codable, Equatable, Sendable {
    /// Which of the two shows less of the picture, or `neither`.
    enum Part: String, Codable, Sendable { case neither, first, second }

    let part: Part
    /// The area of the wider version that both show, from 0 to 1 with the origin at the top left.
    let area: CGRect

    /// Where a spot of the first image is in the second, both from 0 to 1. Outside that range when the second
    /// doesn't show it.
    func spotInSecond(of spot: CGPoint) -> CGPoint {
        switch part {
        case .neither: spot
        case .first: CGPoint(x: area.minX + spot.x * area.width, y: area.minY + spot.y * area.height)
        case .second: CGPoint(x: (spot.x - area.minX) / area.width, y: (spot.y - area.minY) / area.height)
        }
    }
}

/// Recognises versions of one picture: resized, recompressed, cropped, recolored or lightly edited.
///
/// One image is slid over the other at many sizes to find where it fits, and the best places are then compared
/// closely. Pictures that only have the same subject, style or layout don't line up in detail, so they don't match.
enum DuplicateMatcher {
    /// The sizes to try, down to about a third of the width and height.
    private static let scales = (0..<18).map { pow(0.94, Double($0)) }
    private static let searchArea = 2_304
    private static let compareArea = 16_384
    /// How alike the detail must be, from 0 to 1.
    static let minimumDetail: Float = 0.8
    /// How much of the detail must be in both, so two screens with the same layout don't match.
    static let minimumShared: Float = 0.87
    /// Such as a label or a watermark. Everything around it must then be nearly the same.
    static let largestEdit = 0.25
    /// A crop isn't placed to the pixel, and a strong edge beside it, such as a white border around a dark picture,
    /// would then spoil the comparison. So the outermost strip is left out.
    private static let trim = 0.05

    static func match(_ first: GrayImage, _ second: GrayImage) -> DuplicateMatch? {
        let whole = Placement(x: 0, y: 0, width: 1, height: 1)
        let firstShape = Double(first.width) / Double(first.height)
        let ratio = firstShape / (Double(second.width) / Double(second.height))
        if ratio > 0.93, ratio < 1.08 {
            var comparison = Comparison(wide: first, part: second, at: whole)
            let result = comparison.refined(from: whole)
            if result.isMatch { return describe(result.placement, partIsFirst: false) }
        }
        // Rarely, only the untrimmed copy is found, for example when what stands out is at the edge.
        for trim in [Self.trim, 0] {
            var best: (result: Comparison.Result, partIsFirst: Bool)?
            search: for (wide, part, partIsFirst) in [(first, second, false), (second, first, true)] {
                let inner = part.trimmed(by: trim)
                for candidate in placements(of: inner, in: wide) {
                    if Task.isCancelled { return nil }
                    var comparison = Comparison(wide: wide, part: inner, at: candidate)
                    guard let rough = comparison.roughlyAligned(from: candidate) else { continue }
                    let result = comparison.refined(from: rough)
                    guard result.isMatch, result.detail > best?.result.detail ?? 0 else { continue }
                    best = (result, partIsFirst)
                    if result.detail > 0.93, result.shared > 0.95 { break search }
                }
            }
            if let best {
                return describe(best.result.placement.expanded(from: trim), partIsFirst: best.partIsFirst)
            }
        }
        return nil
    }

    private static func describe(_ placement: Placement, partIsFirst: Bool) -> DuplicateMatch {
        let area = placement.rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard area.width * area.height < 0.95 else {
            return DuplicateMatch(part: .neither, area: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return DuplicateMatch(part: partIsFirst ? .first : .second, area: area)
    }

    fileprivate struct Placement {
        var x, y, width, height: Double
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

        /// The placement of the whole part, from that of its trimmed copy.
        func expanded(from trim: Double) -> Placement {
            let fullWidth = width / (1 - 2 * trim), fullHeight = height / (1 - 2 * trim)
            return Placement(
                x: x - fullWidth * trim, y: y - fullHeight * trim, width: fullWidth, height: fullHeight)
        }

        func isNear(_ other: Placement) -> Bool {
            abs(width - other.width) / width <= 0.09
                && abs(x + width / 2 - other.x - other.width / 2) <= 0.04
                && abs(y + height / 2 - other.y - other.height / 2) <= 0.04
        }
    }

    // MARK: - Finding where it fits

    private static func placements(of part: GrayImage, in wide: GrayImage) -> [Placement] {
        let field = wide.resized(area: searchArea)
        let sums = Sums(field)
        let base = min(Double(field.width) / Double(part.width), Double(field.height) / Double(part.height))
        let source = part.resized(area: searchArea * 4, canEnlarge: false)
        var found: [(score: Float, placement: Placement)] = []
        for scale in scales {
            let width = Int((Double(part.width) * base * scale).rounded())
            let height = Int((Double(part.height) * base * scale).rounded())
            guard min(width, height) >= 8, width <= field.width, height <= field.height else { continue }
            guard let best = bestPosition(of: source.resized(width: width, height: height), in: field, sums: sums),
                  best.score >= 0.65 else { continue }
            found.append((best.score, Placement(
                x: Double(best.x) / Double(field.width), y: Double(best.y) / Double(field.height),
                width: Double(width) / Double(field.width), height: Double(height) / Double(field.height))))
        }
        var result: [Placement] = []
        for candidate in found.sorted(by: { $0.score > $1.score }) where result.count < 3 {
            if !result.contains(where: candidate.placement.isNear) { result.append(candidate.placement) }
        }
        return result
    }

    /// Totals that give the mean and spread of any rectangle at once.
    private struct Sums {
        let stride: Int
        var values: [Double]
        var squares: [Double]

        init(_ image: GrayImage) {
            stride = image.width + 1
            values = [Double](repeating: 0, count: stride * (image.height + 1))
            squares = values
            for y in 0..<image.height {
                var value = 0.0, square = 0.0
                for x in 0..<image.width {
                    let pixel = Double(image.pixels[y * image.width + x])
                    value += pixel
                    square += pixel * pixel
                    let index = (y + 1) * stride + x + 1
                    values[index] = values[index - stride] + value
                    squares[index] = squares[index - stride] + square
                }
            }
        }

        func spread(x: Int, y: Int, width: Int, height: Int) -> Double {
            func total(_ table: [Double]) -> Double {
                let top = y * stride + x, bottom = (y + height) * stride + x
                return table[bottom + width] - table[top + width] - table[bottom] + table[top]
            }
            let sum = total(values)
            return total(squares) - sum * sum / Double(width * height)
        }
    }

    private static func bestPosition(
        of part: GrayImage, in field: GrayImage, sums: Sums
    ) -> (score: Float, x: Int, y: Int)? {
        let (width, height) = (part.width, part.height)
        let centered = vDSP.add(-vDSP.mean(part.pixels), part.pixels)
        let length = Double(vDSP.sumOfSquares(centered))
        // A plain area fits anywhere.
        let minimumSpread = Double(width * height) * 4
        guard length >= minimumSpread else { return nil }
        var best: (score: Float, x: Int, y: Int)?
        centered.withUnsafeBufferPointer { part in
            field.pixels.withUnsafeBufferPointer { pixels in
                for y in 0...(field.height - height) {
                    for x in 0...(field.width - width) {
                        let spread = sums.spread(x: x, y: y, width: width, height: height)
                        guard spread > minimumSpread else { continue }
                        var product: Float = 0
                        for row in 0..<height {
                            var value: Float = 0
                            vDSP_dotpr(
                                part.baseAddress! + row * width, 1,
                                pixels.baseAddress! + (y + row) * field.width + x, 1, &value, vDSP_Length(width))
                            product += value
                        }
                        let score = product / Float((spread * length).squareRoot())
                        if score > best?.score ?? 0 { best = (score, x, y) }
                    }
                }
            }
        }
        return best
    }

    // MARK: - Comparing closely

    private struct Comparison {
        struct Result {
            let placement: Placement
            let detail: Float
            let shared: Float
            let isEdited: Bool
            var isMatch: Bool { isEdited || (detail >= minimumDetail && shared >= minimumShared) }
        }

        private let wide: GrayImage
        private let part: GrayImage

        init(wide: GrayImage, part: GrayImage, at placement: Placement) {
            self.part = part.resized(area: compareArea)
            // So that the compared area has about as many pixels as the part.
            self.wide = wide.resized(
                area: Int(Double(compareArea) / (placement.width * placement.height)), canEnlarge: false)
        }

        /// Lines up large shapes, or returns nil when they are different.
        mutating func roughlyAligned(from placement: Placement) -> Placement? {
            let result = improve(placement, steps: [0.04, 0.02, 0.01], smoothing: 9, surroundings: 41)
            return result.score >= 0.85 ? result.placement : nil
        }

        mutating func refined(from placement: Placement) -> Result {
            let result = improve(placement, steps: [0.01, 0.005, 0.0025], smoothing: 1, surroundings: 9)
            let pixels = sample(result.placement)
            let compared = agreement(pixels, part.pixels)
            let detailed = compared.count(where: { $0 != .plain })
            let same = compared.count(where: { $0 == .same })
            let shared = detailed > 0 ? Float(same) / Float(detailed) : 0
            return Result(
                placement: result.placement, detail: result.score, shared: shared,
                isEdited: differsInOnePlace(pixels, compared))
        }

        /// Moves and resizes a placement in ever smaller steps for as long as the match gets better.
        private func improve(
            _ start: Placement, steps: [Double], smoothing: Int, surroundings: Int
        ) -> (placement: Placement, score: Float) {
            func detail(_ pixels: [Float]) -> [Float] {
                let smooth = smoothing > 1 ? averaged(pixels, over: smoothing) : pixels
                return vDSP.subtract(smooth, averaged(pixels, over: surroundings))
            }
            let target = detail(part.pixels)
            var placement = start
            var score = correlation(detail(sample(placement)), target)
            let moves: [(x: Double, y: Double, width: Double, height: Double)] = [
                (1, 0, 0, 0), (0, 1, 0, 0), (-0.5, 0, 1, 0), (0, -0.5, 0, 1), (-0.5, -0.5, 1, 1),
            ]
            for step in steps {
                for _ in 0..<3 {
                    var improved = false
                    for move in moves {
                        for amount in [step, -step] {
                            let next = Placement(
                                x: placement.x + move.x * amount * placement.width,
                                y: placement.y + move.y * amount * placement.height,
                                width: placement.width * (1 + move.width * amount),
                                height: placement.height * (1 + move.height * amount))
                            guard next.x >= -0.02, next.y >= -0.02,
                                  next.x + next.width <= 1.02, next.y + next.height <= 1.02 else { continue }
                            let value = correlation(detail(sample(next)), target)
                            if value > score + 0.0001 {
                                (placement, score, improved) = (next, value, true)
                            }
                        }
                    }
                    if !improved { break }
                }
            }
            return (placement, score)
        }

        private func averaged(_ pixels: [Float], over size: Int) -> [Float] {
            GrayImage.averaged(pixels, width: part.width, height: part.height, over: size)
        }

        /// The area of the wide image at the size of the part.
        private func sample(_ placement: Placement) -> [Float] {
            let (width, height) = (part.width, part.height)
            let columns = (0..<width).map { column -> Float in
                let position: Double = placement.x + (Double(column) + 0.5) / Double(width) * placement.width
                let x: Double = position * Double(wide.width) - 0.5
                // vDSP_vlint also reads the pixel after this one.
                return Float(min(max(x, 0), Double(wide.width) - 1.001))
            }
            var result = [Float](repeating: 0, count: width * height)
            var upper = [Float](repeating: 0, count: width)
            var lower = upper
            wide.pixels.withUnsafeBufferPointer { pixels in
                result.withUnsafeMutableBufferPointer { result in
                    for row in 0..<height {
                        let position: Double = placement.y + (Double(row) + 0.5) / Double(height) * placement.height
                        let y: Double = position * Double(wide.height) - 0.5
                        let clamped = min(max(y, 0), Double(wide.height) - 1.001)
                        let top = Int(clamped)
                        var fraction = Float(clamped - Double(top))
                        let start = pixels.baseAddress! + top * wide.width
                        let count = vDSP_Length(width)
                        vDSP_vlint(start, columns, 1, &upper, 1, count, vDSP_Length(wide.width))
                        vDSP_vlint(start + wide.width, columns, 1, &lower, 1, count, vDSP_Length(wide.width))
                        vDSP_vintb(upper, 1, lower, 1, &fraction, result.baseAddress! + row * width, 1, count)
                    }
                }
            }
            return result
        }

        private func correlation(_ first: [Float], _ second: [Float]) -> Float {
            let a = vDSP.add(-vDSP.mean(first), first), b = vDSP.add(-vDSP.mean(second), second)
            return vDSP.dot(a, b) / ((vDSP.sumOfSquares(a) * vDSP.sumOfSquares(b)).squareRoot() + 0.001)
        }

        private enum Agreement { case plain, same, different }

        /// Whether both images have the same detail around each pixel.
        private func agreement(_ first: [Float], _ second: [Float]) -> [Agreement] {
            let size = 9
            let firstMean = averaged(first, over: size), secondMean = averaged(second, over: size)
            let firstSquares = averaged(vDSP.square(first), over: size)
            let secondSquares = averaged(vDSP.square(second), over: size)
            let products = averaged(vDSP.multiply(first, second), over: size)
            return first.indices.map { index in
                let a = firstSquares[index] - firstMean[index] * firstMean[index]
                let b = secondSquares[index] - secondMean[index] * secondMean[index]
                guard max(a, b) > 25 else { return .plain }
                let covariance = products[index] - firstMean[index] * secondMean[index]
                return covariance / max(a * b, 0.001).squareRoot() > 0.5 ? .same : .different
            }
        }

        /// Whether the images are the same except in one small area. Two screens of an app usually differ in several.
        private func differsInOnePlace(_ pixels: [Float], _ agreement: [Agreement]) -> Bool {
            let tile = 8
            var left = Int.max, top = Int.max, right = 0, bottom = 0, sameTiles = 0
            for y in stride(from: 0, to: part.height, by: tile) {
                for x in stride(from: 0, to: part.width, by: tile) {
                    var same = 0, detailed = 0
                    for row in y..<min(y + tile, part.height) {
                        for column in x..<min(x + tile, part.width) {
                            let value = agreement[row * part.width + column]
                            if value != .plain { detailed += 1 }
                            if value == .same { same += 1 }
                        }
                    }
                    guard detailed >= tile else { continue }
                    if same * 10 >= detailed * 7 {
                        sameTiles += 1
                    } else {
                        (left, top) = (min(left, x), min(top, y))
                        (right, bottom) = (max(right, min(x + tile, part.width)), max(bottom, min(y + tile, part.height)))
                    }
                }
            }
            guard right > 0, sameTiles >= 12 else { return false }
            let edit = Double((right - left) * (bottom - top)) / Double(part.width * part.height)
            guard edit <= largestEdit else { return false }

            // The averages below reach a little into the edited area.
            let columns = (left - 5)..<(right + 5), rows = (top - 5)..<(bottom + 5)
            let first = vDSP.subtract(pixels, averaged(pixels, over: 9))
            let second = vDSP.subtract(part.pixels, averaged(part.pixels, over: 9))
            var firstRest: [Float] = [], secondRest: [Float] = []
            var same = 0, detailed = 0
            for row in 0..<part.height {
                for column in 0..<part.width where !(rows.contains(row) && columns.contains(column)) {
                    let index = row * part.width + column
                    firstRest.append(first[index])
                    secondRest.append(second[index])
                    if agreement[index] != .plain { detailed += 1 }
                    if agreement[index] == .same { same += 1 }
                }
            }
            guard detailed > 0, !firstRest.isEmpty else { return false }
            return Double(same) >= Double(detailed) * 0.95 && correlation(firstRest, secondRest) >= 0.9
        }
    }
}
