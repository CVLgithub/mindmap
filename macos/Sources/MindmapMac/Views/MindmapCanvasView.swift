import AppKit
import MindmapCore
import QuartzCore

protocol MindmapCanvasDelegate: AnyObject {
    func canvasDidSelectNode(_ nodeId: String?)
    func canvasDidChangeZoom(_ zoom: CGFloat)
    func canvasDidAddChild(parentId: String)
    func canvasDidAddSibling(siblingId: String, before: Bool)
    func canvasDidRenameNode(_ nodeId: String, text: String)
    func canvasDidDeleteNode(_ nodeId: String)
    func canvasDidMoveNode(_ nodeId: String, toParentId: String)
    func canvasDidToggleCollapse(_ nodeId: String)
    func canvasDidSetCollapsed(_ nodeId: String, collapsed: Bool)
    func canvasDidToggleTaskChecked(_ nodeId: String)
    func canvasDidToggleNodeTask(_ nodeId: String)
    func canvasDidSetColor(_ nodeId: String, color: NodeColorId?)
    func canvasDidCreateCrossLink(from fromId: String, to toId: String)
    func canvasDidRequestStartCrossLink(from nodeId: String)
    func canvasDidCancelCrossLink()
    func canvasDidRequestFit()
    func canvasDidRequestShortcutsHelp()
}

/// Interactive CoreGraphics mindmap canvas supporting pan, zoom, dot grid, Bézier branches,
/// dashed cross-links, checkboxes, progress pills, collapse badges, inline editing and drag-reparenting.
final class MindmapCanvasView: NSView, NSTextViewDelegate {
    weak var delegate: MindmapCanvasDelegate?

    private(set) var document: MindmapDocument = MindmapOperations.createMindmap(title: "Mindmap")
    private(set) var selectedNodeId: String?
    private(set) var zoomScale: CGFloat = 1.0
    private var canvasOrigin: CGPoint = .zero
    private var hasInitializedOrigin = false

    // Cross-link creation state
    private(set) var linkingFromNodeId: String?
    private var currentPointerInView: CGPoint = .zero

    // Pan / drag state
    private var isPanning = false
    private var panLastPoint: CGPoint = .zero
    private var dragCandidateNodeId: String?
    private var dragStartPoint: CGPoint = .zero
    private var isDraggingNode = false
    private var draggingNodeId: String?
    private var dragCurrentPoint: CGPoint = .zero
    private var dropTargetNodeId: String?

    // Inline editor overlay
    private var editingNodeId: String?
    private var editorContainer: NSView?
    private var editorScrollView: NSScrollView?
    private var editorTextView: InlineEditorTextView?

    // Cached hit-test rects in view coordinates (recomputed during draw)
    private var nodeViewRects: [String: CGRect] = [:]
    private var checkboxViewRects: [String: CGRect] = [:]
    private var collapseBadgeViewRects: [String: CGRect] = [:]

    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Public Updates

    func update(document: MindmapDocument, selectedNodeId: String?) {
        let mapChanged = self.document.id != document.id
        self.document = document
        self.selectedNodeId = selectedNodeId
        if mapChanged {
            finishInlineEditing(commit: false)
            linkingFromNodeId = nil
            hasInitializedOrigin = false
        }
        needsDisplay = true
    }

    func startCrossLinkMode(from nodeId: String) {
        guard document.nodes[nodeId] != nil else { return }
        finishInlineEditing(commit: true)
        linkingFromNodeId = nodeId
        needsDisplay = true
    }

    func cancelCrossLinkMode() {
        guard linkingFromNodeId != nil else { return }
        linkingFromNodeId = nil
        delegate?.canvasDidCancelCrossLink()
        needsDisplay = true
    }

    func setZoom(_ newZoom: CGFloat, anchorViewPoint: CGPoint? = nil) {
        let clamped = max(DesignMetrics.minZoom, min(DesignMetrics.maxZoom, newZoom))
        guard abs(clamped - zoomScale) > 0.001 else { return }
        let anchor = anchorViewPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let worldAtAnchor = viewToCanvas(anchor)
        zoomScale = clamped
        canvasOrigin = CGPoint(
            x: anchor.x - CGFloat(worldAtAnchor.x) * zoomScale,
            y: anchor.y - CGFloat(worldAtAnchor.y) * zoomScale
        )
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        needsDisplay = true
    }

    func zoomIn() {
        let next = DesignMetrics.zoomSteps.first(where: { $0 > zoomScale + 0.01 }) ?? DesignMetrics.maxZoom
        setZoom(next)
    }

    func zoomOut() {
        let prev = DesignMetrics.zoomSteps.reversed().first(where: { $0 < zoomScale - 0.01 }) ?? DesignMetrics.minZoom
        setZoom(prev)
    }

    func resetZoom() {
        setZoom(1.0)
    }

