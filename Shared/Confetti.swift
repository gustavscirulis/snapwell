import SwiftUI

/// Distances to the letters of a drawn text: negative inside them, positive outside.
struct LetterField {
    static let padding = 16.0

    private let values: [Float]
    private let width: Int
    private let height: Int
    private let origin: CGPoint
    private let scale: Double

    /// `mask` covers the text and its padding, row by row, at `scale` pixels per point. `origin` is its top left corner.
    init(mask: [Bool], width: Int, height: Int, origin: CGPoint, scale: Double) {
        let toLetter = Self.squaredDistances(to: true, in: mask, width: width, height: height)
        let toAir = Self.squaredDistances(to: false, in: mask, width: width, height: height)
        values = mask.indices.map { index in
            let distance = mask[index] ? 0.5 - toAir[index].squareRoot() : toLetter[index].squareRoot() - 0.5
            return distance / Float(scale)
        }
        self.width = width
        self.height = height
        self.origin = origin
        self.scale = scale
    }

    /// Draws `text` the way the screen shows it in `frame`.
    @MainActor init?(text: some View, frame: CGRect) {
        let scale = 2.0
        let renderer = ImageRenderer(
            content: text.frame(width: frame.width, height: frame.height).padding(Self.padding))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        let width = image.width, height = image.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let isDrawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        self.init(
            mask: alpha.map { $0 > 127 }, width: width, height: height,
            origin: CGPoint(x: frame.minX - Self.padding, y: frame.minY - Self.padding), scale: scale)
    }

    func distance(_ x: Double, _ y: Double) -> Double {
        let u = (x - origin.x) * scale - 0.5, v = (y - origin.y) * scale - 0.5
        guard u >= 0, v >= 0, u < Double(width - 1), v < Double(height - 1) else { return Self.padding }
        let column = Int(u), row = Int(v), a = u - Double(column), b = v - Double(row), index = row * width + column
        let top = Double(values[index]) * (1 - a) + Double(values[index + 1]) * a
        let bottom = Double(values[index + width]) * (1 - a) + Double(values[index + width + 1]) * a
        return top * (1 - b) + bottom * b
    }

    /// Exact distance transform (Felzenszwalb), one column or row at a time.
    private static func squaredDistances(to target: Bool, in mask: [Bool], width: Int, height: Int) -> [Float] {
        let far: Float = 1e9, longest = max(width, height)
        var out = mask.map { $0 == target ? 0 : far }
        var line = [Float](repeating: 0, count: longest)
        var origins = [Int](repeating: 0, count: longest)
        var limits = [Float](repeating: 0, count: longest + 1)

        func transform(start: Int, gap: Int, count: Int) {
            for q in 0..<count { line[q] = out[start + q * gap] }
            func meeting(_ q: Int, _ k: Int) -> Float {
                let v = origins[k]
                return (line[q] + Float(q * q) - line[v] - Float(v * v)) / Float(2 * (q - v))
            }
            var k = 0
            origins[0] = 0
            limits[0] = -.infinity
            limits[1] = .infinity
            for q in 1..<count {
                var s = meeting(q, k)
                while k > 0, s <= limits[k] {
                    k -= 1
                    s = meeting(q, k)
                }
                k += 1
                origins[k] = q
                limits[k] = s
                limits[k + 1] = .infinity
            }
            k = 0
            for q in 0..<count {
                while limits[k + 1] < Float(q) { k += 1 }
                let distance = q - origins[k]
                out[start + q * gap] = Float(distance * distance) + line[origins[k]]
            }
        }
        guard width > 1, height > 1 else { return out }
        for x in 0..<width { transform(start: x, gap: width, count: height) }
        for y in 0..<height { transform(start: y * width, gap: 1, count: width) }
        return out
    }
}

/// Paper confetti that bursts from a label, falls through air and lands on the letters of a title.
/// The same physics as the confetti on snapwell.co. It stops when everything rests.
@MainActor @Observable
final class Confetti {
    struct Burst {
        var count: Int
        /// Where the middle of the burst points: 0 is straight up, positive leans right.
        var lean: Double
        /// How far pieces spread sideways.
        var reach: Double
    }

