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

    /// Exact tight bounding box of the cubic curve by solving dx/dt = 0 and dy/dt = 0 analytically.
    public var exactBounds: CanvasRect {
        var minX = min(start.x, end.x)
        var maxX = max(start.x, end.x)
        var minY = min(start.y, end.y)
        var maxY = max(start.y, end.y)

        func include(_ pt: CanvasPoint) {
            minX = min(minX, pt.x)
            maxX = max(maxX, pt.x)
            minY = min(minY, pt.y)
            maxY = max(maxY, pt.y)
        }

        func solveAxis(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double) {
            let a = 3 * (-p0 + 3 * p1 - 3 * p2 + p3)
            let b = 6 * (p0 - 2 * p1 + p2)
            let c = 3 * (p1 - p0)
            if abs(a) < 1e-9 {
                if abs(b) > 1e-9 {
                    let t = -c / b
                    if t > 0 && t < 1 { include(point(at: t)) }
                }
                return
            }
            let disc = b * b - 4 * a * c
            if disc >= 0 {
                let s = disc.squareRoot()
                let t1 = (-b - s) / (2 * a)
                let t2 = (-b + s) / (2 * a)
                if t1 > 0 && t1 < 1 { include(point(at: t1)) }
                if t2 > 0 && t2 < 1 { include(point(at: t2)) }
            }
        }

        solveAxis(start.x, control1.x, control2.x, end.x)
        solveAxis(start.y, control1.y, control2.y, end.y)
        return CanvasRect(left: minX, top: minY, right: maxX, bottom: maxY)
    }

    public func point(at t: Double) -> CanvasPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CanvasPoint(
            x: a * start.x + b * control1.x + c * control2.x + d * end.x,
            y: a * start.y + b * control1.y + c * control2.y + d * end.y
        )
    }

    public func derivative(at t: Double) -> CanvasPoint {
        let u = 1 - t
        let a = 3 * u * u, b = 6 * u * t, c = 3 * t * t
        return CanvasPoint(
            x: a * (control1.x - start.x) + b * (control2.x - control1.x) + c * (end.x - control2.x),
            y: a * (control1.y - start.y) + b * (control2.y - control1.y) + c * (end.y - control2.y)
        )
    }

    /// Shortest Euclidean distance from `point` to this cubic curve (piecewise linear approximation).
    public func distance(to point: CanvasPoint, segments: Int = 24) -> Double {
        var best = Double.greatestFiniteMagnitude
        var prev = start
        for i in 1...segments {
            let next = self.point(at: Double(i) / Double(segments))
            let dx = next.x - prev.x
            let dy = next.y - prev.y
            let lenSq = dx * dx + dy * dy
            let d: Double
            if lenSq < 1e-12 {
                d = hypot(point.x - prev.x, point.y - prev.y)
            } else {
                let t = max(0, min(1, ((point.x - prev.x) * dx + (point.y - prev.y) * dy) / lenSq))
                d = hypot(point.x - (prev.x + t * dx), point.y - (prev.y + t * dy))
            }
            if d < best { best = d }
            prev = next
        }
        return best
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

// MARK: - Shared Smart Cross-Link Geometry (mirrors packages/core/src/crossLinks.ts)

public enum CrossLinkPortSide: String, Codable, Equatable {
    case top
    case right
    case bottom
    case left

    var isHorizontal: Bool { self == .left || self == .right }

    var outwardNormal: CanvasPoint {
        switch self {
        case .top: return CanvasPoint(x: 0, y: -1)
        case .right: return CanvasPoint(x: 1, y: 0)
        case .bottom: return CanvasPoint(x: 0, y: 1)
        case .left: return CanvasPoint(x: -1, y: 0)
        }
    }
}

public enum CrossLinkEnd: String, Equatable {
    case from
    case to
}

public struct CrossLinkPreferredSides: Equatable {
    public let fromSide: CrossLinkPortSide
    public let toSide: CrossLinkPortSide

    public init(fromSide: CrossLinkPortSide, toSide: CrossLinkPortSide) {
        self.fromSide = fromSide
        self.toSide = toSide
    }
}

public struct CrossLinkRoute: Equatable {
    public let id: String
    public let fromId: String
    public let toId: String
    public let fromSide: CrossLinkPortSide
    public let toSide: CrossLinkPortSide
    public let curve: BezierCurve
    public let midpoint: CanvasPoint
    public let labelPoint: CanvasPoint
    public let labelRect: CanvasRect?
    public let arrowLeft: CanvasPoint
    public let arrowRight: CanvasPoint
    public let bounds: CanvasRect

    public init(
        id: String,
        fromId: String,
        toId: String,
        fromSide: CrossLinkPortSide,
        toSide: CrossLinkPortSide,
        curve: BezierCurve,
        midpoint: CanvasPoint,
        labelPoint: CanvasPoint,
        labelRect: CanvasRect?,
        arrowLeft: CanvasPoint,
        arrowRight: CanvasPoint,
        bounds: CanvasRect
    ) {
        self.id = id
        self.fromId = fromId
        self.toId = toId
        self.fromSide = fromSide
        self.toSide = toSide
        self.curve = curve
        self.midpoint = midpoint
        self.labelPoint = labelPoint
        self.labelRect = labelRect
        self.arrowLeft = arrowLeft
        self.arrowRight = arrowRight
        self.bounds = bounds
    }
}

public struct CrossLinkPreview: Equatable {
    public let curve: BezierCurve
    public let arrowLeft: CanvasPoint
    public let arrowRight: CanvasPoint
    public let bounds: CanvasRect
}

public enum CrossLinkGeometry {
    public static let sideHysteresis: Double = 24.0
    public static let directionHysteresis: Double = 8.0
    public static let hitTolerancePt: Double = 8.0
    public static let handleRadiusPt: Double = 6.0

    private static let portCornerInsetMax: Double = 14.0
    private static let portCornerInsetRatio: Double = 0.22
    private static let portMaxSpacing: Double = 18.0
    private static let parallelBowStep: Double = 36.0
    private static let obstacleClearance: Double = 34.0
    private static let obstaclePad: Double = 3.0
    private static let maxObstacleAvoidanceDist: Double = 2500.0
    private static let selfInset: Double = 1.5
    private static let arrowLength: Double = 8.0
    private static let arrowHalfWidth: Double = 4.2
    private static let handlePad: Double = 12.0
    private static let labelHeight: Double = 22.0
    private static let labelGap: Double = 4.0
    private static let labelCandidateTs: [Double] = [0.5, 0.38, 0.62, 0.28, 0.72]

    private static func sideAnchor(_ rect: CanvasRect, side: CrossLinkPortSide, offset: Double = 0) -> CanvasPoint {
        switch side {
        case .top: return CanvasPoint(x: rect.midX + offset, y: rect.top)
        case .bottom: return CanvasPoint(x: rect.midX + offset, y: rect.bottom)
        case .left: return CanvasPoint(x: rect.left, y: rect.midY + offset)
        case .right: return CanvasPoint(x: rect.right, y: rect.midY + offset)
        }
    }

    private static func expanded(_ rect: CanvasRect, by pad: Double) -> CanvasRect {
        CanvasRect(left: rect.left - pad, top: rect.top - pad, right: rect.right + pad, bottom: rect.bottom + pad)
    }

    private static func contains(_ rect: CanvasRect, point: CanvasPoint) -> Bool {
        point.x >= rect.left && point.x <= rect.right && point.y >= rect.top && point.y <= rect.bottom
    }

    private static func segmentIntersectsRect(_ a: CanvasPoint, _ b: CanvasPoint, _ r: CanvasRect) -> Bool {
        if max(a.x, b.x) < r.left || min(a.x, b.x) > r.right || max(a.y, b.y) < r.top || min(a.y, b.y) > r.bottom {
            return false
        }
        let dx = b.x - a.x
        let dy = b.y - a.y
        var t0 = 0.0
        var t1 = 1.0

        func clip(_ p: Double, _ q: Double) -> Bool {
            if abs(p) < 1e-12 { return q >= 0 }
            let t = q / p
            if p < 0 {
                if t > t1 { return false }
                if t > t0 { t0 = t }
            } else {
                if t < t0 { return false }
                if t < t1 { t1 = t }
            }
            return true
        }

        return clip(-dx, a.x - r.left)
            && clip(dx, r.right - a.x)
            && clip(-dy, a.y - r.top)
            && clip(dy, r.bottom - a.y)
    }

    private static func curveIntersectsRect(_ curve: BezierCurve, _ rect: CanvasRect, segments: Int = 10) -> Bool {
        guard rect.left < rect.right && rect.top < rect.bottom else { return false }
        guard curve.exactBounds.touches(rect) else { return false }
        var prev = curve.start
        for i in 1...segments {
            let next = curve.point(at: Double(i) / Double(segments))
            if segmentIntersectsRect(prev, next, rect) { return true }
            prev = next
        }
        return false
    }

    private static func curveEntersOwnNode(_ curve: BezierCurve, _ rect: CanvasRect) -> Bool {
        let insetX = min(selfInset, rect.width * 0.25)
        let insetY = min(selfInset, rect.height * 0.25)
        let inner = CanvasRect(
            left: rect.left + insetX, top: rect.top + insetY,
            right: rect.right - insetX, bottom: rect.bottom - insetY
        )
        return curveIntersectsRect(curve, inner, segments: 12)
    }

    private static func approxCurveLength(_ curve: BezierCurve) -> Double {
        var len = 0.0
        var prev = curve.start
        for i in 1...8 {
            let next = curve.point(at: Double(i) / 8.0)
            len += hypot(next.x - prev.x, next.y - prev.y)
            prev = next
        }
        return len
    }

    private static func computeArrowWings(_ curve: BezierCurve) -> (left: CanvasPoint, right: CanvasPoint) {
        var tx = 3 * (curve.end.x - curve.control2.x)
        var ty = 3 * (curve.end.y - curve.control2.y)
        var tLen = hypot(tx, ty)
        if tLen < 1e-6 {
            let nearEnd = curve.point(at: 0.99)
            tx = curve.end.x - nearEnd.x
            ty = curve.end.y - nearEnd.y
            tLen = hypot(tx, ty)
        }
        if tLen < 1e-6 {
            tx = curve.end.x - curve.start.x
            ty = curve.end.y - curve.start.y
            tLen = max(1e-6, hypot(tx, ty))
        }
        let ux = tx / tLen
        let uy = ty / tLen
        return (
            left: CanvasPoint(
                x: curve.end.x - ux * arrowLength - uy * arrowHalfWidth,
                y: curve.end.y - uy * arrowLength + ux * arrowHalfWidth
            ),
            right: CanvasPoint(
                x: curve.end.x - ux * arrowLength + uy * arrowHalfWidth,
                y: curve.end.y - uy * arrowLength - ux * arrowHalfWidth
            )
        )
    }

    private static func buildCurve(
        p0: CanvasPoint,
        p3: CanvasPoint,
        fromSide: CrossLinkPortSide,
        toSide: CrossLinkPortSide,
        archApex: Double? = nil,
        parallelBow: Double = 0
    ) -> BezierCurve {
        let n0 = fromSide.outwardNormal
        let n3 = toSide.outwardNormal
        let dx = p3.x - p0.x
        let dy = p3.y - p0.y
        let dist = hypot(dx, dy)

        var p1: CanvasPoint
        var p2: CanvasPoint

        if fromSide == toSide {
            switch fromSide {
            case .right:
                let minClear = max(obstacleClearance, abs(dx) * 0.35 + 16, abs(dy) * 0.14 + 24)
                let baseApex = max(p0.x, p3.x) + minClear
                let apexX = max(baseApex, archApex ?? baseApex) + parallelBow
                p1 = CanvasPoint(x: apexX, y: p0.y)
                p2 = CanvasPoint(x: apexX, y: p3.y)
            case .left:
                let minClear = max(obstacleClearance, abs(dx) * 0.35 + 16, abs(dy) * 0.14 + 24)
                let baseApex = min(p0.x, p3.x) - minClear
                let apexX = min(baseApex, archApex ?? baseApex) - parallelBow
                p1 = CanvasPoint(x: apexX, y: p0.y)
                p2 = CanvasPoint(x: apexX, y: p3.y)
            case .top:
                let minClear = max(obstacleClearance, abs(dy) * 0.35 + 16, abs(dx) * 0.14 + 24)
                let baseApex = min(p0.y, p3.y) - minClear
                let apexY = min(baseApex, archApex ?? baseApex) - parallelBow
                p1 = CanvasPoint(x: p0.x, y: apexY)
                p2 = CanvasPoint(x: p3.x, y: apexY)
            case .bottom:
                let minClear = max(obstacleClearance, abs(dy) * 0.35 + 16, abs(dx) * 0.14 + 24)
                let baseApex = max(p0.y, p3.y) + minClear
                let apexY = max(baseApex, archApex ?? baseApex) + parallelBow
                p1 = CanvasPoint(x: p0.x, y: apexY)
                p2 = CanvasPoint(x: p3.x, y: apexY)
            }
            return BezierCurve(start: p0, control1: p1, control2: p2, end: p3)
        }

        if fromSide.isHorizontal && toSide.isHorizontal {
            let span = abs(dx)
            let desired = max(24.0, dist * 0.35)
            let handle = span > 1 ? min(desired, span * 0.92) : max(18.0, dist * 0.3)
            p1 = CanvasPoint(x: p0.x + n0.x * handle, y: p0.y)
            p2 = CanvasPoint(x: p3.x + n3.x * handle, y: p3.y)
        } else if !fromSide.isHorizontal && !toSide.isHorizontal {
            let span = abs(dy)
            let desired = max(24.0, dist * 0.35)
            let handle = span > 1 ? min(desired, span * 0.92) : max(18.0, dist * 0.3)
            p1 = CanvasPoint(x: p0.x, y: p0.y + n0.y * handle)
            p2 = CanvasPoint(x: p3.x, y: p3.y + n3.y * handle)
        } else {
            let hx = abs(dx) > 1 ? min(max(16.0, abs(dx) * 0.6), abs(dx) * 0.95) : 24.0
            let hy = abs(dy) > 1 ? min(max(16.0, abs(dy) * 0.6), abs(dy) * 0.95) : 24.0
            p1 = fromSide.isHorizontal
                ? CanvasPoint(x: p0.x + n0.x * hx, y: p0.y)
                : CanvasPoint(x: p0.x, y: p0.y + n0.y * hy)
            p2 = toSide.isHorizontal
                ? CanvasPoint(x: p3.x + n3.x * hx, y: p3.y)
                : CanvasPoint(x: p3.x, y: p3.y + n3.y * hy)
        }

        if abs(parallelBow) > 0.01 && dist > 1e-3 {
            let perpX = -dy / dist
            let perpY = dx / dist
            p1 = CanvasPoint(x: p1.x + perpX * parallelBow, y: p1.y + perpY * parallelBow)
            p2 = CanvasPoint(x: p2.x + perpX * parallelBow, y: p2.y + perpY * parallelBow)
        }

        return BezierCurve(start: p0, control1: p1, control2: p2, end: p3)
    }

    private static func choosePrimaryFacingSides(
        fromRect: CanvasRect,
        toRect: CanvasRect,
        preferred: CrossLinkPreferredSides?
    ) -> (fromSide: CrossLinkPortSide, toSide: CrossLinkPortSide, gapX: Double, gapY: Double) {
        let dx = toRect.midX - fromRect.midX
        let dy = toRect.midY - fromRect.midY
        let sepRight = toRect.left - fromRect.right
        let sepLeft = fromRect.left - toRect.right
        let gapX = max(sepRight, sepLeft)
        let sepBottom = toRect.top - fromRect.bottom
        let sepTop = fromRect.top - toRect.bottom
        let gapY = max(sepBottom, sepTop)

        var goRight = dx >= 0
        if let pref = preferred,
           pref.fromSide.isHorizontal,
           pref.fromSide != pref.toSide,
           abs(dx) < directionHysteresis {
            goRight = pref.fromSide == .right
        }
        let horizFrom: CrossLinkPortSide = goRight ? .right : .left
        let horizTo: CrossLinkPortSide = goRight ? .left : .right

        var goDown = dy >= 0
        if let pref = preferred,
           !pref.fromSide.isHorizontal,
           pref.fromSide != pref.toSide,
           abs(dy) < directionHysteresis {
            goDown = pref.fromSide == .bottom
        }
        let vertFrom: CrossLinkPortSide = goDown ? .bottom : .top
        let vertTo: CrossLinkPortSide = goDown ? .top : .bottom

        if gapY >= 0 && gapX < 0 {
            return (vertFrom, vertTo, gapX, gapY)
        }
        if gapX >= 0 && gapY < 0 {
            return (horizFrom, horizTo, gapX, gapY)
        }
        if gapX >= 0 && gapY >= 0 {
            if let pref = preferred {
                let prefHoriz = pref.fromSide.isHorizontal && pref.toSide.isHorizontal && pref.fromSide != pref.toSide
                let prefVert = !pref.fromSide.isHorizontal && !pref.toSide.isHorizontal && pref.fromSide != pref.toSide
                if prefHoriz && gapY <= gapX + sideHysteresis {
                    return (horizFrom, horizTo, gapX, gapY)
                }
                if prefVert && gapX <= gapY + sideHysteresis {
                    return (vertFrom, vertTo, gapX, gapY)
                }
            }
            if gapX >= gapY {
                return (horizFrom, horizTo, gapX, gapY)
            }
            return (vertFrom, vertTo, gapX, gapY)
        }

        if let pref = preferred, pref.fromSide != pref.toSide {
            if pref.fromSide.isHorizontal && pref.toSide.isHorizontal {
                return (horizFrom, horizTo, gapX, gapY)
            }
            if !pref.fromSide.isHorizontal && !pref.toSide.isHorizontal {
                return (vertFrom, vertTo, gapX, gapY)
            }
        }
        let avgW = max(1.0, (fromRect.width + toRect.width) / 2.0)
        let avgH = max(1.0, (fromRect.height + toRect.height) / 2.0)
        if abs(dx) / avgW >= abs(dy) / avgH {
            return (horizFrom, horizTo, gapX, gapY)
        }
        return (vertFrom, vertTo, gapX, gapY)
    }

    private final class ObstacleGrid {
        private var ids: [String] = []
        private var rects: [CanvasRect] = []
        private var bounds = CanvasRect(left: 0, top: 0, right: 0, bottom: 0)
        private var cellSize = 256.0
        private var columns = 0
        private var rows = 0
        private var starts: [Int] = []
        private var entries: [Int] = []
        private var stamps: [Int] = []
        private var currentStamp = 0

        init(nodeRects: [String: CanvasRect]) {
            ids.reserveCapacity(nodeRects.count)
            rects.reserveCapacity(nodeRects.count)
            var minX = Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude

            for (id, r) in nodeRects {
                ids.append(id)
                rects.append(r)
                if r.left < minX { minX = r.left }
                if r.top < minY { minY = r.top }
                if r.right > maxX { maxX = r.right }
                if r.bottom > maxY { maxY = r.bottom }
            }
            guard !ids.isEmpty, minX.isFinite else { return }

            bounds = CanvasRect(left: minX, top: minY, right: maxX, bottom: maxY)
            let w = maxX - minX
            let h = maxY - minY
            let limit = Double(max(1024, ids.count * 4))
            while (w / cellSize + 1) * (h / cellSize + 1) > limit { cellSize *= 2 }
            columns = Int(w / cellSize) + 1
            rows = Int(h / cellSize) + 1

            var counts = [Int](repeating: 0, count: columns * rows + 1)
            for r in rects { forEachCell(in: r) { counts[$0 + 1] += 1 } }
            for c in 1..<counts.count { counts[c] += counts[c - 1] }
            starts = counts
            entries = [Int](repeating: 0, count: counts[counts.count - 1])
            for (idx, r) in rects.enumerated() {
                forEachCell(in: r) { cell in
                    entries[counts[cell]] = idx
                    counts[cell] += 1
                }
            }
            stamps = [Int](repeating: 0, count: ids.count)
        }

        private func cellIndex(_ value: Double, from start: Double, count: Int) -> Int {
            let pos = (value - start) / cellSize
            return pos >= Double(count) ? count - 1 : (pos > 0 ? Int(pos) : 0)
        }

        private func forEachCell(in area: CanvasRect, _ body: (Int) -> Void) {
            guard columns > 0, area.right >= bounds.left, area.left <= bounds.right,
                  area.bottom >= bounds.top, area.top <= bounds.bottom else { return }
            let left = cellIndex(area.left, from: bounds.left, count: columns)
            let right = cellIndex(area.right, from: bounds.left, count: columns)
            let top = cellIndex(area.top, from: bounds.top, count: rows)
            let bottom = cellIndex(area.bottom, from: bounds.top, count: rows)
            for row in top...bottom {
                let base = row * columns
                for col in left...right { body(base + col) }
            }
        }

        private func nextStamp() -> Int {
            currentStamp += 1
            if currentStamp >= 0x7fff_fff0 {
                for i in stamps.indices { stamps[i] = 0 }
                currentStamp = 1
            }
            return currentStamp
        }

        func inspectCurveObstacles(
            _ curve: BezierCurve,
            fromId: String,
            toId: String,
            maxHits: Int = Int.max
        ) -> (count: Int, hitBounds: CanvasRect?) {
            guard columns > 0 else { return (0, nil) }
            let stamp = nextStamp()
            var count = 0
            var hitBounds: CanvasRect?

            let segments = 8
            var prev = curve.start
            for s in 1...segments {
                let next = curve.point(at: Double(s) / Double(segments))
                let segArea = CanvasRect(
                    left: min(prev.x, next.x) - obstaclePad,
                    top: min(prev.y, next.y) - obstaclePad,
                    right: max(prev.x, next.x) + obstaclePad,
                    bottom: max(prev.y, next.y) + obstaclePad
                )
                if segArea.right >= bounds.left && segArea.left <= bounds.right
                    && segArea.bottom >= bounds.top && segArea.top <= bounds.bottom {
                    let leftCol = cellIndex(segArea.left, from: bounds.left, count: columns)
                    let rightCol = cellIndex(segArea.right, from: bounds.left, count: columns)
                    let topRow = cellIndex(segArea.top, from: bounds.top, count: rows)
                    let bottomRow = cellIndex(segArea.bottom, from: bounds.top, count: rows)
                    for row in topRow...bottomRow {
                        let base = row * columns
                        for col in leftCol...rightCol {
                            let cell = base + col
                            for pos in starts[cell]..<starts[cell + 1] {
                                let idx = entries[pos]
                                if stamps[idx] == stamp { continue }
                                let id = ids[idx]
                                if id == fromId || id == toId {
                                    stamps[idx] = stamp
                                    continue
                                }
                                let r = rects[idx]
                                let padded = CrossLinkGeometry.expanded(r, by: obstaclePad)
                                if CrossLinkGeometry.segmentIntersectsRect(prev, next, padded) {
                                    stamps[idx] = stamp
                                    count += 1
                                    hitBounds = hitBounds.map { $0.union(r) } ?? r
                                    if count >= maxHits { return (count, hitBounds) }
                                }
                            }
                        }
                    }
                }
                prev = next
            }
            return (count, hitBounds)
        }

        func countRectObstacles(_ area: CanvasRect, fromId: String, toId: String) -> Int {
            guard columns > 0 else { return 0 }
            let stamp = nextStamp()
            var count = 0
            forEachCell(in: area) { cell in
                for pos in starts[cell]..<starts[cell + 1] {
                    let idx = entries[pos]
                    if stamps[idx] == stamp { continue }
                    stamps[idx] = stamp
                    let id = ids[idx]
                    if id == fromId || id == toId { continue }
                    if area.touches(rects[idx]) { count += 1 }
                }
            }
            return count
        }
    }

    private struct PlannedLink {
        let link: CrossLink
        let fromRect: CanvasRect
        let toRect: CanvasRect
        let fromSide: CrossLinkPortSide
        let toSide: CrossLinkPortSide
        let archApex: Double?
        var fromOffset: Double = 0
        var toOffset: Double = 0
        var parallelIndex: Int = 0
        var parallelCount: Int = 1
    }

    private struct PortSlot {
        let planIndex: Int
        let end: CrossLinkEnd
        let sortCoord: Double
        let linkId: String
    }

    public static func computeRoutes(
        links: [CrossLink],
        nodeRects: [String: CanvasRect],
        preferredSides: [String: CrossLinkPreferredSides]? = nil,
        avoidObstacles: Bool = true
    ) -> [CrossLinkRoute] {
        let activeLinks = links.filter { $0.fromId != $0.toId && nodeRects[$0.fromId] != nil && nodeRects[$0.toId] != nil }
        guard !activeLinks.isEmpty else { return [] }

        let grid = avoidObstacles ? ObstacleGrid(nodeRects: nodeRects) : nil

        // Stage 1: Facing side selection + obstacle avoidance
        var planned: [PlannedLink] = []
        planned.reserveCapacity(activeLinks.count)

        for link in activeLinks {
            let fromRect = nodeRects[link.fromId]!
            let toRect = nodeRects[link.toId]!
            let preferred = preferredSides?[link.id]
            let primary = choosePrimaryFacingSides(fromRect: fromRect, toRect: toRect, preferred: preferred)

            var chosenFrom = primary.fromSide
            var chosenTo = primary.toSide
            var chosenApex: Double? = nil

            if let grid = grid, hypot(toRect.midX - fromRect.midX, toRect.midY - fromRect.midY) <= maxObstacleAvoidanceDist {
                if let pref = preferred {
                    let prefCurve = buildCurve(
                        p0: sideAnchor(fromRect, side: pref.fromSide),
                        p3: sideAnchor(toRect, side: pref.toSide),
                        fromSide: pref.fromSide,
                        toSide: pref.toSide
                    )
                    let primaryCurve = buildCurve(
                        p0: sideAnchor(fromRect, side: primary.fromSide),
                        p3: sideAnchor(toRect, side: primary.toSide),
                        fromSide: primary.fromSide,
                        toSide: primary.toSide
                    )
                    let primaryObs = grid.inspectCurveObstacles(primaryCurve, fromId: link.fromId, toId: link.toId)
                    if pref.fromSide == pref.toSide,
                       primaryObs.count > 0,
                       !curveEntersOwnNode(prefCurve, fromRect),
                       !curveEntersOwnNode(prefCurve, toRect) {
                        chosenFrom = pref.fromSide
                        chosenTo = pref.toSide
                        if let obsBox = primaryObs.hitBounds {
                            switch chosenFrom {
                            case .right: chosenApex = obsBox.right + obstacleClearance
                            case .left: chosenApex = obsBox.left - obstacleClearance
                            case .top: chosenApex = obsBox.top - obstacleClearance
                            case .bottom: chosenApex = obsBox.bottom + obstacleClearance
                            }
                        }
                    }
                } else {
                    let primaryCurve = buildCurve(
                        p0: sideAnchor(fromRect, side: primary.fromSide),
                        p3: sideAnchor(toRect, side: primary.toSide),
                        fromSide: primary.fromSide,
                        toSide: primary.toSide
                    )
                    let primaryObs = grid.inspectCurveObstacles(primaryCurve, fromId: link.fromId, toId: link.toId)

                    if primaryObs.count > 0, let obsBox = primaryObs.hitBounds {
                        let directLen = approxCurveLength(primaryCurve)
                        let maxDetourLen = directLen * 3.0 + 450.0
                        let dx = toRect.midX - fromRect.midX
                        let dy = toRect.midY - fromRect.midY
                        let hFrom: CrossLinkPortSide = dx >= 0 ? .right : .left
                        let hTo: CrossLinkPortSide = dx >= 0 ? .left : .right
                        let vFrom: CrossLinkPortSide = dy >= 0 ? .bottom : .top
                        let vTo: CrossLinkPortSide = dy >= 0 ? .top : .bottom

                        var candidates: [(fromSide: CrossLinkPortSide, toSide: CrossLinkPortSide, apex: Double?, priority: Int)] = []
                        if primary.gapX >= 0 && primary.gapY >= 0 {
                            if primary.fromSide.isHorizontal {
                                candidates.append((vFrom, vTo, nil, 1))
                            } else {
                                candidates.append((hFrom, hTo, nil, 1))
                            }
                            candidates.append((hFrom, vTo, nil, 2))
                            candidates.append((vFrom, hTo, nil, 2))
                        }

                        if !primary.fromSide.isHorizontal {
                            candidates.append((.right, .right, obsBox.right + obstacleClearance, 3))
                            candidates.append((.left, .left, obsBox.left - obstacleClearance, 3))
                        } else {
                            candidates.append((.top, .top, obsBox.top - obstacleClearance, 3))
                            candidates.append((.bottom, .bottom, obsBox.bottom + obstacleClearance, 3))
                        }

                        var bestHits = primaryObs.count
                        var bestScore = Double(primaryObs.count) * 100_000.0 + directLen

                        for cand in candidates {
                            let p0 = sideAnchor(fromRect, side: cand.fromSide)
                            let p3 = sideAnchor(toRect, side: cand.toSide)
                            let curve = buildCurve(
                                p0: p0, p3: p3,
                                fromSide: cand.fromSide, toSide: cand.toSide,
                                archApex: cand.apex
                            )
                            if curveEntersOwnNode(curve, fromRect) || curveEntersOwnNode(curve, toRect) { continue }
                            let len = approxCurveLength(curve)
                            if len > maxDetourLen { continue }
                            let obs = grid.inspectCurveObstacles(curve, fromId: link.fromId, toId: link.toId, maxHits: bestHits + 1)
                            if obs.count >= primaryObs.count || obs.count > bestHits { continue }
                            let score = Double(obs.count) * 100_000.0 + Double(cand.priority) * 40.0 + len
                            if obs.count < bestHits || (obs.count == bestHits && score < bestScore) {
                                bestHits = obs.count
                                bestScore = score
                                chosenFrom = cand.fromSide
                                chosenTo = cand.toSide
                                chosenApex = cand.apex
                            }
                        }
                    }
                }
            }

            planned.append(PlannedLink(
                link: link,
                fromRect: fromRect,
                toRect: toRect,
                fromSide: chosenFrom,
                toSide: chosenTo,
                archApex: chosenApex
            ))
        }

        // Stage 2a: Port spreading on shared node sides
        var portBuckets: [String: [PortSlot]] = [:]
        func addPortSlot(nodeId: String, side: CrossLinkPortSide, planIndex: Int, end: CrossLinkEnd, otherRect: CanvasRect, linkId: String) {
            let key = "\(nodeId)|\(side.rawValue)"
            let coord = side.isHorizontal ? otherRect.midY : otherRect.midX
            portBuckets[key, default: []].append(PortSlot(planIndex: planIndex, end: end, sortCoord: coord, linkId: linkId))
        }

        for i in planned.indices {
            let p = planned[i]
            addPortSlot(nodeId: p.link.fromId, side: p.fromSide, planIndex: i, end: .from, otherRect: p.toRect, linkId: p.link.id)
            addPortSlot(nodeId: p.link.toId, side: p.toSide, planIndex: i, end: .to, otherRect: p.fromRect, linkId: p.link.id)
        }

        for (key, rawSlots) in portBuckets where rawSlots.count > 1 {
            guard let sep = key.lastIndex(of: "|"),
                  let side = CrossLinkPortSide(rawValue: String(key[key.index(after: sep)...])),
                  let rect = nodeRects[String(key[..<sep])] else { continue }
            let slots = rawSlots.sorted { a, b in
                if abs(a.sortCoord - b.sortCoord) > 0.5 { return a.sortCoord < b.sortCoord }
                if a.linkId != b.linkId { return a.linkId < b.linkId }
                return a.end == .from && b.end == .to
            }
            let sideLen = side.isHorizontal ? rect.height : rect.width
            let inset = min(portCornerInsetMax, sideLen * portCornerInsetRatio)
            let usable = max(0.0, sideLen - 2.0 * inset)
            let step = min(portMaxSpacing, usable / Double(max(1, slots.count - 1)))
            let center = Double(slots.count - 1) / 2.0
            for (idx, slot) in slots.enumerated() {
                let offset = (Double(idx) - center) * step
                if slot.end == .from { planned[slot.planIndex].fromOffset = offset }
                else { planned[slot.planIndex].toOffset = offset }
            }
        }

        // Stage 2b: Parallel separation for multiple links between the exact same pair of nodes
        var pairBuckets: [String: [Int]] = [:]
        for i in planned.indices {
            let f = planned[i].link.fromId
            let t = planned[i].link.toId
            let key = f < t ? "\(f)|\(t)" : "\(t)|\(f)"
            pairBuckets[key, default: []].append(i)
        }
        for (_, rawIndices) in pairBuckets where rawIndices.count > 1 {
            let indices = rawIndices.sorted { planned[$0].link.id < planned[$1].link.id }
            let count = indices.count
            for (j, idx) in indices.enumerated() {
                planned[idx].parallelIndex = j
                planned[idx].parallelCount = count
            }
        }

        // Stage 3 & 4: Final curves, label de-overlapping, arrowheads & exact bounds
        var placedLabelRects: [CanvasRect] = []
        var routes: [CrossLinkRoute] = []
        routes.reserveCapacity(planned.count)

        for p in planned {
            let p0 = sideAnchor(p.fromRect, side: p.fromSide, offset: p.fromOffset)
            let p3 = sideAnchor(p.toRect, side: p.toSide, offset: p.toOffset)
            var parallelBow = 0.0
            if p.parallelCount > 1 {
                if p.fromSide == p.toSide {
                    parallelBow = Double(p.parallelIndex) * 26.0
                } else {
                    let dirSign = p.link.fromId < p.link.toId ? 1.0 : -1.0
                    parallelBow = (Double(p.parallelIndex) - Double(p.parallelCount - 1) / 2.0) * parallelBowStep * dirSign
                }
            }

            let curve = buildCurve(
                p0: p0, p3: p3,
                fromSide: p.fromSide, toSide: p.toSide,
                archApex: p.archApex, parallelBow: parallelBow
            )
            let midpoint = curve.point(at: 0.5)
            let wings = computeArrowWings(curve)

            let trimmed = p.link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            var labelPoint = midpoint
            var labelRect: CanvasRect? = nil

            if !trimmed.isEmpty {
                let pillW = max(36.0, Double(trimmed.utf16.count) * 7.0 + 18.0)
                let pillHalfW = pillW / 2.0
                let pillHalfH = labelHeight / 2.0

                var bestPoint = midpoint
                var bestRect = CanvasRect(
                    left: midpoint.x - pillHalfW, top: midpoint.y - pillHalfH,
                    right: midpoint.x + pillHalfW, bottom: midpoint.y + pillHalfH
                )
                var bestPenalty = Int.max

                func evaluateLabelCandidate(_ pt: CanvasPoint, extraPenalty: Int) -> Int {
                    let candRect = CanvasRect(
                        left: pt.x - pillHalfW, top: pt.y - pillHalfH,
                        right: pt.x + pillHalfW, bottom: pt.y + pillHalfH
                    )
                    let paddedCand = expanded(candRect, by: labelGap)
                    var penalty = extraPenalty
                    for existing in placedLabelRects where paddedCand.touches(existing) {
                        penalty += 100
                    }
                    if paddedCand.touches(p.fromRect) { penalty += 50 }
                    if paddedCand.touches(p.toRect) { penalty += 50 }
                    if let grid = grid {
                        penalty += grid.countRectObstacles(paddedCand, fromId: p.link.fromId, toId: p.link.toId) * 20
                    }
                    if penalty < bestPenalty {
                        bestPenalty = penalty
                        bestPoint = pt
                        bestRect = candRect
                    }
                    return penalty
                }

                for t in labelCandidateTs {
                    let pt = curve.point(at: t)
                    if evaluateLabelCandidate(pt, extraPenalty: 0) == 0 {
                        break
                    }
                }

                if bestPenalty > 0 {
                    if p.fromSide == p.toSide {
                        let n = p.fromSide.outwardNormal
                        _ = evaluateLabelCandidate(
                            CanvasPoint(
                                x: midpoint.x + n.x * (pillHalfW + 4.0),
                                y: midpoint.y + n.y * (pillHalfH + 4.0)
                            ),
                            extraPenalty: 1
                        )
                    } else {
                        let tan = curve.derivative(at: 0.5)
                        let tanLen = hypot(tan.x, tan.y)
                        if tanLen > 1e-4 {
                            let nx = -tan.y / tanLen
                            let ny = tan.x / tanLen
                            for dir in [1.0, -1.0] {
                                _ = evaluateLabelCandidate(
                                    CanvasPoint(
                                        x: midpoint.x + dir * nx * (pillHalfW + 4.0),
                                        y: midpoint.y + dir * ny * (pillHalfH + 4.0)
                                    ),
                                    extraPenalty: 1
                                )
                            }
                        }
                    }
                }

                labelPoint = bestPoint
                labelRect = bestRect
                placedLabelRects.append(bestRect)
            }

            var bounds = expanded(curve.exactBounds, by: handlePad)
            if let lr = labelRect {
                bounds = bounds.union(expanded(lr, by: 4.0))
            }

            routes.append(CrossLinkRoute(
                id: p.link.id,
                fromId: p.link.fromId,
                toId: p.link.toId,
                fromSide: p.fromSide,
                toSide: p.toSide,
                curve: curve,
                midpoint: midpoint,
                labelPoint: labelPoint,
                labelRect: labelRect,
                arrowLeft: wings.left,
                arrowRight: wings.right,
                bounds: bounds
            ))
        }

        return routes
    }

    public static func computePreview(
        fixedRect: CanvasRect,
        cursorPoint: CanvasPoint,
        targetRect: CanvasRect?,
        draggingEnd: CrossLinkEnd = .to
    ) -> CrossLinkPreview {
        let effectiveTarget = targetRect ?? CanvasRect(
            left: cursorPoint.x, top: cursorPoint.y, right: cursorPoint.x, bottom: cursorPoint.y
        )
        let fromRect = draggingEnd == .to ? fixedRect : effectiveTarget
        let toRect = draggingEnd == .to ? effectiveTarget : fixedRect
        let primary = choosePrimaryFacingSides(fromRect: fromRect, toRect: toRect, preferred: nil)
        let p0 = (draggingEnd == .from && targetRect == nil) ? cursorPoint : sideAnchor(fromRect, side: primary.fromSide)
        let p3 = (draggingEnd == .to && targetRect == nil) ? cursorPoint : sideAnchor(toRect, side: primary.toSide)
        let curve = buildCurve(p0: p0, p3: p3, fromSide: primary.fromSide, toSide: primary.toSide)
        let wings = computeArrowWings(curve)
        return CrossLinkPreview(
            curve: curve,
            arrowLeft: wings.left,
            arrowRight: wings.right,
            bounds: expanded(curve.exactBounds, by: handlePad)
        )
    }

    public static func hitTest(
        point: CanvasPoint,
        routes: [CrossLinkRoute],
        worldTolerance: Double
    ) -> String? {
        var bestId: String? = nil
        var bestDist = worldTolerance

        for route in routes.reversed() {
            guard contains(expanded(route.bounds, by: worldTolerance), point: point) else { continue }
            if let lr = route.labelRect, contains(expanded(lr, by: worldTolerance * 0.5), point: point) {
                return route.id
            }
            let d = route.curve.distance(to: point)
            if d <= bestDist {
                bestDist = d
                bestId = route.id
            }
        }
        return bestId
    }

    public static func hitTestHandle(
        point: CanvasPoint,
        route: CrossLinkRoute,
        worldRadius: Double
    ) -> CrossLinkEnd? {
        let dTo = hypot(point.x - route.curve.end.x, point.y - route.curve.end.y)
        let dFrom = hypot(point.x - route.curve.start.x, point.y - route.curve.start.y)
        if dTo <= worldRadius && dTo <= dFrom { return .to }
        if dFrom <= worldRadius { return .from }
        return nil
    }
}

/// Compatibility wrapper around `CrossLinkGeometry` for callers that compute a single arch in isolation.
public struct CrossLinkArch: Equatable {
    public let curve: BezierCurve
    public let midpoint: CanvasPoint
    public let bounds: CanvasRect

    public static func compute(
        from fromRect: CanvasRect,
        to toRect: CanvasRect,
        rootRect: CanvasRect?,
        label: String = ""
    ) -> CrossLinkArch {
        var rects: [String: CanvasRect] = ["_from": fromRect, "_to": toRect]
        if let rr = rootRect { rects["_root"] = rr }
        let link = CrossLink(id: "_single", fromId: "_from", toId: "_to", label: label, color: nil)
        let route = CrossLinkGeometry.computeRoutes(links: [link], nodeRects: rects).first!
        return CrossLinkArch(curve: route.curve, midpoint: route.labelPoint, bounds: route.bounds)
    }
}