    func fitToBounds(insets: NSEdgeInsets) {
        guard bounds.width > 40, bounds.height > 40 else { return }
        let box = LayoutEngine.boundingBox(of: document)
        let pad: CGFloat = 48
        let availW = max(120, bounds.width - insets.left - insets.right - pad * 2)
        let availH = max(120, bounds.height - insets.top - insets.bottom - pad * 2)

        let boxW = max(120, CGFloat(box.width))
        let boxH = max(80, CGFloat(box.height))

        let scaleX = availW / boxW
        let scaleY = availH / boxH
        let fitScale = max(DesignMetrics.minZoom, min(1.25, min(scaleX, scaleY)))

        zoomScale = fitScale
        let targetCenterX = insets.left + (bounds.width - insets.left - insets.right) / 2
        let targetCenterY = insets.top + (bounds.height - insets.top - insets.bottom) / 2

        canvasOrigin = CGPoint(
            x: targetCenterX - CGFloat(box.midX) * zoomScale,
            y: targetCenterY - CGFloat(box.midY) * zoomScale
        )
        hasInitializedOrigin = true
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldSize = frame.size
        super.setFrameSize(newSize)
        if !hasInitializedOrigin && newSize.width > 0 && newSize.height > 0 {
            canvasOrigin = CGPoint(x: newSize.width / 2, y: newSize.height / 2)
            hasInitializedOrigin = true
        } else if oldSize.width > 0 && oldSize.height > 0 {
            canvasOrigin.x += (newSize.width - oldSize.width) / 2
            canvasOrigin.y += (newSize.height - oldSize.height) / 2
        }
        repositionInlineEditorIfNeeded()
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Coordinate Helpers

    private func canvasToView(_ point: CanvasPoint) -> CGPoint {
        CGPoint(
            x: CGFloat(point.x) * zoomScale + canvasOrigin.x,
            y: CGFloat(point.y) * zoomScale + canvasOrigin.y
        )
    }

    private func viewToCanvas(_ point: CGPoint) -> CanvasPoint {
        CanvasPoint(
            x: Double((point.x - canvasOrigin.x) / zoomScale),
            y: Double((point.y - canvasOrigin.y) / zoomScale)
        )
    }

    private func viewRect(for node: MindmapNode) -> CGRect {
        let r = LayoutEngine.nodeRect(for: node)
        let tl = canvasToView(CanvasPoint(x: r.left, y: r.top))
        return CGRect(
            x: tl.x,
            y: tl.y,
            width: CGFloat(r.width) * zoomScale,
            height: CGFloat(r.height) * zoomScale
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)

        if !hasInitializedOrigin && bounds.width > 0 && bounds.height > 0 {
            canvasOrigin = CGPoint(x: bounds.midX, y: bounds.midY)
            hasInitializedOrigin = true
        }

        // 1. Canvas background
        ctx.setFillColor(palette.canvas.cgColor)
        ctx.fill(dirtyRect)

        // 2. 24 pt dot grid (DESIGN.md §4.1)
        drawDotGrid(in: ctx, dirtyRect: dirtyRect, palette: palette)

        let visible = MindmapOperations.visibleNodeIds(in: document)
        nodeViewRects.removeAll(keepingCapacity: true)
        checkboxViewRects.removeAll(keepingCapacity: true)
        collapseBadgeViewRects.removeAll(keepingCapacity: true)

        for id in visible {
            if let node = document.nodes[id] {
                nodeViewRects[id] = viewRect(for: node)
            }
        }

        // 3. Parent -> Child cubic Bézier branches
        drawBranches(in: ctx, visibleIds: visible, palette: palette)

        // 4. Cross-links (dashed + pill labels)
        drawCrossLinks(in: ctx, visibleIds: visible, palette: palette)

        // 5. Active cross-link preview line
        if let fromId = linkingFromNodeId, let fromRect = nodeViewRects[fromId] {
            drawCrossLinkPreview(in: ctx, fromRect: fromRect, toPoint: currentPointerInView, palette: palette)
        }

        // 6. Nodes (root last so it sits cleanly above connecting edges)
        let orderedIds = visible.sorted { a, b in
            if a == document.rootId { return false }
            if b == document.rootId { return true }
            return a < b
        }
        for id in orderedIds {
            guard let node = document.nodes[id], let rect = nodeViewRects[id] else { continue }
            drawNode(node, in: rect, ctx: ctx, palette: palette)
        }

        // 7. Dragged node ghost
        if isDraggingNode, let dragId = draggingNodeId, let node = document.nodes[dragId], let origRect = nodeViewRects[dragId] {
            let ghostRect = CGRect(
                x: dragCurrentPoint.x - origRect.width / 2,
                y: dragCurrentPoint.y - origRect.height / 2,
                width: origRect.width,
                height: origRect.height
            )
            ctx.saveGState()
            ctx.setAlpha(0.55)
            drawNode(node, in: ghostRect, ctx: ctx, palette: palette, isGhost: true)
            ctx.restoreGState()
        }
    }

    private func drawDotGrid(in ctx: CGContext, dirtyRect: NSRect, palette: MindmapPalette) {
        guard zoomScale > 0.35 else { return }
        let fadeAlpha: CGFloat = zoomScale >= 0.5 ? 1.0 : max(0, (zoomScale - 0.35) / 0.15)
        let step = DesignMetrics.gridSpacing * zoomScale
        guard step >= 8 else { return }

        let startCol = Int(floor((dirtyRect.minX - canvasOrigin.x) / step))
        let endCol = Int(ceil((dirtyRect.maxX - canvasOrigin.x) / step))
        let startRow = Int(floor((dirtyRect.minY - canvasOrigin.y) / step))
        let endRow = Int(ceil((dirtyRect.maxY - canvasOrigin.y) / step))

        let showMajor = zoomScale >= 0.75
        let dotRadius = max(0.7, 0.75 * zoomScale)
        let majorRadius = max(1.0, 1.05 * zoomScale)

        let minorColor = palette.canvasDot.withAlpha(palette.canvasDot.alpha * Double(fadeAlpha)).cgColor
        let majorColor = palette.canvasDotMajor.withAlpha(palette.canvasDotMajor.alpha * Double(fadeAlpha)).cgColor

        ctx.saveGState()
        for col in startCol...endCol {
            let x = canvasOrigin.x + CGFloat(col) * step
            for row in startRow...endRow {
                let y = canvasOrigin.y + CGFloat(row) * step
                let isMajor = showMajor && (col % 5 == 0) && (row % 5 == 0)
                let r = isMajor ? majorRadius : dotRadius
                ctx.setFillColor(isMajor ? majorColor : minorColor)
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
        }
        ctx.restoreGState()
    }

    private func drawBranches(in ctx: CGContext, visibleIds: Set<String>, palette: MindmapPalette) {
        ctx.saveGState()
        ctx.setLineCap(.round)

        for id in visibleIds {
            guard let node = document.nodes[id],
                  let parentId = node.parentId,
                  visibleIds.contains(parentId),
                  let parentRect = nodeViewRects[parentId],
                  let childRect = nodeViewRects[id] else {
                continue
            }

            let depth = MindmapOperations.nodeDepth(in: document, nodeId: id)
            let isLeft = node.side == .left

            let p0 = CGPoint(x: isLeft ? parentRect.minX : parentRect.maxX, y: parentRect.midY)
            let p3 = CGPoint(x: isLeft ? childRect.maxX : childRect.minX, y: childRect.midY)
            let dx = p3.x - p0.x
            let p1 = CGPoint(x: p0.x + 0.5 * dx, y: p0.y)
            let p2 = CGPoint(x: p3.x - 0.5 * dx, y: p3.y)

            let colorId = MindmapOperations.effectiveColor(in: document, for: id) ?? .slate
            let branchTokens = MindmapTheme.branchTokens(for: colorId, appearance: effectiveAppearance)
            let completed = MindmapOperations.isSubtreeCompleted(in: document, nodeId: id)
            let strokeColor = completed ? branchTokens.line.withAlpha(0.55) : branchTokens.line

            let baseWidth: CGFloat = (depth == 1) ? 3.0 : (depth == 2 ? 2.0 : 1.5)
            let lineWidth = zoomScale < 0.5 ? baseWidth * 0.5 : baseWidth * zoomScale

            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(max(1.0, lineWidth))
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addCurve(to: p3, control1: p1, control2: p2)
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private func drawCrossLinks(in ctx: CGContext, visibleIds: Set<String>, palette: MindmapPalette) {
        for link in document.crossLinks {
            guard visibleIds.contains(link.fromId),
                  visibleIds.contains(link.toId),
                  let fromRect = nodeViewRects[link.fromId],
                  let toRect = nodeViewRects[link.toId] else {
                continue
            }

            let (p0, dir0, p3, dir3) = nearestAnchorPoints(from: fromRect, to: toRect)
            let dist = hypot(p3.x - p0.x, p3.y - p0.y)
            let ctrlDist = max(36 * zoomScale, dist * 0.38)
            let p1 = CGPoint(x: p0.x + dir0.x * ctrlDist, y: p0.y + dir0.y * ctrlDist)
            let p2 = CGPoint(x: p3.x + dir3.x * ctrlDist, y: p3.y + dir3.y * ctrlDist)

            let strokeColor: RGBAColor
            if let c = link.color {
                strokeColor = MindmapTheme.branchTokens(for: c, appearance: effectiveAppearance).line
            } else {
                strokeColor = palette.link
            }

            ctx.saveGState()
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(max(1.2, 1.5 * zoomScale))
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [6 * zoomScale, 4 * zoomScale])
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addCurve(to: p3, control1: p1, control2: p2)
            ctx.strokePath()

            // Open triangle arrowhead at p3
            let tangentX = p3.x - p2.x
            let tangentY = p3.y - p2.y
            let angle = atan2(tangentY, tangentX)
            let arrowLen = 8 * zoomScale
            let spread: CGFloat = .pi / 6.0
            let leftWing = CGPoint(x: p3.x - arrowLen * cos(angle - spread), y: p3.y - arrowLen * sin(angle - spread))
            let rightWing = CGPoint(x: p3.x - arrowLen * cos(angle + spread), y: p3.y - arrowLen * sin(angle + spread))

            ctx.setLineDash(phase: 0, lengths: [])
            ctx.beginPath()
            ctx.move(to: leftWing)
            ctx.addLine(to: p3)
            ctx.addLine(to: rightWing)
            ctx.strokePath()
            ctx.restoreGState()

            // Optional label pill at t = 0.5
            let trimmed = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let mid = cubicBezierPoint(t: 0.5, p0: p0, p1: p1, p2: p2, p3: p3)
                let font = NSFont.systemFont(ofSize: max(9, 12 * zoomScale), weight: .medium)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: palette.linkLabelText.nsColor
                ]
                let textSize = (trimmed as NSString).size(withAttributes: attrs)
                let pillW = textSize.width + 16 * zoomScale
                let pillH = textSize.height + 6 * zoomScale
                let pillRect = CGRect(x: mid.x - pillW / 2, y: mid.y - pillH / 2, width: pillW, height: pillH)
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)

                ctx.saveGState()
                ctx.addPath(pillPath)
                ctx.setFillColor(palette.linkLabelBg.cgColor)
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(palette.borderSubtle.cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokePath()
                ctx.restoreGState()

                let textRect = CGRect(
                    x: pillRect.minX + 8 * zoomScale,
                    y: pillRect.minY + (pillH - textSize.height) / 2,
                    width: textSize.width,
                    height: textSize.height
                )
                (trimmed as NSString).draw(in: textRect, withAttributes: attrs)
            }
        }
    }

    private func drawCrossLinkPreview(in ctx: CGContext, fromRect: CGRect, toPoint: CGPoint, palette: MindmapPalette) {
        let p0 = CGPoint(x: fromRect.midX, y: fromRect.midY)
        ctx.saveGState()
        ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.beginPath()
        ctx.move(to: p0)
        ctx.addLine(to: toPoint)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawNode(
        _ node: MindmapNode,
        in rect: CGRect,
        ctx: CGContext,
        palette: MindmapPalette,
        isGhost: Bool = false
    ) {
        let depth = MindmapOperations.nodeDepth(in: document, nodeId: node.id)
        let isSelected = !isGhost && (selectedNodeId == node.id)
        let isDropTarget = !isGhost && (dropTargetNodeId == node.id)
        let isDark = MindmapTheme.isDark(effectiveAppearance)

        let baseRadius: CGFloat
        if depth == 0 {
            baseRadius = DesignMetrics.radiusRootNode
        } else if depth == 1 {
            baseRadius = DesignMetrics.radiusBranchNode
        } else {
            baseRadius = DesignMetrics.radiusSubNode
        }
        let radius = min(baseRadius * zoomScale, rect.height / 2, rect.width / 2)
        let nodePath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Determine node colors according to DESIGN.md §3.3 & §4.2
        let effectiveBranchColor = MindmapOperations.effectiveColor(in: document, for: node.id) ?? .slate
        let branchTokens = MindmapTheme.branchTokens(for: effectiveBranchColor, appearance: effectiveAppearance)

        let bgColor: RGBAColor
        let borderColor: RGBAColor?
        let borderWidth: CGFloat
        let textColor: RGBAColor

        if isDropTarget {
            bgColor = palette.nodeDropBg
            borderColor = palette.nodeDropBorder
            borderWidth = 2.0
            textColor = (depth == 0) ? palette.nodeRootText : palette.nodeText
        } else if depth == 0 {
            bgColor = palette.nodeRootBg
            borderColor = nil
            borderWidth = 0
            textColor = palette.nodeRootText
        } else if depth == 1 {
            bgColor = branchTokens.fill
            borderColor = branchTokens.border
            borderWidth = 1.5
            textColor = node.task?.checked == true ? palette.nodeTextDone : branchTokens.text
        } else {
            bgColor = isSelected ? palette.nodeSelectedBg : palette.nodeBg
            borderColor = palette.nodeBorder
            borderWidth = 1.0
            textColor = node.task?.checked == true ? palette.nodeTextDone : palette.nodeText
        }

        // Selection ring (2 pt canvas gap + 2 pt accent ring)
        if isSelected {
            let ringRect = rect.insetBy(dx: -3.5, dy: -3.5)
            let ringRadius = min(radius + 3.5, ringRect.height / 2)
            let ringPath = CGPath(roundedRect: ringRect, cornerWidth: ringRadius, cornerHeight: ringRadius, transform: nil)
            ctx.saveGState()
            ctx.addPath(ringPath)
            ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
            ctx.setLineWidth(2.2)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Node fill + subtle shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: isDark ? 2 : 1.5),
            blur: isDark ? 8 : 5,
            color: RGBAColor.black(isDark ? 0.35 : 0.08).cgColor
        )
        ctx.addPath(nodePath)
        ctx.setFillColor(bgColor.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Optional 3 pt left color accent bar when a subnode (depth >= 2) has its own custom color
        if depth >= 2, let ownColor = node.color {
            let ownTokens = MindmapTheme.branchTokens(for: ownColor, appearance: effectiveAppearance)
            ctx.saveGState()
            ctx.addPath(nodePath)
            ctx.clip()
            ctx.setFillColor(ownTokens.line.cgColor)
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: max(2.5, 3.0 * zoomScale), height: rect.height))
            ctx.restoreGState()
        }

        // Border (solid or dashed for drop target)
        if let stroke = borderColor, borderWidth > 0 {
            ctx.saveGState()
            ctx.addPath(nodePath)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(borderWidth)
            if isDropTarget {
                ctx.setLineDash(phase: 0, lengths: [5, 4])
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Content insets
        let padH: CGFloat = (depth == 0 ? 20 : (depth == 1 ? 16 : 12)) * zoomScale
        let padV: CGFloat = (depth == 0 ? 14 : (depth == 1 ? 10 : 8)) * zoomScale
        var contentMinX = rect.minX + padH
        var contentMaxX = rect.maxX - padH

        // Optional checkbox (18x18 scaled)
        if let task = node.task {
            let cbSize = 18 * zoomScale
            let cbRect = CGRect(
                x: contentMinX,
                y: rect.midY - cbSize / 2,
                width: cbSize,
                height: cbSize
            )
            if !isGhost {
                checkboxViewRects[node.id] = cbRect.insetBy(dx: -5, dy: -5)
            }
            let cbRadius = 5 * zoomScale
            let cbPath = CGPath(roundedRect: cbRect, cornerWidth: cbRadius, cornerHeight: cbRadius, transform: nil)

            ctx.saveGState()
            if task.checked {
                ctx.addPath(cbPath)
                ctx.setFillColor(palette.success.cgColor)
                ctx.fillPath()

                ctx.setStrokeColor(palette.successCheckmark.cgColor)
                ctx.setLineWidth(max(1.4, 2.0 * zoomScale))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cbRect.minX + cbSize * 0.24, y: cbRect.minY + cbSize * 0.52))
                ctx.addLine(to: CGPoint(x: cbRect.minX + cbSize * 0.44, y: cbRect.minY + cbSize * 0.72))
                ctx.addLine(to: CGPoint(x: cbRect.minX + cbSize * 0.78, y: cbRect.minY + cbSize * 0.30))
                ctx.strokePath()
            } else {
                ctx.addPath(cbPath)
                ctx.setStrokeColor(palette.borderControl.cgColor)
                ctx.setLineWidth(max(1.0, 1.5 * zoomScale))
                ctx.strokePath()
            }
            ctx.restoreGState()

            contentMinX = cbRect.maxX + 8 * zoomScale
        }

        // Optional progress pill ("3/5") on right side of node
        let progress = MindmapOperations.taskProgress(in: document, for: node.id)
        if progress.total > 0 {
            let pillFont = NSFont.monospacedDigitSystemFont(ofSize: max(8, 11 * zoomScale), weight: .semibold)
            let pillTextColor = progress.isAllDone ? palette.successText : palette.textSecondary
            let pillBgColor = progress.isAllDone ? palette.successSoft : palette.pill
            let pillStr = progress.label as NSString
            let pillAttrs: [NSAttributedString.Key: Any] = [
                .font: pillFont,
                .foregroundColor: pillTextColor.nsColor
            ]
            let textSize = pillStr.size(withAttributes: pillAttrs)
            let pillH = max(14, 20 * zoomScale)
            let pillW = textSize.width + 14 * zoomScale
            let pillRect = CGRect(
                x: contentMaxX - pillW,
                y: rect.midY - pillH / 2,
                width: pillW,
                height: pillH
            )
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
            ctx.saveGState()
            ctx.addPath(pillPath)
            ctx.setFillColor(pillBgColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()

            let drawRect = CGRect(
                x: pillRect.minX + (pillW - textSize.width) / 2,
                y: pillRect.minY + (pillH - textSize.height) / 2,
                width: textSize.width,
                height: textSize.height
            )
            pillStr.draw(in: drawRect, withAttributes: pillAttrs)
            contentMaxX = pillRect.minX - 8 * zoomScale
        }

        // Node text (skip drawing while inline editor is open on this exact node)
        if editingNodeId != node.id || isGhost {
            let fontSize: CGFloat = (depth == 0 ? 21 : (depth == 1 ? 17 : 16)) * zoomScale
            let fontWeight: NSFont.Weight = depth == 0 ? .semibold : (depth == 1 ? .semibold : .regular)
            let font = NSFont.systemFont(ofSize: max(8, fontSize), weight: fontWeight)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byWordWrapping
            para.alignment = depth == 0 && node.task == nil && progress.total == 0 ? .center : .left

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: textColor.nsColor,
                .paragraphStyle: para
            ]
            let availW = max(12, contentMaxX - contentMinX)
            let availH = max(12, rect.height - padV * 2)
            let measured = (node.text as NSString).boundingRect(
                with: NSSize(width: availW, height: availH + 20),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs
            )
            let drawH = min(availH, ceil(measured.height))
            let textRect = CGRect(
                x: contentMinX,
                y: rect.midY - drawH / 2,
                width: availW,
                height: drawH + 2
            )
            (node.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        }

        // Collapse badge ("+N") with 12 pt branch stub (DESIGN.md §4.6)
        let hiddenCount = MindmapOperations.hiddenDescendantCount(in: document, for: node.id)
        if hiddenCount > 0 && !isGhost {
            let isLeft = node.side == .left
            let badgeText = "+\(hiddenCount)" as NSString
            let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: max(8, 12 * zoomScale), weight: .semibold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: badgeFont,
                .foregroundColor: branchTokens.text.nsColor
            ]
            let tSize = badgeText.size(withAttributes: badgeAttrs)
            let badgeH = max(16, 22 * zoomScale)
            let badgeW = max(badgeH, tSize.width + 14 * zoomScale)
            let stubLen = 10 * zoomScale

            let badgeX = isLeft ? (rect.minX - stubLen - badgeW) : (rect.maxX + stubLen)
            let badgeRect = CGRect(x: badgeX, y: rect.midY - badgeH / 2, width: badgeW, height: badgeH)
            collapseBadgeViewRects[node.id] = badgeRect.insetBy(dx: -6, dy: -6)

            // Stub line
            ctx.saveGState()
            ctx.setStrokeColor(branchTokens.line.cgColor)
            ctx.setLineWidth(max(1.2, 2.0 * zoomScale))
            ctx.setLineCap(.round)
            ctx.beginPath()
            if isLeft {
                ctx.move(to: CGPoint(x: rect.minX, y: rect.midY))
                ctx.addLine(to: CGPoint(x: badgeRect.maxX, y: rect.midY))
            } else {
                ctx.move(to: CGPoint(x: rect.maxX, y: rect.midY))
                ctx.addLine(to: CGPoint(x: badgeRect.minX, y: rect.midY))
            }
            ctx.strokePath()

            let bPath = CGPath(roundedRect: badgeRect, cornerWidth: badgeH / 2, cornerHeight: badgeH / 2, transform: nil)
            ctx.addPath(bPath)
            ctx.setFillColor(palette.surface.cgColor)
            ctx.fillPath()
            ctx.addPath(bPath)
            ctx.setStrokeColor(branchTokens.line.cgColor)
            ctx.setLineWidth(max(1.0, 1.5 * zoomScale))
            ctx.strokePath()
            ctx.restoreGState()

            let textRect = CGRect(
                x: badgeRect.minX + (badgeW - tSize.width) / 2,
                y: badgeRect.minY + (badgeH - tSize.height) / 2,
                width: tSize.width,
                height: tSize.height
            )
            badgeText.draw(in: textRect, withAttributes: badgeAttrs)
        }
    }

