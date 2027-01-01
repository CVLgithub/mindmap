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

/// Shared geometry for a cross-link arch between two nodes so canvas drawing, export, print and fit
/// all agree on the exact curve and bounding box (F6-11).
public struct CrossLinkArch: Equatable {
    public let curve: BezierCurve
    public let midpoint: CanvasPoint
    /// Tight bounds of the arch curve (plus room for arrowhead and optional label pill).
    public let bounds: CanvasRect

    public static func compute(
        from fromRect: CanvasRect,
        to toRect: CanvasRect,
        rootRect: CanvasRect?,
        label: String = ""
    ) -> CrossLinkArch {
        let rootMidY = rootRect?.midY ?? 0
        let archDownward = (fromRect.midY > rootMidY + 32) && (toRect.midY > rootMidY + 32)

        let p0 = CanvasPoint(x: fromRect.midX, y: archDownward ? fromRect.bottom : fromRect.top)
        let p3 = CanvasPoint(x: toRect.midX, y: archDownward ? toRect.bottom : toRect.top)
        let dist = hypot(p3.x - p0.x, p3.y - p0.y)
        var lift = max(64.0, dist * 0.22)

        if let rr = rootRect {
            let minX = min(p0.x, p3.x)
            let maxX = max(p0.x, p3.x)
            if minX < rr.midX && maxX > rr.midX {
                let neededY = archDownward ? (rr.bottom + 42) : (rr.top - 42)
                let baseMidY = (p0.y + p3.y) / 2
                let clearance = archDownward ? max(0, neededY - baseMidY) : max(0, baseMidY - neededY)
                lift = max(lift, clearance + 28)
            }
        }

        let sign: Double = archDownward ? 1.0 : -1.0
        let p1 = CanvasPoint(x: p0.x, y: p0.y + sign * lift)
        let p2 = CanvasPoint(x: p3.x, y: p3.y + sign * lift)
        let curve = BezierCurve(start: p0, control1: p1, control2: p2, end: p3)
        let mid = curve.point(at: 0.5)

        // Exact cubic y-extremum for the arch (samples + analytic extrema on y(t))
        var minX = min(p0.x, p3.x)
        var maxX = max(p0.x, p3.x)
        var minY = min(p0.y, p3.y)
        var maxY = max(p0.y, p3.y)
        func include(_ pt: CanvasPoint) {
            minX = min(minX, pt.x); maxX = max(maxX, pt.x)
            minY = min(minY, pt.y); maxY = max(maxY, pt.y)
        }
        include(mid)
        // Derivative of y(t) = 3(1-t)^2(p1-p0) + 6(1-t)t(p2-p1) + 3t^2(p3-p2) = at^2 + bt + c
        let a = 3 * (-p0.y + 3 * p1.y - 3 * p2.y + p3.y)
        let b = 6 * (p0.y - 2 * p1.y + p2.y)
        let c = 3 * (p1.y - p0.y)
        if abs(a) < 1e-9 {
            if abs(b) > 1e-9 {
                let t = -c / b
                if t > 0 && t < 1 { include(curve.point(at: t)) }
            }
        } else {
            let disc = b * b - 4 * a * c
            if disc >= 0 {
                let s = disc.squareRoot()
                for t in [(-b - s) / (2 * a), (-b + s) / (2 * a)] where t > 0 && t < 1 {
                    include(curve.point(at: t))
                }
            }
        }

        // Room for arrowhead (10 pt) and optional label pill at midpoint
        let arrowPad = 10.0
        minX -= arrowPad; maxX += arrowPad
        minY -= arrowPad; maxY += arrowPad

        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let pillHalfW = max(24.0, Double(trimmed.count) * 4.2 + 12.0)
            let pillHalfH = 14.0
            minX = min(minX, mid.x - pillHalfW)
            maxX = max(maxX, mid.x + pillHalfW)
            minY = min(minY, mid.y - pillHalfH)
            maxY = max(maxY, mid.y + pillHalfH)
        }

        return CrossLinkArch(
            curve: curve,
            midpoint: mid,
            bounds: CanvasRect(left: minX, top: minY, right: maxX, bottom: maxY)
        )
    }
}