    struct Piece {
        var x, y, vx, vy: Double
        /// Rotation in the plane of the screen.
        var turn, spin: Double
        /// Tumbling towards and away from the viewer.
        var flip, flipSpeed: Double
        let width, height: Double
        let color: Int
        let delay: Double
        var still = 0.0, rested = 0.0, brushed = -1.0
        var isAsleep = false, isTouching = false
        /// Under a stroke of a letter, where nothing can hold it up.
        var isBelow = false
    }

    private static let gravity = 980.0
    private static let step = 1.0 / 240

    private(set) var isMoving = false
    private(set) var hasStarted = false
    @ObservationIgnored private(set) var pieces: [Piece] = []
    @ObservationIgnored private(set) var clock = 0.0
    @ObservationIgnored private var field: LetterField?
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var last: Date?
    @ObservationIgnored private var owed = 0.0
    @ObservationIgnored private var hand: (point: CGPoint, time: Date)?

    func start(_ burst: Burst, from label: CGRect, onto field: LetterField?, in size: CGSize) {
        hasStarted = true
        self.field = field
        self.size = size
        pieces = (0..<burst.count).map { index in
            let side = Double.random(in: 0...1)
            let angle = -Double.pi / 2 + burst.lean + (side - 0.5) * 1.5
            let speed = Double.random(in: 610...1910)
            return Piece(
                x: label.minX + label.width * (0.08 + 0.84 * side), y: label.minY + 2,
                vx: cos(angle) * speed * burst.reach, vy: sin(angle) * speed,
                turn: .random(in: 0...6.3), spin: .random(in: -12...12),
                flip: .random(in: 0...6.3), flipSpeed: .random(in: 7...16),
                width: .random(in: 3.9...6.5), height: .random(in: 1.95...3.6),
                color: index, delay: .random(in: 0...0.16))
        }
        wake()
    }

    /// The title moved or wrapped differently, so whatever rested on it falls again.
    func move(onto field: LetterField?, in size: CGSize) {
        guard hasStarted else { return }
        self.field = field
        self.size = size
        for index in pieces.indices {
            pieces[index].isAsleep = false
            pieces[index].still = 0
            pieces[index].rested = 0
        }
        wake()
    }

    private func wake() {
        guard !isMoving, !pieces.isEmpty else { return }
        last = nil
        isMoving = true
    }

    func advance(to now: Date) {
        owed = min(owed + max(0, now.timeIntervalSince(last ?? now)), 0.05)
        last = now
        while owed >= Self.step {
            owed -= Self.step
            advanceOneStep()
        }
        if !pieces.contains(where: { !$0.isAsleep }) { isMoving = false }
    }

    private func advanceOneStep() {
        clock += Self.step
        for index in pieces.indices where !pieces[index].isAsleep && clock >= pieces[index].delay {
            move(&pieces[index])
        }
        separate()
        for index in pieces.indices where !pieces[index].isAsleep && clock >= pieces[index].delay {
            let piece = pieces[index]
            guard !piece.isBelow else { continue }
            let isSlow = piece.isTouching && hypot(piece.vx, piece.vy) < 14 && abs(piece.spin) < 2.5
            pieces[index].still = isSlow ? piece.still + Self.step : max(0, piece.still - Self.step * 2)
            // A wedged piece can tremble forever, so it lies still after a while.
            if piece.isTouching { pieces[index].rested += Self.step }
            if pieces[index].still > 0.35 || pieces[index].rested > 2.5 {
                pieces[index].isAsleep = true
                pieces[index].vx = 0
                pieces[index].vy = 0
                pieces[index].spin = 0
            }
        }
        pieces.removeAll { $0.y >= size.height || $0.x < -20 || $0.x > size.width + 20 }
    }

