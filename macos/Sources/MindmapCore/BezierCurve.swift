import Foundation

/// A cubic curve that can be drawn in pieces.
///
/// A cross-link in a large map is easily 100,000 pt long, which are 10,000 dashes. Without this, all of
/// them would be calculated for each frame although only a few are visible.
public struct BezierCurve: Equatable {
    public var start: CanvasPoint
    public var control1: CanvasPoint
    public var control2: CanvasPoint
    public var end: CanvasPoint

    public init(start: CanvasPoint, control1: CanvasPoint, control2: CanvasPoint, end: CanvasPoint) {
        self.start = start
        self.control1 = control1
        self.control2 = control2
        self.end = end
    }

    public struct Piece {
        public let curve: BezierCurve
        /// Length of the whole curve before this piece, so that dashes continue where the last piece ended.
        public let offset: Double

        public init(curve: BezierCurve, offset: Double) {
            self.curve = curve
            self.offset = offset
        }
    }

    /// The pieces that may touch `area`. Where the curve is cut depends only on the curve, not on `area`, so
    /// an area drawn on its own shows the same dashes as the whole picture. Short curves stay whole.
    public func pieces(touching area: CanvasRect, length pieceLength: Double = 400) -> [Piece] {
        guard bounds.touches(area) else { return [] }
        let polygon = distance(start, control1) + distance(control1, control2) + distance(control2, end)
        guard polygon.isFinite, polygon > pieceLength * 2 else { return [Piece(curve: self, offset: 0)] }

        let count = Int(min(10_000, (polygon / pieceLength).rounded(.up)))
        var found: [Piece] = []
        var offset = 0.0
        for index in 0..<count {
            let part = piece(from: Double(index) / Double(count), to: Double(index + 1) / Double(count))
            if part.bounds.touches(area) { found.append(Piece(curve: part, offset: offset)) }
            offset += part.arcLength
        }
        return found
    }

    /// Box around the control points. The curve never leaves it.
    public var bounds: CanvasRect {
        CanvasRect(
            left: min(start.x, control1.x, control2.x, end.x), top: min(start.y, control1.y, control2.y, end.y),
            right: max(start.x, control1.x, control2.x, end.x), bottom: max(start.y, control1.y, control2.y, end.y)
        )
    }

    public func point(at t: Double) -> CanvasPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CanvasPoint(
            x: a * start.x + b * control1.x + c * control2.x + d * end.x,
            y: a * start.y + b * control1.y + c * control2.y + d * end.y
        )
    }

    private func derivative(at t: Double) -> CanvasPoint {
        let u = 1 - t
        let a = 3 * u * u, b = 6 * u * t, c = 3 * t * t
        return CanvasPoint(
            x: a * (control1.x - start.x) + b * (control2.x - control1.x) + c * (end.x - control2.x),
            y: a * (control1.y - start.y) + b * (control2.y - control1.y) + c * (end.y - control2.y)
        )
    }

    private func piece(from t0: Double, to t1: Double) -> BezierCurve {
        let p0 = point(at: t0), p3 = point(at: t1)
        let d0 = derivative(at: t0), d3 = derivative(at: t1)
        let third = (t1 - t0) / 3
        return BezierCurve(
            start: p0,
            control1: CanvasPoint(x: p0.x + d0.x * third, y: p0.y + d0.y * third),
            control2: CanvasPoint(x: p3.x - d3.x * third, y: p3.y - d3.y * third),
            end: p3
        )
    }

    /// Length by Gauss-Legendre quadrature with five points, exact enough for the slightly bent pieces.
    private var arcLength: Double {
        let nodes = [(0.0, 0.5688888888888889), (0.5384693101056831, 0.47862867049936647), (0.9061798459386640, 0.23692688505618908)]
        var sum = 0.0
        for (x, weight) in nodes {
            sum += weight * speed(at: 0.5 + x / 2)
            if x > 0 { sum += weight * speed(at: 0.5 - x / 2) }
        }
        return sum / 2
    }

    private func speed(at t: Double) -> Double {
        let d = derivative(at: t)
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    private func distance(_ a: CanvasPoint, _ b: CanvasPoint) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }
}
