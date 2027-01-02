import Foundation
import Testing
@testable import Snapwell

@Suite("Confetti", .tags(.model)) @MainActor
struct ConfettiTests {

    /// A bar 300 points wide that stands in for a title.
    private var bar: LetterField {
        let width = 332, height = 52
        let mask = (0..<(width * height)).map { index in
            (16..<316).contains(index % width) && (16..<36).contains(index / width)
        }
        return LetterField(mask: mask, width: width, height: height, origin: CGPoint(x: 34, y: 284), scale: 1)
    }

    @Test("Distances are negative inside the letters and grow away from them")
    func distances() {
        #expect(bar.distance(200, 310) < -8)
        #expect(abs(bar.distance(200, 300)) < 1)
        #expect(abs(bar.distance(200, 290) - 10) < 1)
        #expect(bar.distance(200, 0) == LetterField.padding)
    }

    @Test("Pieces land on the title, the rest fall away, and nothing hangs below it")
    func settles() {
        let confetti = Confetti()
        let label = CGRect(x: 120, y: 260, width: 160, height: 28)
        confetti.start(.init(count: 40, lean: 0, reach: 0.7), from: label, onto: bar, in: CGSize(width: 400, height: 400))

        var now = Date(timeIntervalSinceReferenceDate: 0), frames = 0
        while confetti.isMoving, frames < 1200 {
            confetti.advance(to: now)
            now += 1.0 / 60
            frames += 1
        }

        #expect(!confetti.isMoving)
        #expect(!confetti.pieces.isEmpty)
        for piece in confetti.pieces { #expect(piece.y < 310 && bar.distance(piece.x, piece.y) > -4) }

        let resting = confetti.pieces[0]
        confetti.brush(at: CGPoint(x: resting.x, y: resting.y), time: now)
        #expect(confetti.isMoving)
    }
}