    private func move(_ p: inout Piece) {
        let step = Self.step
        // Flat to the fall, paper catches more air, so it slows, sways and slides sideways.
        let air = 3.2 + 2.6 * abs(cos(p.flip))
        p.vy += (Self.gravity - p.vy * air) * step
        p.vx += (-p.vx * air * 0.62 + (p.isTouching ? 0 : sin(p.flip) * 420)) * step
        p.spin *= 1 - 1.4 * step
        p.x += p.vx * step
        p.y += p.vy * step
        p.turn += p.spin * step
        if p.isTouching {
            // On a letter it stops tumbling and settles face on.
            p.flip += ((p.flip / .pi).rounded() * .pi - p.flip) * 10 * step
        } else {
            p.flip += p.flipSpeed * step
        }
        p.isTouching = false
        p.isBelow = false
        guard let field, field.distance(p.x, p.y) <= 8 else { return }
        // A piece that straddles a thin stroke would hang from it, so once its middle is underneath it falls free.
        if field.distance(p.x, p.y) < 3, field.distance(p.x, p.y + 1) - field.distance(p.x, p.y - 1) > 1 {
            p.isBelow = true
            return
        }

        let c = cos(p.turn), s = sin(p.turn), inertia = (p.width * p.width + p.height * p.height) / 12
        for corner in 0..<4 {
            let a = (corner & 1 == 0 ? -0.5 : 0.5) * p.width, b = (corner & 2 == 0 ? -0.5 : 0.5) * p.height
            let rx = a * c - b * s, ry = a * s + b * c, x = p.x + rx, y = p.y + ry
            let depth = field.distance(x, y)
            guard depth < 0 else { continue }
            var nx = field.distance(x + 1, y) - field.distance(x - 1, y)
            var ny = field.distance(x, y + 1) - field.distance(x, y - 1)
            let length = hypot(nx, ny)
            if length < 1e-4 { (nx, ny) = (0, -1) } else { (nx, ny) = (nx / length, ny / length) }
            p.isTouching = true
            p.x -= nx * depth * 0.5
            p.y -= ny * depth * 0.5
            let ux = p.vx - p.spin * ry, uy = p.vy + p.spin * rx, into = ux * nx + uy * ny
            guard into < 0 else { continue }
            let rn = rx * ny - ry * nx, bounce = into < -60 ? 0.28 : 0
            let push = -(1 + bounce) * into / (1 + rn * rn / inertia)
            let tx = -ny, ty = nx, rt = rx * ty - ry * tx
            let grip = max(-0.45 * push, min(0.45 * push, -(ux * tx + uy * ty) / (1 + rt * rt / inertia)))
            p.vx += nx * push + tx * grip
            p.vy += ny * push + ty * grip
            p.spin += (rn * push + rt * grip) / inertia
        }
        if p.isTouching { p.spin *= 1 - 5 * step }
    }

    /// Pieces push each other apart, so they pile up instead of overlapping.
    private func separate() {
        let clock = clock
        pieces.withUnsafeMutableBufferPointer { pieces in
            for i in 0..<pieces.count where clock >= pieces[i].delay + 0.5 {
                for j in (i + 1)..<max(i + 1, pieces.count) {
                    let dx = pieces[j].x - pieces[i].x
                    // No two pieces are longer together than this.
                    guard abs(dx) < 5 else { continue }
                    let dy = pieces[j].y - pieces[i].y
                    guard abs(dy) < 5, !(pieces[i].isAsleep && pieces[j].isAsleep) else { continue }
                    var p = pieces[i], q = pieces[j]
                    let room = (p.width + p.height + q.width + q.height) / 4.6, distance = hypot(dx, dy)
                    guard distance < room, distance >= 0.01, clock >= q.delay + 0.5 else { continue }
                    let nx = dx / distance, ny = dy / distance
                    let a = p.isAsleep ? 0.0 : 1, b = q.isAsleep ? 0.0 : 1, share = 1 / (a + b)
                    let gap = (room - distance) * 0.3 * share
                    p.x -= nx * gap * a
                    p.y -= ny * gap * a
                    q.x += nx * gap * b
                    q.y += ny * gap * b
                    let into = ((q.vx - p.vx) * nx + (q.vy - p.vy) * ny) * share
                    if into < 0 {
                        p.vx += nx * into * a
                        p.vy += ny * into * a
                        q.vx -= nx * into * b
                        q.vy -= ny * into * b
                    }
                    if p.isTouching || p.isAsleep { q.isTouching = true }
                    if q.isTouching || q.isAsleep { p.isTouching = true }
                    pieces[i] = p
                    pieces[j] = q
                }
            }
        }
    }