    // MARK: - Geometry Math

    private func nearestAnchorPoints(from a: CGRect, to b: CGRect) -> (CGPoint, CGPoint, CGPoint, CGPoint) {
        let aSides: [(CGPoint, CGPoint)] = [
            (CGPoint(x: a.maxX, y: a.midY), CGPoint(x: 1, y: 0)),
            (CGPoint(x: a.minX, y: a.midY), CGPoint(x: -1, y: 0)),
            (CGPoint(x: a.midX, y: a.minY), CGPoint(x: 0, y: -1)),
            (CGPoint(x: a.midX, y: a.maxY), CGPoint(x: 0, y: 1))
        ]
        let bSides: [(CGPoint, CGPoint)] = [
            (CGPoint(x: b.maxX, y: b.midY), CGPoint(x: 1, y: 0)),
            (CGPoint(x: b.minX, y: b.midY), CGPoint(x: -1, y: 0)),
            (CGPoint(x: b.midX, y: b.minY), CGPoint(x: 0, y: -1)),
            (CGPoint(x: b.midX, y: b.maxY), CGPoint(x: 0, y: 1))
        ]

        var bestDist = CGFloat.greatestFiniteMagnitude
        var best = (aSides[0].0, aSides[0].1, bSides[0].0, bSides[0].1)
        for sa in aSides {
            for sb in bSides {
                let d = hypot(sa.0.x - sb.0.x, sa.0.y - sb.0.y)
                if d < bestDist {
                    bestDist = d
                    best = (sa.0, sa.1, sb.0, sb.1)
                }
            }
        }
        return best
    }

