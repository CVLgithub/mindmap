import AppKit
import MindmapCore

/// Where the parts of a node lie. Drawing and hit testing use the same values.
struct NodeGeometry {
    static let paperlessChipHeight: CGFloat = 21

    let rect: CGRect
    let radius: CGFloat
    let padH: CGFloat
    let textTop: CGFloat
    let textHeight: CGFloat
    /// Middle of the row with checkbox, text and progress pill.
    let headerMidY: CGFloat
    let hasExtras: Bool
    let checkbox: CGRect?
    let thumbnail: CGRect?
    let paperlessChips: [CGRect]

    init(node: MindmapNode, depth: Int, rect: CGRect) {
        self.rect = rect
        let baseRadius = depth == 0
            ? DesignMetrics.radiusRootNode
            : (depth == 1 ? DesignMetrics.radiusBranchNode : DesignMetrics.radiusSubNode)
        radius = min(baseRadius, rect.height / 2, rect.width / 2)
        padH = depth == 0 ? 20 : (depth == 1 ? 16 : 12)
        let padV: CGFloat = depth == 0 ? 14 : (depth == 1 ? 10 : 8)

        let hasAttachments = !node.attachments.isEmpty
        let chipCount = min(node.paperlessLinks.count, 2)
        hasExtras = hasAttachments || chipCount > 0
        let reservedBelow: CGFloat = (hasAttachments ? 84 : 0) + (chipCount > 0 ? CGFloat(chipCount) * 26 + 4 : 0)
        textTop = rect.minY + padV
        textHeight = max(22, rect.height - padV * 2 - reservedBelow)
        headerMidY = hasExtras ? (textTop + textHeight / 2) : rect.midY

        checkbox = node.task == nil ? nil : CGRect(x: rect.minX + padH, y: headerMidY - 9, width: 18, height: 18)

        var cursorY = textTop + textHeight + 4
        if hasAttachments {
            thumbnail = CGRect(x: rect.minX + padH, y: cursorY, width: min(144, max(48, rect.width - padH * 2)), height: 74)
            cursorY += 80
        } else {
            thumbnail = nil
        }
        var chips: [CGRect] = []
        for _ in 0..<chipCount {
            chips.append(CGRect(
                x: rect.minX + padH, y: cursorY, width: max(54, rect.width - padH * 2), height: Self.paperlessChipHeight
            ))
            cursorY += Self.paperlessChipHeight + 5
        }
        paperlessChips = chips
    }

    /// The "+N" badge beside a collapsed node.
    static func collapseBadge(for item: CanvasScene.Item, in rect: CGRect, labelWidth: CGFloat) -> CGRect {
        let height: CGFloat = 22
        let width = max(height, labelWidth + 14)
        let stub: CGFloat = 10
        let x = item.node.side == .left ? rect.minX - stub - width : rect.maxX + stub
        return CGRect(x: x, y: rect.midY - height / 2, width: width, height: height)
    }
}

extension CGRect {
    init(_ rect: CanvasRect) {
        self.init(x: CGFloat(rect.left), y: CGFloat(rect.top), width: CGFloat(rect.width), height: CGFloat(rect.height))
    }
}

extension CGPoint {
    init(_ point: CanvasPoint) { self.init(x: CGFloat(point.x), y: CGFloat(point.y)) }
}

extension CanvasPoint {
    init(_ point: CGPoint) { self.init(x: Double(point.x), y: Double(point.y)) }
}

extension CanvasRect {
    init(_ rect: CGRect) {
        self.init(left: Double(rect.minX), top: Double(rect.minY), right: Double(rect.maxX), bottom: Double(rect.maxY))
    }

    func expanded(by margin: Double) -> CanvasRect {
        CanvasRect(left: left - margin, top: top - margin, right: right + margin, bottom: bottom + margin)
    }
}

/// What moves while a node is dragged.
struct CanvasDrag {
    /// One entry for each item of the scene.
    var isMoving: [Bool]
    var draggedIndex: Int
    var delta: CGPoint = .zero
    /// The node will get a new parent or place between its siblings when the button is released.
    var isReparenting = false
    var insertLine: CGRect?
}