    /// The pointer or a tap works like a hand passing over the pile: it lifts what it passes and carries it along.
    func brush(at point: CGPoint, time: Date = .now) {
        let seconds = hand.map { time.timeIntervalSince($0.time) } ?? .infinity
        let isFresh = seconds > 0.12
        let from = isFresh ? point : hand?.point ?? point
        hand = (point, time)
        guard !pieces.isEmpty else { return }
        let mx = point.x - from.x, my = point.y - from.y, length = mx * mx + my * my, reach = 34.0
        func speed(_ distance: Double) -> Double { isFresh ? 0 : max(-700, min(700, distance / max(seconds, 0.004))) }
        let speedX = speed(mx), speedY = speed(my)
        var woke = false
        for index in pieces.indices where clock >= pieces[index].delay + 0.8 {
            var p = pieces[index]
            // Nearest point on the path since the last event, so a fast sweep misses nothing.
            let along = length > 0 ? max(0, min(1, ((p.x - from.x) * mx + (p.y - from.y) * my) / length)) : 0
            let dx = p.x - from.x - mx * along, dy = p.y - from.y - my * along, distance = hypot(dx, dy)
            guard distance <= reach * 1.7 else { continue }
            if p.isAsleep {
                // Neighbors that lose their support fall too.
                p.isAsleep = false
                p.still = 0
                p.rested = 0
                woke = true
            }
            if distance <= reach, clock - p.brushed >= 0.14 || p.brushed < 0 {
                let ratio = distance / reach, force = (1 - 0.5 * ratio * ratio) * Double.random(in: 0.75...1.25)
                let away = max(distance, 1)
                p.brushed = clock
                p.still = 0
                p.rested = 0
                p.vx += force * (dx / away * 150 + speedX * 0.6)
                p.vy += force * (dy / away * 60 + speedY * 0.4 - 430)
                p.spin += force * .random(in: -17...17)
            }
            pieces[index] = p
        }
        if woke { wake() }
    }
}

struct ConfettiView: View {
    let confetti: Confetti

    nonisolated private static let colors = [
        Color(red: 1, green: 0.702, blue: 0.541), Color(red: 0.957, green: 0.561, blue: 0.694),
        Color(red: 0.718, green: 0.651, blue: 1), Color(red: 0.561, green: 0.816, blue: 1),
        Color(red: 1, green: 0.878, blue: 0.541),
    ]

    var body: some View {
        TimelineView(.animation(paused: !confetti.isMoving)) { timeline in
            let pieces = confetti.pieces, clock = confetti.clock
            Canvas { context, size in
                Self.draw(pieces, at: clock, in: &context, size: size)
            }
            .onChange(of: timeline.date) { _, now in confetti.advance(to: now) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    nonisolated private static func draw(
        _ pieces: [Confetti.Piece], at clock: Double, in context: inout GraphicsContext, size: CGSize
    ) {
        for piece in pieces where clock >= piece.delay {
            let face = cos(piece.flip)
            var copy = context
            // Pieces that miss the letters fade before the end of the text.
            copy.opacity = max(0, min(1, (size.height - piece.y) / 50))
            copy.translateBy(x: piece.x, y: piece.y)
            copy.rotate(by: .radians(piece.turn))
            copy.scaleBy(x: 1, y: max(0.14, abs(face)))
            let shape = Path(CGRect(
                x: -piece.width / 2, y: -piece.height / 2, width: piece.width, height: piece.height))
            copy.fill(shape, with: .color(colors[piece.color % colors.count]))
            if face < 0 { copy.fill(shape, with: .color(.black.opacity(0.22))) }
        }
    }
}
