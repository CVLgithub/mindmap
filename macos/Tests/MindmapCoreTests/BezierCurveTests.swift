import Foundation
import XCTest
@testable import MindmapCore

final class BezierCurveTests: XCTestCase {
    private let everywhere = CanvasRect(left: -1e9, top: -1e9, right: 1e9, bottom: 1e9)

    /// Curves like those of cross-links: both ends leave upwards or downwards.
    private func randomLink(_ rng: inout SeededGenerator, height: Double) -> BezierCurve {
        let start = CanvasPoint(x: Double.random(in: -900...900, using: &rng), y: Double.random(in: -height...height, using: &rng))
        let end = CanvasPoint(x: Double.random(in: -900...900, using: &rng), y: Double.random(in: -height...height, using: &rng))
        let lift = max(64, hypot(end.x - start.x, end.y - start.y) * 0.22) * (rng.chance(50) ? 1 : -1)
        return BezierCurve(
            start: start, control1: CanvasPoint(x: start.x, y: start.y + lift),
            control2: CanvasPoint(x: end.x, y: end.y + lift), end: end
        )
    }

    private func walkedLength(_ curve: BezierCurve, steps: Int) -> Double {
        var length = 0.0
        var last = curve.start
        for step in 1...steps {
            let next = curve.point(at: Double(step) / Double(steps))
            length += hypot(next.x - last.x, next.y - last.y)
            last = next
        }
        return length
    }

    func testPiecesFollowTheCurveWithoutGapsAndKnowTheirOffset() {
        var rng = SeededGenerator(seed: 71)
        for height in [300.0, 5_000, 80_000] {
            for _ in 0..<20 {
                let curve = randomLink(&rng, height: height)
                let pieces = curve.pieces(touching: everywhere)
                XCTAssertEqual(pieces[0].curve.start, curve.start)
                XCTAssertEqual(pieces[0].offset, 0)
                var walked = 0.0
                for (index, piece) in pieces.enumerated() {
                    XCTAssertEqual(piece.offset, walked, accuracy: 0.5)
                    walked += walkedLength(piece.curve, steps: 200)
                    if index > 0 { XCTAssertEqual(piece.curve.start, pieces[index - 1].curve.end) }
                    let middle = curve.point(at: (Double(index) + 0.5) / Double(pieces.count))
                    XCTAssertEqual(piece.curve.point(at: 0.5).x, middle.x, accuracy: 1e-6)
                    XCTAssertEqual(piece.curve.point(at: 0.5).y, middle.y, accuracy: 1e-6)
                }
                let last = pieces[pieces.count - 1].curve.end
                XCTAssertEqual(last.x, curve.end.x, accuracy: 1e-6)
                XCTAssertEqual(last.y, curve.end.y, accuracy: 1e-6)
            }
        }
    }

    func testAreaGetsAllPiecesThatRunThroughItAndFewOthers() {
        var rng = SeededGenerator(seed: 72)
        let area = CanvasRect(left: -1200, top: -750, right: 1200, bottom: 750)
        for _ in 0..<40 {
            let curve = randomLink(&rng, height: 80_000)
            let all = curve.pieces(touching: everywhere)
            let found = curve.pieces(touching: area)
            let offsets = Set(found.map { $0.offset })
            XCTAssertTrue(offsets.isSubset(of: all.map { $0.offset }))
            for piece in all where !offsets.contains(piece.offset) {
                for step in 0...20 {
                    let p = piece.curve.point(at: Double(step) / 20)
                    XCTAssertFalse(p.x > area.left && p.x < area.right && p.y > area.top && p.y < area.bottom)
                }
            }
            XCTAssertLessThan(found.count, 40)
        }
    }

    func testShortCurvesStayWholeAndStrangeOnesDoNotCrash() {
        let short = BezierCurve(
            start: .zero, control1: CanvasPoint(x: 0, y: -64), control2: CanvasPoint(x: 200, y: -64), end: CanvasPoint(x: 200, y: 0)
        )
        XCTAssertEqual(short.pieces(touching: everywhere).map { $0.curve }, [short])
        XCTAssertTrue(short.pieces(touching: CanvasRect(left: 300, top: 0, right: 400, bottom: 10)).isEmpty)
        let point = BezierCurve(start: .zero, control1: .zero, control2: .zero, end: .zero)
        XCTAssertEqual(point.pieces(touching: everywhere).count, 1)
        for far in [1e15, 1e300, .infinity] {
            let huge = BezierCurve(start: .zero, control1: .zero, control2: CanvasPoint(x: far, y: 0), end: CanvasPoint(x: far, y: far))
            XCTAssertLessThanOrEqual(huge.pieces(touching: CanvasRect(left: -1, top: -1, right: 1, bottom: 1)).count, 10_000)
        }
    }
}
