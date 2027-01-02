import AppKit

/// Crisp 1.5 pt stroke vector icons rendered via `NSImage(size:flipped:drawingHandler:)`.
/// No SF Symbols (`NSImage(systemSymbolName:)` is macOS 11+ and forbidden by DESIGN.md §1).
enum VectorIcon: String {
    case sidebar
    case plus
    case trash
    case restore
    case undo
    case redo
    case zoomIn
    case zoomOut
    case fit
    case sun
    case moon
    case themeAuto
    case inspector
    case childNode
    case siblingNode
    case edit
    case checkCircle
    case checkFilled
    case palette
    case collapse
    case expand
    case crossLink
    case settings
    case search
    case help
    case close
    case image
    case sketch
    case document
    case outline
    case mindmap
    case history
    case eraser
    case download
    case autoLayout
}

enum VectorIcons {
    private static var cache: [String: NSImage] = [:]

    static func image(_ icon: VectorIcon, size: CGFloat = 16, stroke customStroke: CGFloat? = nil, isActive: Bool = false) -> NSImage {
        let strokeKey = customStroke.map { Int(($0 * 100).rounded()) } ?? -1
        let key = "\(icon.rawValue)_\(Int(size * 10))_\(strokeKey)_\(isActive ? 1 : 0)"
        if let cached = cache[key] { return cached }

        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            draw(icon, in: rect, customStroke: customStroke, isActive: isActive)
            return true
        }
        img.isTemplate = true
        cache[key] = img
        return img
    }

    private static func stroke(_ path: NSBezierPath, width: CGFloat = 1.5) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func draw(_ icon: VectorIcon, in rect: NSRect, customStroke: CGFloat?, isActive: Bool) {
        let s = min(rect.width, rect.height)
        let u = s / 16.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * u, y: rect.minY + y * u)
        }
        let lw = customStroke ?? max(1.25, 1.45 * u)

        switch icon {
        case .sidebar:
            let boxRect = NSRect(x: 1.75 * u, y: 2.75 * u, width: 12.5 * u, height: 10.5 * u)
            let box = NSBezierPath(roundedRect: boxRect, xRadius: 2.25 * u, yRadius: 2.25 * u)
            if isActive {
                // Filled left column when the sidebar is open, matching paperless-mac `.navToggle`.
                NSGraphicsContext.saveGraphicsState()
                box.addClip()
                NSRect(x: 1.75 * u, y: 2.75 * u, width: 4.25 * u, height: 10.5 * u).fill()
                NSGraphicsContext.restoreGraphicsState()
                stroke(box, width: lw)
            } else {
                stroke(box, width: lw)
                let div = NSBezierPath()
                div.move(to: pt(6.0, 2.75))
                div.line(to: pt(6.0, 13.25))
                stroke(div, width: lw)
            }

        case .plus:
            let p = NSBezierPath()
            p.move(to: pt(8, 3))
            p.line(to: pt(8, 13))
            p.move(to: pt(3, 8))
            p.line(to: pt(13, 8))
            stroke(p, width: lw)

        case .trash:
            if isActive {
                let lid = NSBezierPath()
                lid.move(to: pt(2.25, 4.25))
                lid.line(to: pt(13.75, 4.25))
                lid.move(to: pt(5.75, 4.25))
                lid.line(to: pt(6.25, 2.25))
                lid.line(to: pt(9.75, 2.25))
                lid.line(to: pt(10.25, 4.25))
                stroke(lid, width: lw)
                if let ctx = NSGraphicsContext.current?.cgContext {
                    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                }
                let body = NSBezierPath()
                body.move(to: pt(3.75, 4.5))
                body.line(to: pt(4.5, 13.5))
                body.line(to: pt(11.5, 13.5))
                body.line(to: pt(12.25, 4.5))
                body.close()
                body.fill()
                stroke(body, width: lw)
                if let ctx = NSGraphicsContext.current?.cgContext {
                    ctx.saveGState()
                    ctx.setBlendMode(.clear)
                    let cuts = NSBezierPath()
                    cuts.move(to: pt(6.75, 7.0))
                    cuts.line(to: pt(6.75, 11.0))
                    cuts.move(to: pt(9.25, 7.0))
                    cuts.line(to: pt(9.25, 11.0))
                    stroke(cuts, width: lw)
                    ctx.restoreGState()
                    ctx.endTransparencyLayer()
                }
            } else {
                let p = NSBezierPath()
                p.move(to: pt(2.5, 4.2))
                p.line(to: pt(13.5, 4.2))
                p.move(to: pt(6, 4.2))
                p.line(to: pt(6.5, 2.4))
                p.line(to: pt(9.5, 2.4))
                p.line(to: pt(10, 4.2))
                p.move(to: pt(4, 4.2))
                p.line(to: pt(4.8, 13.2))
                p.line(to: pt(11.2, 13.2))
                p.line(to: pt(12, 4.2))
                p.move(to: pt(6.7, 6.8))
                p.line(to: pt(6.7, 10.8))
                p.move(to: pt(9.3, 6.8))
                p.line(to: pt(9.3, 10.8))
                stroke(p, width: lw)
            }

        case .restore:
            let p = NSBezierPath()
            p.move(to: pt(3.2, 5.2))
            p.line(to: pt(3.2, 2.4))
            p.move(to: pt(3.2, 5.2))
            p.line(to: pt(6.0, 5.2))
            p.move(to: pt(3.5, 5.0))
            p.curve(to: pt(13.0, 8.2), controlPoint1: pt(5.8, 2.0), controlPoint2: pt(12.2, 3.0))
            p.curve(to: pt(4.5, 12.2), controlPoint1: pt(13.4, 12.5), controlPoint2: pt(7.8, 14.5))
            stroke(p, width: lw)

        case .undo:
            let p = NSBezierPath()
            p.move(to: pt(5.4, 3.4))
            p.line(to: pt(2.4, 6.2))
            p.line(to: pt(5.4, 9.0))
            p.move(to: pt(2.8, 6.2))
            p.line(to: pt(9.6, 6.2))
            p.curve(to: pt(13.2, 9.6), controlPoint1: pt(12.0, 6.2), controlPoint2: pt(13.2, 7.6))
            p.curve(to: pt(9.6, 12.8), controlPoint1: pt(13.2, 11.6), controlPoint2: pt(11.8, 12.8))
            p.line(to: pt(6.5, 12.8))
            stroke(p, width: lw)

        case .redo:
            let p = NSBezierPath()
            p.move(to: pt(10.6, 3.4))
            p.line(to: pt(13.6, 6.2))
            p.line(to: pt(10.6, 9.0))
            p.move(to: pt(13.2, 6.2))
            p.line(to: pt(6.4, 6.2))
            p.curve(to: pt(2.8, 9.6), controlPoint1: pt(4.0, 6.2), controlPoint2: pt(2.8, 7.6))
            p.curve(to: pt(6.4, 12.8), controlPoint1: pt(2.8, 11.6), controlPoint2: pt(4.2, 12.8))
            p.line(to: pt(9.5, 12.8))
            stroke(p, width: lw)

        case .zoomIn:
            let p = NSBezierPath()
            p.move(to: pt(8, 3.5))
            p.line(to: pt(8, 12.5))
            p.move(to: pt(3.5, 8))
            p.line(to: pt(12.5, 8))
            stroke(p, width: lw)

        case .zoomOut:
            let p = NSBezierPath()
            p.move(to: pt(3.5, 8))
            p.line(to: pt(12.5, 8))
            stroke(p, width: lw)

        case .fit:
            let p = NSBezierPath()
            // Four corner brackets
            p.move(to: pt(2.5, 5.5)); p.line(to: pt(2.5, 2.5)); p.line(to: pt(5.5, 2.5))
            p.move(to: pt(10.5, 2.5)); p.line(to: pt(13.5, 2.5)); p.line(to: pt(13.5, 5.5))
            p.move(to: pt(13.5, 10.5)); p.line(to: pt(13.5, 13.5)); p.line(to: pt(10.5, 13.5))
            p.move(to: pt(5.5, 13.5)); p.line(to: pt(2.5, 13.5)); p.line(to: pt(2.5, 10.5))
            stroke(p, width: lw)

        case .sun:
            let sun = NSBezierPath(ovalIn: NSRect(x: 5.2 * u, y: 5.2 * u, width: 5.6 * u, height: 5.6 * u))
            stroke(sun, width: lw)
            let rays = NSBezierPath()
            for i in 0..<8 {
                let angle = CGFloat(i) * .pi / 4.0
                rays.move(to: pt(8 + cos(angle) * 4.5, 8 + sin(angle) * 4.5))
                rays.line(to: pt(8 + cos(angle) * 6.2, 8 + sin(angle) * 6.2))
            }
            stroke(rays, width: lw)

        case .moon:
            let p = NSBezierPath()
            p.move(to: pt(9.8, 2.6))
            p.curve(to: pt(13.2, 10.6), controlPoint1: pt(5.8, 3.6), controlPoint2: pt(6.6, 11.0))
            p.curve(to: pt(3.0, 8.2), controlPoint1: pt(9.6, 14.2), controlPoint2: pt(3.0, 12.2))
            p.curve(to: pt(9.8, 2.6), controlPoint1: pt(3.0, 4.4), controlPoint2: pt(6.2, 2.2))
            stroke(p, width: lw)

        case .themeAuto:
            let circle = NSBezierPath(ovalIn: NSRect(x: 2.4 * u, y: 2.4 * u, width: 11.2 * u, height: 11.2 * u))
            stroke(circle, width: lw)
            let half = NSBezierPath()
            half.move(to: pt(8, 2.5))
            half.curve(to: pt(8, 13.5), controlPoint1: pt(11.8, 2.5), controlPoint2: pt(11.8, 13.5))
            half.close()
            half.fill()

        case .inspector:
            let box = NSBezierPath(roundedRect: NSRect(x: 1.8 * u, y: 2.5 * u, width: 12.4 * u, height: 11 * u), xRadius: 2.2 * u, yRadius: 2.2 * u)
            stroke(box, width: lw)
            let div = NSBezierPath()
            div.move(to: pt(10.4, 2.6))
            div.line(to: pt(10.4, 13.4))
            stroke(div, width: lw)

        case .childNode:
            let leftBox = NSBezierPath(roundedRect: NSRect(x: 1.6 * u, y: 5.5 * u, width: 4.5 * u, height: 5.0 * u), xRadius: 1.4 * u, yRadius: 1.4 * u)
            let rightBox = NSBezierPath(roundedRect: NSRect(x: 9.8 * u, y: 5.5 * u, width: 4.6 * u, height: 5.0 * u), xRadius: 1.4 * u, yRadius: 1.4 * u)
            let line = NSBezierPath()
            line.move(to: pt(6.1, 8))
            line.line(to: pt(9.8, 8))
            stroke(leftBox, width: lw)
            stroke(rightBox, width: lw)
            stroke(line, width: lw)

        case .siblingNode:
            let topBox = NSBezierPath(roundedRect: NSRect(x: 3.0 * u, y: 2.2 * u, width: 10.0 * u, height: 4.4 * u), xRadius: 1.4 * u, yRadius: 1.4 * u)
            let botBox = NSBezierPath(roundedRect: NSRect(x: 3.0 * u, y: 9.4 * u, width: 10.0 * u, height: 4.4 * u), xRadius: 1.4 * u, yRadius: 1.4 * u)
            stroke(topBox, width: lw)
            stroke(botBox, width: lw)

        case .edit:
            let p = NSBezierPath()
            p.move(to: pt(3.0, 13.0))
            p.line(to: pt(4.2, 9.6))
            p.line(to: pt(10.8, 3.0))
            p.line(to: pt(13.0, 5.2))
            p.line(to: pt(6.4, 11.8))
            p.close()
            stroke(p, width: lw)

        case .checkCircle:
            let box = NSBezierPath(roundedRect: NSRect(x: 2.5 * u, y: 2.5 * u, width: 11 * u, height: 11 * u), xRadius: 2.8 * u, yRadius: 2.8 * u)
            stroke(box, width: lw)

        case .checkFilled:
            let box = NSBezierPath(roundedRect: NSRect(x: 2.5 * u, y: 2.5 * u, width: 11 * u, height: 11 * u), xRadius: 2.8 * u, yRadius: 2.8 * u)
            stroke(box, width: lw)
            let check = NSBezierPath()
            check.move(to: pt(5.0, 8.2))
            check.line(to: pt(7.2, 10.5))
            check.line(to: pt(11.2, 5.6))
            stroke(check, width: lw)

        case .palette:
            let c1 = NSBezierPath(ovalIn: NSRect(x: 2.6 * u, y: 2.6 * u, width: 10.8 * u, height: 10.8 * u))
            stroke(c1, width: lw)
            for (cx, cy) in [(5.8, 6.2), (8.2, 5.2), (10.4, 6.8), (6.4, 9.6)] {
                let dot = NSBezierPath(ovalIn: NSRect(x: (CGFloat(cx) - 0.9) * u, y: (CGFloat(cy) - 0.9) * u, width: 1.8 * u, height: 1.8 * u))
                dot.fill()
            }

        case .collapse:
            let p = NSBezierPath()
            p.move(to: pt(3.2, 5.2))
            p.line(to: pt(8.0, 10.4))
            p.line(to: pt(12.8, 5.2))
            stroke(p, width: lw)

        case .expand:
            let p = NSBezierPath()
            p.move(to: pt(5.4, 3.2))
            p.line(to: pt(10.6, 8.0))
            p.line(to: pt(5.4, 12.8))
            stroke(p, width: lw)

        case .crossLink:
            let p = NSBezierPath()
            p.move(to: pt(2.6, 11.4))
            p.curve(to: pt(13.0, 4.6), controlPoint1: pt(4.5, 4.0), controlPoint2: pt(9.5, 11.0))
            p.setLineDash([2.2 * u, 1.8 * u], count: 2, phase: 0)
            stroke(p, width: lw)
            let head = NSBezierPath()
            head.move(to: pt(10.2, 3.8))
            head.line(to: pt(13.4, 4.4))
            head.line(to: pt(12.0, 7.2))
            stroke(head, width: lw)

        case .settings:
            let center = NSBezierPath(ovalIn: NSRect(x: 5.8 * u, y: 5.8 * u, width: 4.4 * u, height: 4.4 * u))
            stroke(center, width: lw)
            let outer = NSBezierPath(ovalIn: NSRect(x: 3.0 * u, y: 3.0 * u, width: 10.0 * u, height: 10.0 * u))
            outer.setLineDash([2.2 * u, 1.7 * u], count: 2, phase: 0)
            stroke(outer, width: lw * 1.15)

        case .search:
            let lens = NSBezierPath(ovalIn: NSRect(x: 2.5 * u, y: 2.5 * u, width: 8.2 * u, height: 8.2 * u))
            stroke(lens, width: lw)
            let handle = NSBezierPath()
            handle.move(to: pt(9.7, 9.7))
            handle.line(to: pt(13.4, 13.4))
            stroke(handle, width: lw)

        case .help:
            let p = NSBezierPath()
            p.move(to: pt(5.6, 5.4))
            p.curve(to: pt(10.4, 5.6), controlPoint1: pt(5.6, 2.8), controlPoint2: pt(10.4, 2.8))
            p.curve(to: pt(8.0, 9.5), controlPoint1: pt(10.4, 7.6), controlPoint2: pt(8.0, 7.6))
            stroke(p, width: lw)
            let dot = NSBezierPath(ovalIn: NSRect(x: 7.2 * u, y: 11.6 * u, width: 1.6 * u, height: 1.6 * u))
            dot.fill()

        case .close:
            let p = NSBezierPath()
            p.move(to: pt(4, 4))
            p.line(to: pt(12, 12))
            p.move(to: pt(12, 4))
            p.line(to: pt(4, 12))
            stroke(p, width: lw)

        case .image:
            let box = NSBezierPath(roundedRect: NSRect(x: 2.0 * u, y: 2.8 * u, width: 12.0 * u, height: 10.4 * u), xRadius: 2.0 * u, yRadius: 2.0 * u)
            stroke(box, width: lw)
            let sun = NSBezierPath(ovalIn: NSRect(x: 4.5 * u, y: 5.0 * u, width: 2.2 * u, height: 2.2 * u))
            sun.fill()
            let mtn = NSBezierPath()
            mtn.move(to: pt(3.2, 11.8))
            mtn.line(to: pt(6.6, 8.6))
            mtn.line(to: pt(9.0, 10.6))
            mtn.line(to: pt(11.2, 7.8))
            mtn.line(to: pt(13.2, 11.8))
            stroke(mtn, width: lw)

        case .sketch:
            let wave = NSBezierPath()
            wave.move(to: pt(2.4, 11.8))
            wave.curve(to: pt(8.6, 8.2), controlPoint1: pt(3.8, 7.6), controlPoint2: pt(6.6, 12.4))
            wave.curve(to: pt(13.4, 4.2), controlPoint1: pt(10.4, 4.6), controlPoint2: pt(12.0, 6.2))
            stroke(wave, width: lw)

        case .document:
            let doc = NSBezierPath()
            doc.move(to: pt(3.6, 2.2))
            doc.line(to: pt(9.6, 2.2))
            doc.line(to: pt(12.4, 5.0))
            doc.line(to: pt(12.4, 13.8))
            doc.line(to: pt(3.6, 13.8))
            doc.close()
            stroke(doc, width: lw)
            let lines = NSBezierPath()
            lines.move(to: pt(5.6, 7.6)); lines.line(to: pt(10.4, 7.6))
            lines.move(to: pt(5.6, 10.4)); lines.line(to: pt(9.4, 10.4))
            stroke(lines, width: lw)

        case .outline:
            let p = NSBezierPath()
            p.move(to: pt(3.0, 4.2)); p.line(to: pt(13.0, 4.2))
            p.move(to: pt(5.6, 8.0)); p.line(to: pt(13.0, 8.0))
            p.move(to: pt(5.6, 11.8)); p.line(to: pt(11.8, 11.8))
            stroke(p, width: lw)

        case .mindmap:
            let c1 = NSBezierPath(ovalIn: NSRect(x: 2.0 * u, y: 6.0 * u, width: 4.0 * u, height: 4.0 * u))
            let c2 = NSBezierPath(ovalIn: NSRect(x: 10.4 * u, y: 2.6 * u, width: 3.4 * u, height: 3.4 * u))
            let c3 = NSBezierPath(ovalIn: NSRect(x: 10.4 * u, y: 10.0 * u, width: 3.4 * u, height: 3.4 * u))
            stroke(c1, width: lw)
            stroke(c2, width: lw)
            stroke(c3, width: lw)
            let b = NSBezierPath()
            b.move(to: pt(6.0, 7.4)); b.line(to: pt(10.4, 4.6))
            b.move(to: pt(6.0, 8.6)); b.line(to: pt(10.4, 11.4))
            stroke(b, width: lw)

        case .history:
            let arc = NSBezierPath()
            arc.move(to: pt(3.0, 5.4))
            arc.curve(to: pt(13.2, 8.2), controlPoint1: pt(5.2, 1.8), controlPoint2: pt(12.8, 2.6))
            arc.curve(to: pt(4.4, 12.6), controlPoint1: pt(13.4, 12.6), controlPoint2: pt(7.8, 14.6))
            stroke(arc, width: lw)
            let hands = NSBezierPath()
            hands.move(to: pt(8.0, 5.2)); hands.line(to: pt(8.0, 8.2)); hands.line(to: pt(10.4, 9.6))
            stroke(hands, width: lw)

        case .eraser:
            let p = NSBezierPath()
            p.move(to: pt(6.6, 12.6))
            p.line(to: pt(2.6, 8.6))
            p.line(to: pt(8.6, 2.6))
            p.line(to: pt(13.4, 7.4))
            p.line(to: pt(8.2, 12.6))
            p.close()
            p.move(to: pt(4.4, 12.6))
            p.line(to: pt(13.2, 12.6))
            stroke(p, width: lw)

        case .download:
            let p = NSBezierPath()
            p.move(to: pt(8.0, 2.6)); p.line(to: pt(8.0, 10.2))
            p.move(to: pt(4.8, 7.4)); p.line(to: pt(8.0, 10.6)); p.line(to: pt(11.2, 7.4))
            p.move(to: pt(3.0, 13.0)); p.line(to: pt(13.0, 13.0))
            stroke(p, width: lw)

        case .autoLayout:
            let rootBox = NSBezierPath(roundedRect: NSRect(x: 1.6 * u, y: 6.2 * u, width: 3.6 * u, height: 3.6 * u), xRadius: 1.0 * u, yRadius: 1.0 * u)
            let topBox = NSBezierPath(roundedRect: NSRect(x: 10.4 * u, y: 2.2 * u, width: 4.0 * u, height: 2.8 * u), xRadius: 0.9 * u, yRadius: 0.9 * u)
            let midBox = NSBezierPath(roundedRect: NSRect(x: 10.4 * u, y: 6.6 * u, width: 4.0 * u, height: 2.8 * u), xRadius: 0.9 * u, yRadius: 0.9 * u)
            let botBox = NSBezierPath(roundedRect: NSRect(x: 10.4 * u, y: 11.0 * u, width: 4.0 * u, height: 2.8 * u), xRadius: 0.9 * u, yRadius: 0.9 * u)
            stroke(rootBox, width: lw)
            stroke(topBox, width: lw)
            stroke(midBox, width: lw)
            stroke(botBox, width: lw)
            let lines = NSBezierPath()
            lines.move(to: pt(5.2, 8.0)); lines.line(to: pt(7.8, 8.0))
            lines.move(to: pt(7.8, 3.6)); lines.line(to: pt(7.8, 12.4))
            lines.move(to: pt(7.8, 3.6)); lines.line(to: pt(10.4, 3.6))
            lines.move(to: pt(7.8, 8.0)); lines.line(to: pt(10.4, 8.0))
            lines.move(to: pt(7.8, 12.4)); lines.line(to: pt(10.4, 12.4))
            stroke(lines, width: lw)
        }
    }
}