/// The parts of the map that views on top of each other draw during a drag or while a link is created.
/// Drawn one after another they give the same picture as `everything`.
enum CanvasPart {
    case everything
    /// Background, dots and all lines that stay where they are.
    case base
    /// Lines that follow the pointer.
    case lines
    case restingNodes
    case movingNodes
}

/// Draws the map in world coordinates. Created for each pass, everything expensive is in `caches`.
struct CanvasPainter {
    let ctx: CGContext
    let scene: CanvasScene
    let document: MindmapDocument
    let theme: CanvasTheme
    let caches: CanvasCaches
    let zoom: CGFloat
    let isExport: Bool
    let isHighContrast: Bool
    var selectedNodeId: String?
    var editingNodeId: String?
    var dropTargetNodeId: String?
    var invalidDropTargetNodeId: String?
    var selectedLinkId: String?
    var hoveredLinkId: String?
    var editingLinkId: String?
    var hiddenLinkId: String?
    var liveCrossLinkRoutes: [CrossLinkRoute]?
    var drag: CanvasDrag?
    var imageProvider: ((String, NodeAttachment) -> NSImage?)?

    /// A PDF gets every line in one piece. A picture is drawn in strips, and each one only needs what touches it.
    var isStrip = false
    private var drawsEverything: Bool { isExport && !isStrip }

    /// False when text would be no more than specks. Boxes, colors and checkboxes stay.
    private var showsDetails: Bool { isExport || zoom >= DesignMetrics.detailMinZoom }

    /// Shadows fade out between 55 % and 45 % zoom.
    private var shadowStrength: CGFloat { isExport ? 1 : min(1, max(0, (zoom - 0.45) / 0.10)) }

    private func rect(_ index: Int) -> CGRect {
        let rect = CGRect(scene.items[index].rect)
        guard let drag = drag, drag.isMoving[index] else { return rect }
        return rect.offsetBy(dx: drag.delta.x, dy: drag.delta.y)
    }

    private func isMoving(_ index: Int) -> Bool { drag?.isMoving[index] ?? false }

    // MARK: - Lines

    /// Draws the lines between parents and children that touch `area`.
    func drawBranches(_ part: CanvasPart, in area: CanvasRect) {
        if part == .everything && drag != nil {
            drawBranches(.base, in: area)
            drawBranches(.lines, in: area)
            return
        }
        // Half of the widest line plus one pixel
        let area = area.expanded(by: 4 + 2 / Double(zoom))
        ctx.saveGState()
        ctx.setLineCap(.round)
        for index in scene.items.indices {
            let parent = scene.items[index].parent
            guard parent >= 0 else { continue }
            if drag == nil {
                if !drawsEverything && !scene.items[index].rect.union(scene.items[parent].rect).touches(area) { continue }
            } else {
                let follows = isMoving(index) || isMoving(parent)
                if (part == .base && follows) || (part == .lines && !follows) { continue }
                if !CanvasRect(rect(index).union(rect(parent))).touches(area) { continue }
            }
            drawBranch(scene.items[index], from: rect(parent), to: rect(index))
        }
        ctx.restoreGState()
    }