    private func cubicBezierPoint(t: CGFloat, p0: CGPoint, p1: CGPoint, p2: CGPoint, p3: CGPoint) -> CGPoint {
        let u = 1 - t
        let x = u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x
        let y = u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y
        return CGPoint(x: x, y: y)
    }

    // MARK: - Hit Testing

    private func hitNode(at point: CGPoint) -> String? {
        if let rootRect = nodeViewRects[document.rootId], rootRect.contains(point) {
            return document.rootId
        }
        for (id, rect) in nodeViewRects where id != document.rootId {
            if rect.contains(point) { return id }
        }
        return nil
    }

    private func hitCheckbox(at point: CGPoint) -> String? {
        for (id, rect) in checkboxViewRects where rect.contains(point) {
            return id
        }
        return nil
    }

    private func hitCollapseBadge(at point: CGPoint) -> String? {
        for (id, rect) in collapseBadgeViewRects where rect.contains(point) {
            return id
        }
        return nil
    }

    // MARK: - Mouse & Trackpad Events

    override func mouseMoved(with event: NSEvent) {
        currentPointerInView = convert(event.locationInWindow, from: nil)
        if linkingFromNodeId != nil {
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        currentPointerInView = point

        if editingNodeId != nil {
            finishInlineEditing(commit: true)
        }

        // Cross-link target selection mode
        if let fromId = linkingFromNodeId {
            if let targetId = hitNode(at: point), targetId != fromId {
                linkingFromNodeId = nil
                delegate?.canvasDidCreateCrossLink(from: fromId, to: targetId)
                needsDisplay = true
            } else {
                cancelCrossLinkMode()
            }
            return
        }

        // 1. Collapse badge click
        if let badgeNodeId = hitCollapseBadge(at: point) {
            delegate?.canvasDidToggleCollapse(badgeNodeId)
            return
        }

        // 2. Checkbox click
        if let cbNodeId = hitCheckbox(at: point) {
            delegate?.canvasDidToggleTaskChecked(cbNodeId)
            return
        }

        // 3. Node click / double-click / drag start
        if let nodeId = hitNode(at: point) {
            delegate?.canvasDidSelectNode(nodeId)
            if event.clickCount == 2 {
                beginInlineEditing(nodeId: nodeId)
                return
            }
            if nodeId != document.rootId {
                dragCandidateNodeId = nodeId
                dragStartPoint = point
                dragCurrentPoint = point
            }
            return
        }

        // 4. Empty space: double-click zooms to 100%, drag pans
        if event.clickCount == 2 {
            setZoom(1.0, anchorViewPoint: point)
            return
        }

        delegate?.canvasDidSelectNode(nil)
        isPanning = true
        panLastPoint = point
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentPointerInView = point

        if isPanning {
            canvasOrigin.x += point.x - panLastPoint.x
            canvasOrigin.y += point.y - panLastPoint.y
            panLastPoint = point
            repositionInlineEditorIfNeeded()
            needsDisplay = true
            return
        }

        if let candidate = dragCandidateNodeId {
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            if !isDraggingNode && moved > 6 {
                isDraggingNode = true
                draggingNodeId = candidate
            }
            if isDraggingNode, let draggedId = draggingNodeId {
                dragCurrentPoint = point
                if let hovered = hitNode(at: point),
                   hovered != draggedId,
                   !MindmapOperations.isDescendant(in: document, candidateId: hovered, of: draggedId) {
                    dropTargetNodeId = hovered
                } else {
                    dropTargetNodeId = nil
                }
                needsDisplay = true
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingNode, let draggedId = draggingNodeId, let targetId = dropTargetNodeId {
            delegate?.canvasDidMoveNode(draggedId, toParentId: targetId)
        }
        isPanning = false
        isDraggingNode = false
        dragCandidateNodeId = nil
        draggingNodeId = nil
        dropTargetNodeId = nil
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            let factor: CGFloat = 1.0 + event.scrollingDeltaY * 0.01
            setZoom(zoomScale * factor, anchorViewPoint: point)
        } else {
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
            canvasOrigin.x += event.scrollingDeltaX * multiplier
            canvasOrigin.y += event.scrollingDeltaY * multiplier
            repositionInlineEditorIfNeeded()
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let nextZoom = zoomScale * (1.0 + event.magnification)
        setZoom(nextZoom, anchorViewPoint: point)
    }

    // MARK: - Context Menu (Right-Click)

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let nodeId = hitNode(at: point), let node = document.nodes[nodeId] else {
            return nil
        }
        delegate?.canvasDidSelectNode(nodeId)

        let menu = NSMenu(title: "Knoten")
        func addItem(_ title: String, action: Selector, key: String = "", enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
            item.representedObject = nodeId
            menu.addItem(item)
        }

        addItem("Bearbeiten", action: #selector(ctxEditNode(_:)))
        menu.addItem(.separator())
        addItem("Unterknoten anlegen", action: #selector(ctxAddChild(_:)))
        addItem("Geschwisterknoten anlegen", action: #selector(ctxAddSibling(_:)), enabled: nodeId != document.rootId)
        menu.addItem(.separator())
        addItem(node.task == nil ? "Als Aufgabe markieren" : "Checkbox entfernen", action: #selector(ctxToggleTask(_:)))
        if node.task != nil {
            addItem(node.task?.checked == true ? "Als offen markieren" : "Als erledigt abhaken", action: #selector(ctxToggleDone(_:)))
        }
        if !node.childIds.isEmpty && nodeId != document.rootId {
            addItem(node.collapsed ? "Teilbaum ausklappen" : "Teilbaum einklappen", action: #selector(ctxToggleCollapse(_:)))
        }
        addItem("Querverbindung ziehen…", action: #selector(ctxStartCrossLink(_:)))

        // Color submenu
        let colorMenu = NSMenu(title: "Astfarbe")
        for c in NodeColorId.allCases {
            let item = NSMenuItem(title: c.displayName, action: #selector(ctxSelectColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [nodeId, c.rawValue]
            item.state = (node.color == c) ? .on : .off
            colorMenu.addItem(item)
        }
        colorMenu.addItem(.separator())
        let clearColor = NSMenuItem(title: "Keine Farbe", action: #selector(ctxSelectColor(_:)), keyEquivalent: "")
        clearColor.target = self
        clearColor.representedObject = [nodeId]
        clearColor.state = (node.color == nil) ? .on : .off
        colorMenu.addItem(clearColor)
        let colorParent = NSMenuItem(title: "Astfarbe", action: nil, keyEquivalent: "")
        colorParent.submenu = colorMenu
        menu.addItem(colorParent)

        menu.addItem(.separator())
        addItem("Löschen", action: #selector(ctxDeleteNode(_:)), enabled: nodeId != document.rootId)
        return menu
    }

    @objc private func ctxEditNode(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { beginInlineEditing(nodeId: id) }
    }
    @objc private func ctxAddChild(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidAddChild(parentId: id) }
    }
    @objc private func ctxAddSibling(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidAddSibling(siblingId: id, before: false) }
    }
    @objc private func ctxToggleTask(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidToggleNodeTask(id) }
    }
    @objc private func ctxToggleDone(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidToggleTaskChecked(id) }
    }
    @objc private func ctxToggleCollapse(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidToggleCollapse(id) }
    }
    @objc private func ctxStartCrossLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidRequestStartCrossLink(from: id) }
    }
    @objc private func ctxSelectColor(_ sender: NSMenuItem) {
        // [nodeId, color.rawValue] or [nodeId] for "no color"; plain strings bridge safely on Catalina.
        if let parts = sender.representedObject as? [String], let id = parts.first {
            let color = parts.count > 1 ? NodeColorId(rawValue: parts[1]) : nil
            delegate?.canvasDidSetColor(id, color: color)
        }
    }
    @objc private func ctxDeleteNode(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidDeleteNode(id) }
    }

    // MARK: - Keyboard Shortcuts (DESIGN.md §6.4)

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if event.keyCode == 53 { // Escape
            if linkingFromNodeId != nil {
                cancelCrossLinkMode()
            } else {
                delegate?.canvasDidSelectNode(nil)
            }
            return
        }

        if let typed = event.characters, typed == "?" {
            delegate?.canvasDidRequestShortcutsHelp()
            return
        }

        if flags == .shift && event.keyCode == 18 { // Shift+1 -> Fit
            delegate?.canvasDidRequestFit()
            return
        }

        guard let selId = selectedNodeId, document.nodes[selId] != nil else {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 48: // Tab -> add child
            delegate?.canvasDidAddChild(parentId: selId)
            return
        case 36, 76: // Return / Enter
            if flags == .command {
                delegate?.canvasDidToggleTaskChecked(selId)
            } else if flags == .shift {
                delegate?.canvasDidAddSibling(siblingId: selId, before: true)
            } else if flags.isEmpty {
                delegate?.canvasDidAddSibling(siblingId: selId, before: false)
            } else {
                super.keyDown(with: event)
            }
            return
        case 51, 117: // Backspace / Forward Delete
            delegate?.canvasDidDeleteNode(selId)
            return
        case 49, 120: // Space or F2 -> edit text
            if flags.isEmpty {
                beginInlineEditing(nodeId: selId)
                return
            }
        case 123: // Left arrow
            if flags == .command {
                delegate?.canvasDidSetCollapsed(selId, collapsed: true)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .left) {
                delegate?.canvasDidSelectNode(next)
            }
            return
        case 124: // Right arrow
            if flags == .command {
                delegate?.canvasDidSetCollapsed(selId, collapsed: false)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .right) {
                delegate?.canvasDidSelectNode(next)
            }
            return
        case 126: // Up arrow
            if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .up) {
                delegate?.canvasDidSelectNode(next)
            }
            return
        case 125: // Down arrow
            if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .down) {
                delegate?.canvasDidSelectNode(next)
            }
            return
        default:
            break
        }

        // Number keys 1..8 set branch color, 0 clears color
        if flags.isEmpty, let chars = event.charactersIgnoringModifiers, chars.count == 1 {
            if chars == "0" {
                delegate?.canvasDidSetColor(selId, color: nil)
                return
            }
            if let num = Int(chars), num >= 1, num <= NodeColorId.allCases.count {
                delegate?.canvasDidSetColor(selId, color: NodeColorId.allCases[num - 1])
                return
            }
        }

        super.keyDown(with: event)
    }

    // MARK: - Inline Node Text Editor

    func beginInlineEditing(nodeId: String) {
        guard let node = document.nodes[nodeId] else { return }
        finishInlineEditing(commit: true)

        editingNodeId = nodeId
        let rect = viewRect(for: node)
        let depth = MindmapOperations.nodeDepth(in: document, nodeId: nodeId)
        let palette = MindmapTheme.palette(for: effectiveAppearance)

        let container = NSView(frame: rect.insetBy(dx: -2, dy: -2))
        container.wantsLayer = true
        container.layer?.cornerRadius = min((depth == 0 ? 18 : (depth == 1 ? 14 : 10)) * zoomScale, rect.height / 2)
        container.layer?.cornerCurve = .continuous
        container.layer?.backgroundColor = (depth == 0 ? palette.nodeRootBg : palette.surface).cgColor
        container.layer?.borderWidth = 2.0
        container.layer?.borderColor = palette.nodeSelectedRing.cgColor

        let scroll = NSScrollView(frame: container.bounds.insetBy(dx: 6, dy: 4))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]

        let tv = InlineEditorTextView(frame: scroll.bounds)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        let fontSize: CGFloat = max(12, (depth == 0 ? 21 : (depth == 1 ? 17 : 16)) * zoomScale)
        let weight: NSFont.Weight = depth == 0 ? .semibold : (depth == 1 ? .semibold : .regular)
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        tv.textColor = (depth == 0 ? palette.nodeRootText : palette.nodeText).nsColor
        tv.insertionPointColor = palette.nodeSelectedRing.nsColor
        tv.drawsBackground = false
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.string = node.text
        tv.textContainerInset = NSSize(width: 2, height: 2)
        tv.delegate = self
        tv.onCommit = { [weak self] in self?.finishInlineEditing(commit: true) }
        tv.onCancel = { [weak self] in self?.finishInlineEditing(commit: false) }

        scroll.documentView = tv
        container.addSubview(scroll)
        addSubview(container)

        editorContainer = container
        editorScrollView = scroll
        editorTextView = tv

        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        needsDisplay = true
    }

    func finishInlineEditing(commit: Bool) {
        guard let nodeId = editingNodeId, let tv = editorTextView else { return }
        let newText = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        editingNodeId = nil
        editorContainer?.removeFromSuperview()
        editorContainer = nil
        editorScrollView = nil
        editorTextView = nil

        if commit && !newText.isEmpty {
            delegate?.canvasDidRenameNode(nodeId, text: newText)
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func repositionInlineEditorIfNeeded() {
        guard let nodeId = editingNodeId,
              let node = document.nodes[nodeId],
              let container = editorContainer else {
            return
        }
        let rect = viewRect(for: node)
        container.frame = rect.insetBy(dx: -2, dy: -2)
    }

    func textDidEndEditing(_ notification: Notification) {
        finishInlineEditing(commit: true)
    }
}

private final class InlineEditorTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return
            if event.modifierFlags.contains(.shift) {
                insertNewline(nil)
            } else {
                onCommit?()
            }
            return
        }
        super.keyDown(with: event)
    }
}