    private func drawBranch(_ item: CanvasScene.Item, from parentRect: CGRect, to childRect: CGRect) {
        let relX = childRect.midX - parentRect.midX
        let relY = childRect.midY - parentRect.midY
        let horizOverlap = abs(relX) < (parentRect.width + childRect.width) * 0.42
        let vertSeparated = abs(relY) > (parentRect.height + childRect.height) * 0.55

        let p0: CGPoint
        let p1: CGPoint
        let p2: CGPoint
        let p3: CGPoint
        if horizOverlap && vertSeparated {
            let isAbove = relY < 0
            p0 = CGPoint(x: parentRect.midX, y: isAbove ? parentRect.minY : parentRect.maxY)
            p3 = CGPoint(x: childRect.midX, y: isAbove ? childRect.maxY : childRect.minY)
            let vdy = p3.y - p0.y
            p1 = CGPoint(x: p0.x, y: p0.y + 0.5 * vdy)
            p2 = CGPoint(x: p3.x, y: p3.y - 0.5 * vdy)
        } else {
            let isLeft = abs(relX) > 1.0 ? (relX < 0) : (item.node.side == .left)
            p0 = CGPoint(x: isLeft ? parentRect.minX : parentRect.maxX, y: parentRect.midY)
            p3 = CGPoint(x: isLeft ? childRect.maxX : childRect.minX, y: childRect.midY)
            let dx = p3.x - p0.x
            p1 = CGPoint(x: p0.x + 0.5 * dx, y: p0.y)
            p2 = CGPoint(x: p3.x - 0.5 * dx, y: p3.y)
        }

        let colors = theme.branch(item.color ?? .slate)
        let baseWidth: CGFloat = (item.depth == 1) ? 3.0 : (item.depth == 2 ? 2.0 : 1.5)
        ctx.setStrokeColor((item.isCompleted && !isHighContrast ? colors.lineDone : colors.line).cg)
        // Keep strokes legible when zoomed far out (< 0.5)
        ctx.setLineWidth(zoom < 0.5 ? (baseWidth * 0.5 / max(0.25, zoom)) : baseWidth)
        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addCurve(to: p3, control1: p1, control2: p2)
        ctx.strokePath()
    }

    func drawCrossLinks(in area: CanvasRect) {
        guard !document.crossLinks.isEmpty else { return }
        let routes = liveCrossLinkRoutes ?? scene.crossLinkRoutes
        guard !routes.isEmpty else { return }
        var linkById: [String: CrossLink] = [:]
        linkById.reserveCapacity(document.crossLinks.count)
        for link in document.crossLinks { linkById[link.id] = link }

        let nearby = area.expanded(by: 24 + 2 / Double(zoom))
        for route in routes {
            if route.id == hiddenLinkId { continue }
            guard let link = linkById[route.id] else { continue }
            if !drawsEverything && !route.bounds.touches(nearby) { continue }

            let curve = route.curve
            let isSelected = !isExport && selectedLinkId == link.id
            let isHovered = !isExport && !isSelected && hoveredLinkId == link.id
            let trimmed = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let hideLabel = !isExport && editingLinkId == link.id
            let label = (trimmed.isEmpty || hideLabel) ? nil : caches.label(trimmed, style: .link, color: theme.linkLabelText)

            let strokeColor: CGColor
            if isSelected || isHovered {
                strokeColor = theme.selectedRing.cg
            } else if let c = link.color {
                strokeColor = theme.branch(c).line.cg
            } else {
                strokeColor = theme.link.cg
            }

            let baseWidth: CGFloat = isSelected
                ? (isHighContrast ? 3.2 : 2.5)
                : (isHovered ? 2.1 : 1.5)
            let lineWidth = zoom < 0.5 ? (baseWidth * 0.5 / max(0.25, zoom)) : baseWidth
            let pieces = drawsEverything ? [BezierCurve.Piece(curve: curve, offset: 0)] : curve.pieces(touching: nearby)

            ctx.saveGState()
            ctx.setLineCap(.round)

            if isSelected || isHovered {
                let haloAlpha: CGFloat = isSelected ? 0.22 : 0.14
                let haloColor = theme.selectedRing.cg.copy(alpha: haloAlpha) ?? theme.selectedRing.cg
                ctx.setStrokeColor(haloColor)
                ctx.setLineWidth((isSelected ? 7.5 : 5.5) / max(0.5, zoom))
                ctx.setLineDash(phase: 0, lengths: [])
                for piece in pieces {
                    ctx.beginPath()
                    ctx.move(to: CGPoint(piece.curve.start))
                    ctx.addCurve(to: CGPoint(piece.curve.end), control1: CGPoint(piece.curve.control1), control2: CGPoint(piece.curve.control2))
                    ctx.strokePath()
                }
            }

            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(lineWidth)
            for piece in pieces {
                ctx.setLineDash(phase: CGFloat(piece.offset.truncatingRemainder(dividingBy: 10)), lengths: [6, 4])
                ctx.beginPath()
                ctx.move(to: CGPoint(piece.curve.start))
                ctx.addCurve(to: CGPoint(piece.curve.end), control1: CGPoint(piece.curve.control1), control2: CGPoint(piece.curve.control2))
                ctx.strokePath()
            }

            // Open triangle arrowhead aligned with exact arrival tangent
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(route.arrowLeft))
            ctx.addLine(to: CGPoint(curve.end))
            ctx.addLine(to: CGPoint(route.arrowRight))
            ctx.strokePath()
            ctx.restoreGState()

            guard let text = label else { continue }
            let mid = CGPoint(route.labelPoint)
            let size = CGSize(width: text.size.width + 16, height: text.size.height + 6)
            let pill = CGRect(x: mid.x - size.width / 2, y: mid.y - size.height / 2, width: size.width, height: size.height)
            let pillPath = CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil)
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setFillColor(theme.linkLabelBg.cg)
            ctx.fillPath()
            ctx.addPath(pillPath)
            ctx.setStrokeColor((isSelected || isHovered ? theme.selectedRing : theme.borderMedium).cg)
            ctx.setLineWidth(isSelected ? 1.8 : 1.0)
            ctx.strokePath()
            ctx.restoreGState()
            if showsDetails { text.draw(centeredIn: pill) }
        }
    }

    /// Draws the two draggable endpoint handles of the selected cross-link above nodes.
    func drawSelectedCrossLinkHandles(in area: CanvasRect) {
        guard !isExport, let selId = selectedLinkId, selId != hiddenLinkId else { return }
        let routes = liveCrossLinkRoutes ?? scene.crossLinkRoutes
        guard let route = routes.first(where: { $0.id == selId }) else { return }
        let radius = max(6.0, min(12.0, 6.0 / zoom))
        let nearby = area.expanded(by: Double(radius + 6))
        guard route.bounds.touches(nearby) else { return }

        ctx.saveGState()
        for pt in [CGPoint(route.curve.start), CGPoint(route.curve.end)] {
            let circle = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)
            ctx.setFillColor(theme.surface.cg)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(theme.selectedRing.cg)
            ctx.setLineWidth(max(2.0, 2.0 / max(0.5, zoom)))
            ctx.strokeEllipse(in: circle)
        }
        ctx.restoreGState()
    }

    /// Curved dashed preview while creating a new link or dragging a link endpoint.
    func drawLinkPreview(_ preview: CrossLinkPreview, isInvalid: Bool = false) {
        let color = (isInvalid ? theme.danger : theme.selectedRing).cg
        ctx.saveGState()
        ctx.setStrokeColor(color)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.beginPath()
        ctx.move(to: CGPoint(preview.curve.start))
        ctx.addCurve(
            to: CGPoint(preview.curve.end),
            control1: CGPoint(preview.curve.control1),
            control2: CGPoint(preview.curve.control2)
        )
        ctx.strokePath()

        ctx.setLineDash(phase: 0, lengths: [])
        ctx.beginPath()
        ctx.move(to: CGPoint(preview.arrowLeft))
        ctx.addLine(to: CGPoint(preview.curve.end))
        ctx.addLine(to: CGPoint(preview.arrowRight))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Place between two siblings where the dragged node will go (3 pt pill).
    func drawInsertLine() {
        guard let line = drag?.insertLine else { return }
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: line, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
        ctx.setFillColor(theme.selectedRing.cg)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: - Nodes

    /// Draws the nodes that touch `area` in the fixed order of the scene. Moving nodes come last, the
    /// dragged one on top.
    func drawNodes(_ part: CanvasPart, in area: CanvasRect) {
        // Ring and shadow reach 12 pt out of the node, the "+N" badge up to 80 pt
        let margin = 80 + 2 / Double(zoom)
        guard let drag = drag else {
            for index in drawsEverything ? Array(scene.items.indices) : scene.items(in: area.expanded(by: margin)) { drawNode(index) }
            return
        }
        if part != .movingNodes {
            for index in scene.items(in: area.expanded(by: margin)) where !drag.isMoving[index] { drawNode(index) }
        }
        if part != .restingNodes {
            let moved = CanvasRect(CGRect(area).offsetBy(dx: -drag.delta.x, dy: -drag.delta.y)).expanded(by: margin)
            let indices = scene.items(in: moved).filter { drag.isMoving[$0] }
            for index in indices where index != drag.draggedIndex { drawNode(index) }
            if indices.contains(drag.draggedIndex) { drawNode(drag.draggedIndex, alpha: drag.isReparenting ? 0.72 : 1) }
        }
    }

    private func drawNode(_ index: Int, alpha: CGFloat = 1) {
        let item = scene.items[index]
        let node = item.node
        let depth = item.depth
        let rect = self.rect(index)
        let geometry = NodeGeometry(node: node, depth: depth, rect: rect)
        let isSelected = selectedNodeId == node.id
        let isDropTarget = dropTargetNodeId == node.id
        let isInvalidDrop = invalidDropTargetNodeId == node.id
        let radius = geometry.radius
        let nodePath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let branch = theme.branch(item.color ?? .slate)

        // Node colors according to DESIGN.md §3.3 & §4.2
        let background: ResolvedColor
        let border: ResolvedColor?
        let borderWidth: CGFloat
        let textColor: ResolvedColor
        if isInvalidDrop {
            background = theme.dangerSoft
            border = theme.danger
            borderWidth = 2.0
            textColor = (depth == 0) ? theme.rootText : theme.nodeText
        } else if isDropTarget {
            background = theme.dropBg
            border = theme.dropBorder
            borderWidth = 2.0
            textColor = (depth == 0) ? theme.rootText : theme.nodeText
        } else if depth == 0 {
            background = theme.rootBg
            border = nil
            borderWidth = 0
            textColor = theme.rootText
        } else if depth == 1 {
            background = branch.fill
            border = isHighContrast ? branch.line : branch.border
            borderWidth = 1.5
            textColor = node.task?.checked == true ? (isHighContrast ? theme.text : theme.textSecondary) : branch.text
        } else {
            background = isSelected ? theme.selectedBg : theme.nodeBg
            border = isHighContrast ? theme.borderControl : theme.nodeBorder
            borderWidth = 1.0
            textColor = node.task?.checked == true ? (isHighContrast ? theme.text : theme.nodeTextDone) : theme.nodeText
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        if alpha < 1 { ctx.setAlpha(alpha) }

        // Selection ring (2 pt canvas gap + accent ring; 3 pt in high contrast, S7-07)
        if isSelected {
            let ringRect = rect.insetBy(dx: -3.5, dy: -3.5)
            let ringRadius = min(radius + 3.5, ringRect.height / 2)
            ctx.addPath(CGPath(roundedRect: ringRect, cornerWidth: ringRadius, cornerHeight: ringRadius, transform: nil))
            ctx.setStrokeColor(theme.selectedRing.cg)
            ctx.setLineWidth(isHighContrast ? 3.0 : 2.2)
            ctx.strokePath()
        }

        fillBox(nodePath, rect: rect, radius: radius, color: background, alpha: alpha)

        // Optional 3 pt left color accent bar when a subnode (depth >= 2) has its own custom color
        if depth >= 2, let ownColor = node.color {
            ctx.saveGState()
            ctx.addPath(nodePath)
            ctx.clip()
            ctx.setFillColor(theme.branch(ownColor).line.cg)
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: 3.0, height: rect.height))
            ctx.restoreGState()
        }

        // Border (solid or dashed for drop target)
        if let stroke = border, borderWidth > 0 {
            ctx.saveGState()
            ctx.addPath(nodePath)
            ctx.setStrokeColor(stroke.cg)
            ctx.setLineWidth(borderWidth)
            if isDropTarget || isInvalidDrop { ctx.setLineDash(phase: 0, lengths: [5, 4]) }
            ctx.strokePath()
            ctx.restoreGState()
        }

        if showsDetails || geometry.checkbox != nil {
            // Clip all interior elements cleanly to the node's rounded box so nothing can ever spill out.
            ctx.saveGState()
            ctx.addPath(nodePath)
            ctx.clip()
            drawContent(of: item, geometry: geometry, branch: branch, textColor: textColor)
            ctx.restoreGState()
        }
        if item.hiddenCount > 0 { drawCollapseBadge(of: item, rect: rect, branch: branch) }
    }

    /// Box with its shadow. On screen the shadow is a stretched image, because blurring one for every node in
    /// every frame takes longer than everything else together. Files and prints get the real shadow.
    private func fillBox(_ path: CGPath, rect: CGRect, radius: CGFloat, color: ResolvedColor, alpha: CGFloat) {
        let strength = shadowStrength
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if strength > 0 {
            let hasImage = !isExport && color.value.alpha >= 1
                && caches.shadow(theme: theme, radius: radius).draw(around: rect, in: ctx, alpha: alpha * strength)
            if !hasImage {
                // `isStrip` draws into an unflipped bitmap CGContext (+Y upward) where `ctm.d` carries the bitmap scale
                // (-2x in ExportPicture, -1x in NSBitmapImageRep with 2x baseCTM). AppKit NSView contexts flip base space (+Y downward).
                let shadowColor = strength < 1 ? theme.shadow.cg.copy(alpha: theme.shadow.cg.alpha * strength) : theme.shadow.cg
                if isStrip {
                    let scale = max(0.01, abs(ctx.ctm.d))
                    ctx.setShadow(
                        offset: CGSize(width: 0, height: -theme.shadowOffset * scale),
                        blur: theme.shadowBlur * scale,
                        color: shadowColor
                    )
                } else {
                    ctx.setShadow(
                        offset: CGSize(width: 0, height: theme.shadowOffset * zoom),
                        blur: theme.shadowBlur * zoom,
                        color: shadowColor
                    )
                }
            }
        }
        ctx.addPath(path)
        ctx.setFillColor(color.cg)
        ctx.fillPath()
    }

    private func drawContent(of item: CanvasScene.Item, geometry: NodeGeometry, branch: CanvasTheme.Branch, textColor: ResolvedColor) {
        let node = item.node
        let depth = item.depth
        let rect = geometry.rect
        var contentMinX = rect.minX + geometry.padH
        var contentMaxX = rect.maxX - geometry.padH

        // Optional checkbox (18x18 world pt)
        if let task = node.task, let box = geometry.checkbox {
            let path = CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            if task.checked {
                ctx.setFillColor(theme.success.cg)
                ctx.fillPath()
                if showsDetails {
                    ctx.setStrokeColor(theme.successCheckmark.cg)
                    ctx.setLineWidth(2.0)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.beginPath()
                    ctx.move(to: CGPoint(x: box.minX + 18 * 0.24, y: box.minY + 18 * 0.52))
                    ctx.addLine(to: CGPoint(x: box.minX + 18 * 0.44, y: box.minY + 18 * 0.72))
                    ctx.addLine(to: CGPoint(x: box.minX + 18 * 0.78, y: box.minY + 18 * 0.30))
                    ctx.strokePath()
                }
            } else {
                ctx.setStrokeColor(((depth == 1 || isHighContrast) ? branch.line : theme.borderControl).cg)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
            ctx.restoreGState()
            contentMinX = box.maxX + 8
        }
        guard showsDetails else { return }

        // Optional progress pill ("3/5") on right side of node
        let progress = item.progress
        if progress.total > 0 {
            let pillBg: ResolvedColor
            let pillFg: ResolvedColor
            if progress.isAllDone {
                pillBg = depth == 0 ? theme.pillDoneRootBg : theme.successSoft
                pillFg = depth == 0 ? theme.pillDoneRootText : theme.successText
            } else {
                pillBg = theme.pill
                pillFg = theme.textSecondary
            }
            let label = caches.label(progress.label, style: .pill, color: pillFg)
            let width = label.size.width + 14
            let pill = CGRect(x: contentMaxX - width, y: geometry.headerMidY - 10, width: width, height: 20)
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.setFillColor(pillBg.cg)
            ctx.fillPath()
            ctx.restoreGState()
            label.draw(centeredIn: pill)
            contentMaxX = pill.minX - 8
        }

        // Node text (with Etappe 2 typographic math rendering + error badge)
        if editingNodeId != node.id {
            let text = caches.text(NodeText.Key(
                text: node.text,
                depth: min(depth, 2),
                color: textColor.value,
                errorColor: theme.danger.value,
                isCentered: depth == 0 && node.task == nil && progress.total == 0,
                width: max(16, contentMaxX - contentMinX),
                height: geometry.textHeight
            ), for: node.id)
            let drawY = geometry.hasExtras ? geometry.textTop : (rect.midY - text.height / 2)
            let textRect = CGRect(x: contentMinX, y: drawY, width: text.key.width, height: text.height + 2)

            if text.hasDisplayMath && !text.hasError {
                let box = textRect.insetBy(dx: -4, dy: -2)
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.setFillColor((depth == 0 ? theme.formulaBoxRoot : theme.formulaBox).cg)
                ctx.fillPath()
                ctx.restoreGState()
            }

            text.attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

            // Calm math syntax error badge if any formula has invalid LaTeX
            if text.hasError {
                let label = caches.label("Formelfehler", style: .error, color: theme.danger)
                let box = CGRect(
                    x: rect.maxX - label.size.width - 14, y: rect.minY + 3, width: label.size.width + 10, height: label.size.height + 3
                )
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: box.height / 2, cornerHeight: box.height / 2, transform: nil))
                ctx.setFillColor(theme.dangerSoft.cg)
                ctx.fillPath()
                ctx.restoreGState()
                label.draw(at: CGPoint(x: box.minX + 5, y: box.minY + 1.5))
            }
        }

        if let attachment = node.attachments.first, let thumbnail = geometry.thumbnail {
            drawThumbnail(attachment, nodeId: node.id, in: thumbnail)
        }

        // Etappe 4: Paperless-ngx document chips inside node
        for (link, chip) in zip(node.paperlessLinks, geometry.paperlessChips) {
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: chip, cornerWidth: chip.height / 2, cornerHeight: chip.height / 2, transform: nil))
            ctx.setFillColor((depth == 0 ? theme.rootChip : theme.accentSoft).cg)
            ctx.fillPath()
            ctx.restoreGState()
            caches.label("Dok: \(link.title)", style: .chip, color: depth == 0 ? theme.rootText : theme.accentText)
                .draw(in: CGRect(x: chip.minX + 8, y: chip.midY - 7, width: chip.width - 16, height: 14))
        }
    }

    /// Etappe 3: Attachment thumbnail preview inside node
    private func drawThumbnail(_ attachment: NodeAttachment, nodeId: String, in rect: CGRect) {
        let path = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(path)
        ctx.setFillColor(theme.surfaceSubtle.cg)
        ctx.fillPath()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let isDrawn = isExport
            ? drawOriginal(of: attachment, in: rect)
            : drawSmallCopy(of: attachment, nodeId: nodeId, in: rect)
        ctx.restoreGState()
        if !isDrawn {
            caches.label(attachment.type == .sketch ? "Skizze" : "Bild", style: .placeholder, color: theme.textSecondary)
                .draw(centeredIn: rect)
        }
        ctx.addPath(path)
        ctx.setStrokeColor(theme.borderSubtle.cg)
        ctx.setLineWidth(1.0)
        ctx.strokePath()
    }

    private func drawOriginal(of attachment: NodeAttachment, in rect: CGRect) -> Bool {
        guard let image = imageProvider?(document.id, attachment) else { return false }
        let fitted = CGRect(PixelSize.aspectFit(
            imageWidth: Double(image.size.width),
            imageHeight: Double(image.size.height),
            in: CanvasRect(rect)
        ))
        image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        return true
    }

    private func drawSmallCopy(of attachment: NodeAttachment, nodeId: String, in rect: CGRect) -> Bool {
        let transform = ctx.userSpaceToDeviceSpaceTransform
        let scale = hypot(transform.a, transform.b)
        let copy = caches.thumbnail(
            key: "\(document.id)/\(attachment.filename)",
            pixelSize: CGSize(width: rect.width * scale, height: rect.height * scale),
            image: { imageProvider?(document.id, attachment) }
        )
        if !copy.isFinal { caches.nodesWithoutImage.insert(nodeId) }
        guard let image = copy.image else { return false }
        let fitted = CGRect(PixelSize.aspectFit(
            imageWidth: Double(image.width),
            imageHeight: Double(image.height),
            in: CanvasRect(rect)
        ))
        // Images are drawn from the bottom up, the canvas runs from the top down
        ctx.translateBy(x: fitted.minX, y: fitted.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: fitted.size))
        return true
    }

    /// Collapse badge ("+N") with 10 pt branch stub outside the node box (DESIGN.md §4.6)
    private func drawCollapseBadge(of item: CanvasScene.Item, rect: CGRect, branch: CanvasTheme.Branch) {
        let label = caches.badgeLabel(for: item, theme: theme)
        let badge = NodeGeometry.collapseBadge(for: item, in: rect, labelWidth: label.size.width)
        let isLeft = item.node.side == .left
        ctx.saveGState()
        ctx.setStrokeColor(branch.line.cg)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: isLeft ? rect.minX : rect.maxX, y: rect.midY))
        ctx.addLine(to: CGPoint(x: isLeft ? badge.maxX : badge.minX, y: rect.midY))
        ctx.strokePath()

        let path = CGPath(roundedRect: badge, cornerWidth: badge.height / 2, cornerHeight: badge.height / 2, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(theme.surface.cg)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(branch.line.cg)
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()
        if showsDetails { label.draw(centeredIn: badge) }
    }

    // MARK: - Dot Grid

    /// 24 pt dot grid (DESIGN.md §4.1), in view coordinates.
    func drawDotGrid(in dirtyRect: CGRect, origin: CGPoint) {
        guard zoom > 0.35 else { return }
        let step = DesignMetrics.gridSpacing * zoom
        guard step >= 7 else { return }
        let transform = ctx.userSpaceToDeviceSpaceTransform
        let tile = caches.dotTile(
            step: step, zoom: zoom, scale: hypot(transform.a, transform.b), theme: theme, colorSpace: ctx.colorSpace
        )

        ctx.saveGState()
        ctx.clip(to: dirtyRect)
        ctx.setAlpha(zoom >= 0.5 ? 1.0 : max(0, (zoom - 0.35) / 0.15))
        ctx.interpolationQuality = .none
        func positions(from low: CGFloat, to high: CGFloat, origin: CGFloat, period: CGFloat) -> ClosedRange<Int> {
            let first = Int(floor((low - origin - tile.margin) / period))
            return first...max(first, Int(floor((high - origin + tile.margin) / period)))
        }
        // On whole pixels, so that the images are copied and not resampled
        func aligned(_ value: CGFloat) -> CGFloat { (value * tile.scale).rounded() / tile.scale }
        for row in positions(from: dirtyRect.minY, to: dirtyRect.maxY, origin: origin.y, period: step) {
            guard let image = tile.image(row: row) else { continue }
            let y = aligned(origin.y + CGFloat(row) * step - tile.margin)
            for column in positions(from: dirtyRect.minX, to: dirtyRect.maxX, origin: origin.x, period: tile.period) {
                let x = aligned(origin.x + CGFloat(column) * tile.period - tile.margin)
                ctx.draw(image, in: CGRect(origin: CGPoint(x: x, y: y), size: tile.size))
            }
        }
        ctx.restoreGState()
    }
}
