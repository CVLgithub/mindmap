import AppKit
import MindmapCore
import QuartzCore

protocol MindmapCanvasDelegate: AnyObject {
    func canvasDidSelectNode(_ nodeId: String?)
    func canvasDidSelectNodeByKeyboard(_ nodeId: String)
    func canvasDidChangeZoom(_ zoom: CGFloat)
    func canvasDidAddChild(parentId: String)
    func canvasDidAddSibling(siblingId: String, before: Bool)
    func canvasDidRenameNode(_ nodeId: String, text: String)
    func canvasDidDiscardEmptyFreshNode(_ nodeId: String)
    func canvasIsFreshEmptyNode(_ nodeId: String) -> Bool
    func canvasDidRejectEmptyRename()
    func canvasLastSelectedNodeId() -> String?
    func canvasDidDeleteNode(_ nodeId: String)
    func canvasDidMoveNode(_ nodeId: String, toParentId: String, index: Int?, side: NodeSide?)
    func canvasDidSetNodePosition(_ nodeId: String, position: CanvasPoint, moveSubtree: Bool)
    func canvasDidResetNodePosition(_ nodeId: String)
    func canvasDidResetLayout()
    func canvasDidReorderSibling(_ nodeId: String, moveUp: Bool)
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
    func canvasDidClickAttachment(nodeId: String, attachment: NodeAttachment)
    func canvasDidClickPaperlessLink(_ link: PaperlessLink)
    func canvasDidPasteImage(nodeId: String, data: Data)
    func canvasDidRequestCopy()
    func canvasDidRequestCut()
    func canvasDidRequestPaste()
    func canvasDidRequestDuplicate()
    func canvasDidRequestExpandAll()
    func canvasDidRequestAddMainBranch()
}

/// Interactive CoreGraphics mindmap canvas supporting pan, zoom, dot grid, Bézier branches,
/// dashed cross-links, checkboxes, progress pills, collapse badges, inline editing and drag-reparenting.
final class MindmapCanvasView: NSView, NSTextViewDelegate {
    weak var delegate: MindmapCanvasDelegate?
    var assetImageProvider: ((String, NodeAttachment) -> NSImage?)?

    private(set) var document: MindmapDocument = MindmapOperations.createMindmap(title: "Mindmap")
    private(set) var selectedNodeId: String?
    private(set) var zoomScale: CGFloat = 1.0 {
        didSet { cachedAccessibilityRows = nil }
    }
    private var canvasOrigin: CGPoint = .zero {
        didSet { cachedAccessibilityRows = nil }
    }
    private var hasInitializedOrigin = false
    /// Export / print rendering: always light, no dot grid, all branches expanded (S6-11).
    private var isExportMode = false

    // Cross-link creation state
    private(set) var linkingFromNodeId: String?
    private var currentPointerInView: CGPoint = .zero

    // Pan / drag state
    private var isPanning = false
    private var panStartPoint: CGPoint = .zero
    private var panLastPoint: CGPoint = .zero
    private var panMoved = false
    private var panStartedOnEmptySpace = false
    private var isSpaceHeld = false
    private var spaceDidPan = false
    private var savedSmartMagnifyCamera: CameraMath.Camera?
    private var dragCandidateNodeId: String?
    private var dragStartPoint: CGPoint = .zero
    private var dragGrabOffsetWorld: CGPoint = .zero
    private var isDraggingNode = false
    private var draggingNodeId: String?
    private var dragCurrentPoint: CGPoint = .zero
    private var dragDeltaWorld: CGPoint = .zero
    private var dragMoveSubtree = true
    private var dragMovingIds: Set<String> = []
    private var dropTargetNodeId: String?
    private var dropTargetSide: NodeSide?
    private var dropInsertParentId: String?
    private var dropInsertIndex: Int?
    private var dropInsertLineWorld: (x: CGFloat, y: CGFloat, width: CGFloat)?

    // Inline editor overlay
    private(set) var editingNodeId: String?
    private var editingOriginalText: String = ""
    private var editorContainer: NSView?
    private var editorScrollView: NSScrollView?
    private var editorTextView: InlineEditorTextView?
    private let editorUndoManager = UndoManager()
    /// Animation timer for smooth 160 ms reveal (S5-09).
    private var cameraAnimTimer: Timer?

    // Cached hit-test rects in view coordinates (recomputed during draw)
    private var nodeViewRects: [String: CGRect] = [:]
    private var checkboxViewRects: [String: CGRect] = [:]
    private var collapseBadgeViewRects: [String: CGRect] = [:]
    private var attachmentViewRects: [(nodeId: String, attachment: NodeAttachment, rect: CGRect)] = []
    private var paperlessChipRects: [(link: PaperlessLink, rect: CGRect)] = []

    private var trackingArea: NSTrackingArea?
    private var glassObserver: GlassObserver?
    /// Built lazily on demand for VoiceOver and cleared on state/camera changes (zero cost when off, S7-04).
    private var cachedAccessibilityRows: [CanvasNodeAccessibilityElement]?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        glassObserver = GlassObserver { [weak self] in
            self?.needsDisplay = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Public Updates

    func update(document: MindmapDocument, selectedNodeId: String?) {
        let mapChanged = self.document.id != document.id
        let selectionChanged = self.selectedNodeId != selectedNodeId
        self.document = document
        self.selectedNodeId = selectedNodeId
        cachedAccessibilityRows = nil
        if mapChanged {
            finishInlineEditing(commit: false)
            linkingFromNodeId = nil
            hasInitializedOrigin = false
        }
        needsDisplay = true
        if selectionChanged {
            NSAccessibility.post(element: self, notification: .selectedRowsChanged)
        }
    }

    var isInCrossLinkMode: Bool { linkingFromNodeId != nil }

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

    func setZoom(_ newZoom: CGFloat, anchorViewPoint: CGPoint? = nil, allowFitMin: Bool = false) {
        let floorZoom: CGFloat = allowFitMin ? CGFloat(CameraMath.fitMinZoom) : DesignMetrics.minZoom
        let clamped = max(floorZoom, min(DesignMetrics.maxZoom, newZoom))
        guard abs(clamped - zoomScale) > 0.001 else { return }
        cancelCameraAnimation()
        let anchor = anchorViewPoint ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let worldAtAnchor = viewToCanvas(anchor)
        zoomScale = clamped
        canvasOrigin = CGPoint(
            x: anchor.x - CGFloat(worldAtAnchor.x) * zoomScale,
            y: anchor.y - CGFloat(worldAtAnchor.y) * zoomScale
        )
        clampCanvasOrigin()
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        needsDisplay = true
    }

    func zoomIn() {
        let next = CGFloat(CameraMath.stepZoomIn(from: Double(zoomScale)))
        setZoom(next)
    }

    func zoomOut() {
        let prev = CGFloat(CameraMath.stepZoomOut(from: Double(zoomScale)))
        guard abs(prev - zoomScale) > 0.001 else { return }
        setZoom(prev, allowFitMin: true)
    }

    func resetZoom() {
        setZoom(1.0)
    }

    /// Fits the whole map into the visible area, allowed down to 10% (D-02 / S6-11).
    func fitToBounds(insets: NSEdgeInsets) {
        guard bounds.width > 40, bounds.height > 40 else { return }
        cancelCameraAnimation()
        let box = LayoutEngine.boundingBox(of: document)
        let cam = CameraMath.fitCamera(
            bounds: box,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom), right: Double(insets.right))
        )
        zoomScale = CGFloat(cam.zoom)
        canvasOrigin = CGPoint(x: CGFloat(cam.origin.x), y: CGFloat(cam.origin.y))
        hasInitializedOrigin = true
        savedSmartMagnifyCamera = nil
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        needsDisplay = true
    }

    /// First view when opening a map (D-02 / S6-11): never below 60%, centered on root if larger.
    func applyInitialView(insets: NSEdgeInsets) {
        guard bounds.width > 40, bounds.height > 40 else { return }
        cancelCameraAnimation()
        let cam = CameraMath.initialCamera(
            for: document,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom), right: Double(insets.right))
        )
        zoomScale = CGFloat(cam.zoom)
        canvasOrigin = CGPoint(x: CGFloat(cam.origin.x), y: CGFloat(cam.origin.y))
        hasInitializedOrigin = true
        savedSmartMagnifyCamera = nil
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        needsDisplay = true
    }

    /// Shifts the viewport minimally so `nodeId` (or its active editor frame) sits inside the free area
    /// with 24 pt margin (S5-09). Animates in 160 ms unless Reduce Motion is enabled.
    func reveal(nodeId: String, insets: NSEdgeInsets, minZoom: CGFloat = 0, animated: Bool = true) {
        guard bounds.width > 40, bounds.height > 40, let node = document.nodes[nodeId] else { return }
        var targetRect = LayoutEngine.nodeRect(for: node)
        if editingNodeId == nodeId, let container = editorContainer {
            let topLeft = viewToCanvas(CGPoint(x: container.frame.minX, y: container.frame.minY))
            let botRight = viewToCanvas(CGPoint(x: container.frame.maxX, y: container.frame.maxY))
            targetRect = CanvasRect(left: topLeft.x, top: topLeft.y, right: botRight.x, bottom: botRight.y)
        }
        let current = CameraMath.Camera(
            origin: CanvasPoint(x: Double(canvasOrigin.x), y: Double(canvasOrigin.y)),
            zoom: Double(zoomScale)
        )
        guard let next = CameraMath.revealCamera(
            current: current,
            nodeRect: targetRect,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom), right: Double(insets.right)),
            margin: 24,
            minZoom: Double(minZoom)
        ) else { return }

        animateCamera(to: next, animated: animated && !GlassEnvironment.isMotionReduced)
    }

    private func animateCamera(to target: CameraMath.Camera, animated: Bool) {
        cancelCameraAnimation()
        let startOrigin = canvasOrigin
        let startZoom = zoomScale
        let endOrigin = CGPoint(x: CGFloat(target.origin.x), y: CGFloat(target.origin.y))
        let endZoom = CGFloat(target.zoom)

        if !animated {
            zoomScale = endZoom
            canvasOrigin = endOrigin
            repositionInlineEditorIfNeeded()
            if abs(endZoom - startZoom) > 0.001 { delegate?.canvasDidChangeZoom(zoomScale) }
            needsDisplay = true
            return
        }

        let duration: TimeInterval = 0.16
        let startTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            let elapsed = CACurrentMediaTime() - startTime
            let progress = min(1.0, elapsed / duration)
            let eased = 1.0 - pow(1.0 - progress, 3.0)
            self.zoomScale = startZoom + (endZoom - startZoom) * CGFloat(eased)
            self.canvasOrigin = CGPoint(
                x: startOrigin.x + (endOrigin.x - startOrigin.x) * CGFloat(eased),
                y: startOrigin.y + (endOrigin.y - startOrigin.y) * CGFloat(eased)
            )
            self.repositionInlineEditorIfNeeded()
            self.needsDisplay = true
            if progress >= 1.0 {
                t.invalidate()
                self.cameraAnimTimer = nil
                if abs(endZoom - startZoom) > 0.001 { self.delegate?.canvasDidChangeZoom(self.zoomScale) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        cameraAnimTimer = timer
    }

    private func cancelCameraAnimation() {
        cameraAnimTimer?.invalidate()
        cameraAnimTimer = nil
    }

    private func clampCanvasOrigin() {
        guard bounds.width > 40, bounds.height > 40 else { return }
        let box = LayoutEngine.boundingBox(of: document)
        let clamped = CameraMath.clampOrigin(
            CanvasPoint(x: Double(canvasOrigin.x), y: Double(canvasOrigin.y)),
            zoom: Double(zoomScale),
            docBounds: box,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            minVisible: 80
        )
        canvasOrigin = CGPoint(x: CGFloat(clamped.x), y: CGFloat(clamped.y))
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

    private func worldRect(for node: MindmapNode) -> CGRect {
        let r = LayoutEngine.nodeRect(for: node)
        return CGRect(x: CGFloat(r.left), y: CGFloat(r.top), width: CGFloat(r.width), height: CGFloat(r.height))
    }

    private func worldRectToViewRect(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX * zoomScale + canvasOrigin.x,
            y: rect.minY * zoomScale + canvasOrigin.y,
            width: rect.width * zoomScale,
            height: rect.height * zoomScale
        )
    }

    private func viewRect(for node: MindmapNode) -> CGRect {
        worldRectToViewRect(worldRect(for: node))
    }

    // MARK: - Drawing (1.0x World-Coordinate Space inside CGContext Transform)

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

        // 2. 24 pt dot grid (DESIGN.md §4.1) in view coordinates (omitted in export/print, S6-11)
        if !isExportMode {
            drawDotGrid(in: ctx, dirtyRect: dirtyRect, palette: palette)
        }

        let visible = MindmapOperations.visibleNodeIds(in: document)
        nodeViewRects.removeAll(keepingCapacity: true)
        checkboxViewRects.removeAll(keepingCapacity: true)
        collapseBadgeViewRects.removeAll(keepingCapacity: true)
        attachmentViewRects.removeAll(keepingCapacity: true)
        paperlessChipRects.removeAll(keepingCapacity: true)

        var nodeWorldRects: [String: CGRect] = [:]
        for id in visible {
            if let node = document.nodes[id] {
                var wr = worldRect(for: node)
                if isDraggingNode && dragMovingIds.contains(id) {
                    wr = wr.offsetBy(dx: dragDeltaWorld.x, dy: dragDeltaWorld.y)
                }
                nodeWorldRects[id] = wr
                nodeViewRects[id] = worldRectToViewRect(wr)
            }
        }

        // Enter uniform 1.0x world-coordinate transform so text, badges, thumbnails and chips
        // scale 100% proportionally at every zoom level (25%..300%) and never overflow their node box!
        ctx.saveGState()
        ctx.translateBy(x: canvasOrigin.x, y: canvasOrigin.y)
        ctx.scaleBy(x: zoomScale, y: zoomScale)

        // 3. Parent -> Child cubic Bézier branches
        drawBranches(in: ctx, visibleIds: visible, worldRects: nodeWorldRects, palette: palette)

        // 4. Cross-links (dashed + pill labels)
        drawCrossLinks(in: ctx, visibleIds: visible, worldRects: nodeWorldRects, palette: palette)

        // 5. Active cross-link preview line
        if let fromId = linkingFromNodeId, let fromWorldRect = nodeWorldRects[fromId] {
            let pointerWorld = viewToCanvas(currentPointerInView)
            drawCrossLinkPreview(
                in: ctx,
                fromRect: fromWorldRect,
                toPoint: CGPoint(x: CGFloat(pointerWorld.x), y: CGFloat(pointerWorld.y)),
                palette: palette
            )
        }

        // 5b. Sibling reorder insertion line (3 pt pill)
        if isDraggingNode, let line = dropInsertLineWorld {
            let lineRect = CGRect(x: line.x - line.width / 2, y: line.y - 1.5, width: line.width, height: 3.0)
            let linePath = CGPath(roundedRect: lineRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(linePath)
            ctx.setFillColor(palette.nodeSelectedRing.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }

        // 6. Nodes (root above non-dragged nodes; actively dragged node & subtree on top)
        let isReparentingDrag = isDraggingNode && (dropTargetNodeId != nil || dropInsertLineWorld != nil)
        let orderedIds = visible.sorted { a, b in
            let aMoving = isDraggingNode && dragMovingIds.contains(a)
            let bMoving = isDraggingNode && dragMovingIds.contains(b)
            if aMoving != bMoving { return !aMoving }
            if a == draggingNodeId { return false }
            if b == draggingNodeId { return true }
            if a == document.rootId { return false }
            if b == document.rootId { return true }
            return a < b
        }
        for id in orderedIds {
            guard let node = document.nodes[id], let wr = nodeWorldRects[id] else { continue }
            if isReparentingDrag && id == draggingNodeId {
                ctx.saveGState()
                ctx.setAlpha(0.72)
                drawNode(node, in: wr, ctx: ctx, palette: palette, isGhost: false)
                ctx.restoreGState()
            } else {
                drawNode(node, in: wr, ctx: ctx, palette: palette)
            }
        }

        ctx.restoreGState()
    }

    private func drawDotGrid(in ctx: CGContext, dirtyRect: NSRect, palette: MindmapPalette) {
        guard zoomScale > 0.35 else { return }
        let fadeAlpha: CGFloat = zoomScale >= 0.5 ? 1.0 : max(0, (zoomScale - 0.35) / 0.15)
        let step = DesignMetrics.gridSpacing * zoomScale
        guard step >= 7 else { return }

        let startCol = Int(floor((dirtyRect.minX - canvasOrigin.x) / step))
        let endCol = Int(ceil((dirtyRect.maxX - canvasOrigin.x) / step))
        let startRow = Int(floor((dirtyRect.minY - canvasOrigin.y) / step))
        let endRow = Int(ceil((dirtyRect.maxY - canvasOrigin.y) / step))

        let showMajor = zoomScale >= 0.70
        let dotRadius = max(0.85, 0.90 * zoomScale)
        let majorRadius = max(1.15, 1.25 * zoomScale)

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

    private func drawBranches(in ctx: CGContext, visibleIds: Set<String>, worldRects: [String: CGRect], palette: MindmapPalette) {
        ctx.saveGState()
        ctx.setLineCap(.round)

        for id in visibleIds {
            guard let node = document.nodes[id],
                  let parentId = node.parentId,
                  visibleIds.contains(parentId),
                  let parentRect = worldRects[parentId],
                  let childRect = worldRects[id] else {
                continue
            }

            let depth = MindmapOperations.nodeDepth(in: document, nodeId: id)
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
                let isLeft = abs(relX) > 1.0 ? (relX < 0) : (node.side == .left)
                p0 = CGPoint(x: isLeft ? parentRect.minX : parentRect.maxX, y: parentRect.midY)
                p3 = CGPoint(x: isLeft ? childRect.maxX : childRect.minX, y: childRect.midY)
                let dx = p3.x - p0.x
                p1 = CGPoint(x: p0.x + 0.5 * dx, y: p0.y)
                p2 = CGPoint(x: p3.x - 0.5 * dx, y: p3.y)
            }

            let colorId = MindmapOperations.effectiveColor(in: document, for: id) ?? .slate
            let branchTokens = MindmapTheme.branchTokens(for: colorId, appearance: effectiveAppearance)
            let completed = MindmapOperations.isSubtreeCompleted(in: document, nodeId: id)
            let highContrast = GlassEnvironment.shared.isHighContrast
            let isDarkCanvas = MindmapTheme.isDark(effectiveAppearance)
            let doneAlpha: Double = highContrast ? 1.0 : (isDarkCanvas ? 0.70 : 0.85)
            let strokeColor = completed ? branchTokens.line.withAlpha(doneAlpha) : branchTokens.line

            let baseWidth: CGFloat = (depth == 1) ? 3.0 : (depth == 2 ? 2.0 : 1.5)
            // Keep strokes legible when zoomed far out (< 0.5)
            let lineWidth = zoomScale < 0.5 ? (baseWidth * 0.5 / max(0.25, zoomScale)) : baseWidth

            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addCurve(to: p3, control1: p1, control2: p2)
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private func drawCrossLinks(in ctx: CGContext, visibleIds: Set<String>, worldRects: [String: CGRect], palette: MindmapPalette) {
        let rootRect = worldRects[document.rootId]

        for link in document.crossLinks {
            guard visibleIds.contains(link.fromId),
                  visibleIds.contains(link.toId),
                  let fromRect = worldRects[link.fromId],
                  let toRect = worldRects[link.toId] else {
                continue
            }

            // Anchor on free top or bottom side midpoints (never left/right sides occupied by tree branches).
            let rootMidY = rootRect?.midY ?? 0
            let bothBelowRoot = (fromRect.midY > rootMidY + 32) && (toRect.midY > rootMidY + 32)
            let archDownward = bothBelowRoot

            let p0 = CGPoint(x: fromRect.midX, y: archDownward ? fromRect.maxY : fromRect.minY)
            let p3 = CGPoint(x: toRect.midX, y: archDownward ? toRect.maxY : toRect.minY)
            let dist = hypot(p3.x - p0.x, p3.y - p0.y)
            var lift = max(64, dist * 0.22)

            // Extra clearance when spanning horizontally across the central root node.
            if let rr = rootRect {
                let minX = min(p0.x, p3.x)
                let maxX = max(p0.x, p3.x)
                if minX < rr.midX && maxX > rr.midX {
                    let neededY = archDownward ? (rr.maxY + 42) : (rr.minY - 42)
                    let baseMidY = (p0.y + p3.y) / 2
                    let clearance = archDownward ? max(0, neededY - baseMidY) : max(0, baseMidY - neededY)
                    lift = max(lift, clearance + 28)
                }
            }

            let sign: CGFloat = archDownward ? 1.0 : -1.0
            let p1 = CGPoint(x: p0.x, y: p0.y + sign * lift)
            let p2 = CGPoint(x: p3.x, y: p3.y + sign * lift)

            let strokeColor: RGBAColor
            if let c = link.color {
                strokeColor = MindmapTheme.branchTokens(for: c, appearance: effectiveAppearance).line
            } else {
                strokeColor = palette.link
            }

            ctx.saveGState()
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineCap(.round)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.beginPath()
            ctx.move(to: p0)
            ctx.addCurve(to: p3, control1: p1, control2: p2)
            ctx.strokePath()

            // Open triangle arrowhead at p3
            let tangentX = p3.x - p2.x
            let tangentY = p3.y - p2.y
            let angle = atan2(tangentY, tangentX)
            let arrowLen: CGFloat = 8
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

            // Optional label pill at t = 0.5 (opaque pill cleanly interrupts the dashed stroke)
            let trimmed = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let mid = cubicBezierPoint(t: 0.5, p0: p0, p1: p1, p2: p2, p3: p3)
                let font = NSFont.systemFont(ofSize: 12, weight: .medium)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: palette.linkLabelText.nsColor
                ]
                let textSize = (trimmed as NSString).size(withAttributes: attrs)
                let pillW = textSize.width + 16
                let pillH = textSize.height + 6
                let pillRect = CGRect(x: mid.x - pillW / 2, y: mid.y - pillH / 2, width: pillW, height: pillH)
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)

                ctx.saveGState()
                ctx.addPath(pillPath)
                ctx.setFillColor(palette.linkLabelBg.cgColor)
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(palette.borderMedium.cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokePath()
                ctx.restoreGState()

                let textRect = CGRect(
                    x: pillRect.minX + 8,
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

    /// Draws a node in pure 1.0x world coordinates (CGContext handles all zoom scaling uniformly).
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
        let radius = min(baseRadius, rect.height / 2, rect.width / 2)
        let nodePath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Determine node colors according to DESIGN.md §3.3 & §4.2
        let effectiveBranchColor = MindmapOperations.effectiveColor(in: document, for: node.id) ?? .slate
        let branchTokens = MindmapTheme.branchTokens(for: effectiveBranchColor, appearance: effectiveAppearance)

        let bgColor: RGBAColor
        let borderColor: RGBAColor?
        let borderWidth: CGFloat
        let textColor: RGBAColor

        let highContrast = GlassEnvironment.shared.isHighContrast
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
            borderColor = highContrast ? branchTokens.line : branchTokens.border
            borderWidth = 1.5
            let doneTextColor = highContrast ? palette.text : palette.textSecondary
            textColor = node.task?.checked == true ? doneTextColor : branchTokens.text
        } else {
            bgColor = isSelected ? palette.nodeSelectedBg : palette.nodeBg
            borderColor = highContrast ? palette.borderControl : palette.nodeBorder
            borderWidth = 1.0
            let doneTextColor = highContrast ? palette.text : palette.nodeTextDone
            textColor = node.task?.checked == true ? doneTextColor : palette.nodeText
        }

        // Selection ring (2 pt canvas gap + accent ring; 3 pt in high contrast, S7-07)
        if isSelected {
            let ringRect = rect.insetBy(dx: -3.5, dy: -3.5)
            let ringRadius = min(radius + 3.5, ringRect.height / 2)
            let ringPath = CGPath(roundedRect: ringRect, cornerWidth: ringRadius, cornerHeight: ringRadius, transform: nil)
            ctx.saveGState()
            ctx.addPath(ringPath)
            ctx.setStrokeColor(palette.nodeSelectedRing.cgColor)
            ctx.setLineWidth(highContrast ? 3.0 : 2.2)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Node fill + subtle shadow (CGContext shadow offsets/blur use base pixel space)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: (isDark ? 2 : 1.5) * zoomScale),
            blur: (isDark ? 8 : 5) * zoomScale,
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
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: 3.0, height: rect.height))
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

        // Clip all interior elements cleanly to the node's rounded box so nothing can ever spill out.
        ctx.saveGState()
        ctx.addPath(nodePath)
        ctx.clip()

        let padH: CGFloat = (depth == 0 ? 20 : (depth == 1 ? 16 : 12))
        let padV: CGFloat = (depth == 0 ? 14 : (depth == 1 ? 10 : 8))
        var contentMinX = rect.minX + padH
        var contentMaxX = rect.maxX - padH

        let hasAttachments = !node.attachments.isEmpty
        let hasPaperless = !node.paperlessLinks.isEmpty
        let reservedBelowH: CGFloat = (hasAttachments ? 84 : 0) + (hasPaperless ? CGFloat(min(node.paperlessLinks.count, 2)) * 26 + 4 : 0)
        let textAreaHeight = max(22, rect.height - padV * 2 - reservedBelowH)
        let textAreaTop = rect.minY + padV
        let headerMidY = (hasAttachments || hasPaperless) ? (textAreaTop + textAreaHeight / 2) : rect.midY

        // Optional checkbox (18x18 world pt)
        if let task = node.task {
            let cbSize: CGFloat = 18
            let cbRect = CGRect(
                x: contentMinX,
                y: headerMidY - cbSize / 2,
                width: cbSize,
                height: cbSize
            )
            if !isGhost {
                checkboxViewRects[node.id] = worldRectToViewRect(cbRect).insetBy(dx: -5, dy: -5)
            }
            let cbPath = CGPath(roundedRect: cbRect, cornerWidth: 5, cornerHeight: 5, transform: nil)

            ctx.saveGState()
            if task.checked {
                ctx.addPath(cbPath)
                ctx.setFillColor(palette.success.cgColor)
                ctx.fillPath()

                ctx.setStrokeColor(palette.successCheckmark.cgColor)
                ctx.setLineWidth(2.0)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.beginPath()
                ctx.move(to: CGPoint(x: cbRect.minX + cbSize * 0.24, y: cbRect.minY + cbSize * 0.52))
                ctx.addLine(to: CGPoint(x: cbRect.minX + cbSize * 0.44, y: cbRect.minY + cbSize * 0.72))
                ctx.addLine(to: CGPoint(x: cbRect.minX + cbSize * 0.78, y: cbRect.minY + cbSize * 0.30))
                ctx.strokePath()
            } else {
                ctx.addPath(cbPath)
                let cbStroke = (depth == 1 || highContrast) ? branchTokens.line : palette.borderControl
                ctx.setStrokeColor(cbStroke.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokePath()
            }
            ctx.restoreGState()

            contentMinX = cbRect.maxX + 8
        }

        // Optional progress pill ("3/5") on right side of node
        let progress = MindmapOperations.taskProgress(in: document, for: node.id)
        if progress.total > 0 {
            let pillFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            let pillTextColor = progress.isAllDone ? palette.successText : palette.textSecondary
            let pillBgColor = progress.isAllDone ? palette.successSoft : palette.pill
            let pillStr = progress.label as NSString
            let pillAttrs: [NSAttributedString.Key: Any] = [
                .font: pillFont,
                .foregroundColor: pillTextColor.nsColor
            ]
            let textSize = pillStr.size(withAttributes: pillAttrs)
            let pillH: CGFloat = 20
            let pillW = textSize.width + 14
            let pillRect = CGRect(
                x: contentMaxX - pillW,
                y: headerMidY - pillH / 2,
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
            contentMaxX = pillRect.minX - 8
        }

        // Node text (with Etappe 2 typographic math rendering + error badge)
        if editingNodeId != node.id || isGhost {
            let fontSize: CGFloat = (depth == 0 ? 21 : (depth == 1 ? 17 : 16))
            let fontWeight: NSFont.Weight = depth == 0 ? .semibold : (depth == 1 ? .semibold : .regular)
            let baseFont = NSFont.systemFont(ofSize: fontSize, weight: fontWeight)
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byWordWrapping
            para.alignment = depth == 0 && node.task == nil && progress.total == 0 ? .center : .left

            let segments = MathSupport.parseMathSegments(node.text)
            let hasMathSegs = segments.contains { $0.isMath }
            let hasDisplayMath = segments.contains {
                if case .displayMath = $0 { return true }
                return false
            }
            let mathErrors = segments.compactMap { seg -> String? in
                guard seg.isMath else { return nil }
                return MathSupport.validateLatex(seg.content)
            }

            let attributed: NSAttributedString
            if hasMathSegs {
                let built = NSMutableAttributedString()
                let mathFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
                for seg in segments {
                    switch seg {
                    case .text(let t):
                        built.append(NSAttributedString(string: t, attributes: [
                            .font: baseFont,
                            .foregroundColor: textColor.nsColor,
                            .paragraphStyle: para
                        ]))
                    case .inlineMath(let latex):
                        let isValid = MathSupport.validateLatex(latex) == nil
                        let rendered = isValid ? MathSupport.renderMathUnicode(latex) : seg.raw
                        built.append(NSAttributedString(string: rendered, attributes: [
                            .font: mathFont,
                            .foregroundColor: (isValid ? textColor : palette.danger).nsColor,
                            .paragraphStyle: para
                        ]))
                    case .displayMath(let latex):
                        let isValid = MathSupport.validateLatex(latex) == nil
                        let rendered = isValid ? MathSupport.renderMathUnicode(latex) : seg.raw
                        built.append(NSAttributedString(string: rendered, attributes: [
                            .font: mathFont,
                            .foregroundColor: (isValid ? textColor : palette.danger).nsColor,
                            .paragraphStyle: para
                        ]))
                    }
                }
                attributed = built
            } else {
                attributed = NSAttributedString(string: node.text, attributes: [
                    .font: baseFont,
                    .foregroundColor: textColor.nsColor,
                    .paragraphStyle: para
                ])
            }

            let availW = max(16, contentMaxX - contentMinX)
            let measured = attributed.boundingRect(
                with: NSSize(width: availW, height: textAreaHeight + 24),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let drawH = min(textAreaHeight, ceil(measured.height))
            let drawY = (hasAttachments || hasPaperless) ? textAreaTop : (rect.midY - drawH / 2)
            let textRect = CGRect(x: contentMinX, y: drawY, width: availW, height: drawH + 2)

            if hasDisplayMath && mathErrors.isEmpty {
                let tintBg = (depth == 0) ? RGBAColor.white(0.10) : palette.surfaceSubtle.withAlpha(0.7)
                let boxRect = textRect.insetBy(dx: -4, dy: -2)
                let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
                ctx.saveGState()
                ctx.addPath(boxPath)
                ctx.setFillColor(tintBg.cgColor)
                ctx.fillPath()
                ctx.restoreGState()
            }

            attributed.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])

            // Calm math syntax error badge if any formula has invalid LaTeX
            if !mathErrors.isEmpty && !isGhost {
                let errText = "Formelfehler" as NSString
                let errFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
                let errAttrs: [NSAttributedString.Key: Any] = [.font: errFont, .foregroundColor: palette.danger.nsColor]
                let eSize = errText.size(withAttributes: errAttrs)
                let eRect = CGRect(x: rect.maxX - eSize.width - 14, y: rect.minY + 3, width: eSize.width + 10, height: eSize.height + 3)
                let ePath = CGPath(roundedRect: eRect, cornerWidth: eRect.height / 2, cornerHeight: eRect.height / 2, transform: nil)
                ctx.saveGState()
                ctx.addPath(ePath)
                ctx.setFillColor(palette.dangerSoft.cgColor)
                ctx.fillPath()
                ctx.restoreGState()
                errText.draw(in: CGRect(x: eRect.minX + 5, y: eRect.minY + 1.5, width: eSize.width, height: eSize.height), withAttributes: errAttrs)
            }
        }

        // Etappe 3: Attachment thumbnail preview inside node
        var extraCursorY = textAreaTop + textAreaHeight + 4
        if let firstAttachment = node.attachments.first {
            let thumbW = min(144, max(48, rect.width - padH * 2))
            let thumbH: CGFloat = 74
            let thumbRect = CGRect(x: rect.minX + padH, y: extraCursorY, width: thumbW, height: thumbH)
            if !isGhost {
                attachmentViewRects.append((nodeId: node.id, attachment: firstAttachment, rect: worldRectToViewRect(thumbRect)))
            }
            let tPath = CGPath(roundedRect: thumbRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.saveGState()
            ctx.addPath(tPath)
            ctx.setFillColor(palette.surfaceSubtle.cgColor)
            ctx.fillPath()
            if let img = assetImageProvider?(document.id, firstAttachment) {
                ctx.saveGState()
                ctx.addPath(tPath)
                ctx.clip()
                img.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
                ctx.restoreGState()
            } else {
                let placeholder = (firstAttachment.type == .sketch ? "Skizze" : "Bild") as NSString
                let pAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: palette.textSecondary.nsColor
                ]
                let pSize = placeholder.size(withAttributes: pAttrs)
                placeholder.draw(in: CGRect(x: thumbRect.midX - pSize.width / 2, y: thumbRect.midY - pSize.height / 2, width: pSize.width, height: pSize.height), withAttributes: pAttrs)
            }
            ctx.addPath(tPath)
            ctx.setStrokeColor(palette.borderSubtle.cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokePath()
            ctx.restoreGState()

            extraCursorY += thumbH + 6
        }

        // Etappe 4: Paperless-ngx document chips inside node
        if hasPaperless {
            let chipFont = NSFont.systemFont(ofSize: 11, weight: .medium)
            let chipMaxW = max(54, rect.width - padH * 2)
            let chipH: CGFloat = 21
            for link in node.paperlessLinks.prefix(2) {
                let chipRect = CGRect(x: rect.minX + padH, y: extraCursorY, width: chipMaxW, height: chipH)
                if !isGhost {
                    paperlessChipRects.append((link: link, rect: worldRectToViewRect(chipRect)))
                }
                let cPath = CGPath(roundedRect: chipRect, cornerWidth: chipH / 2, cornerHeight: chipH / 2, transform: nil)
                ctx.saveGState()
                ctx.addPath(cPath)
                ctx.setFillColor((depth == 0 ? RGBAColor.white(0.14) : palette.accentSoft).cgColor)
                ctx.fillPath()
                ctx.restoreGState()

                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                let labelStr = "Dok: \(link.title)" as NSString
                let cAttrs: [NSAttributedString.Key: Any] = [
                    .font: chipFont,
                    .foregroundColor: (depth == 0 ? palette.nodeRootText : palette.accentText).nsColor,
                    .paragraphStyle: para
                ]
                let textH: CGFloat = 14
                labelStr.draw(
                    in: CGRect(x: chipRect.minX + 8, y: chipRect.midY - textH / 2, width: chipMaxW - 16, height: textH),
                    withAttributes: cAttrs
                )
                extraCursorY += chipH + 5
            }
        }

        ctx.restoreGState() // End interior clip

        // Collapse badge ("+N") with 10 pt branch stub outside the node box (DESIGN.md §4.6)
        let hiddenCount = MindmapOperations.hiddenDescendantCount(in: document, for: node.id)
        if hiddenCount > 0 && !isGhost {
            let isLeft = node.side == .left
            let badgeText = "+\(hiddenCount)" as NSString
            let badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: badgeFont,
                .foregroundColor: branchTokens.text.nsColor
            ]
            let tSize = badgeText.size(withAttributes: badgeAttrs)
            let badgeH: CGFloat = 22
            let badgeW = max(badgeH, tSize.width + 14)
            let stubLen: CGFloat = 10

            let badgeX = isLeft ? (rect.minX - stubLen - badgeW) : (rect.maxX + stubLen)
            let badgeRect = CGRect(x: badgeX, y: rect.midY - badgeH / 2, width: badgeW, height: badgeH)
            collapseBadgeViewRects[node.id] = worldRectToViewRect(badgeRect).insetBy(dx: -6, dy: -6)

            // Stub line
            ctx.saveGState()
            ctx.setStrokeColor(branchTokens.line.cgColor)
            ctx.setLineWidth(2.0)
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
            ctx.setLineWidth(1.5)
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

    // MARK: - Benchmark Helpers (used only by `--run-benchmarks`)

    func benchmarkPan(dx: CGFloat, dy: CGFloat) {
        cancelCameraAnimation()
        canvasOrigin.x += dx
        canvasOrigin.y += dy
        clampCanvasOrigin()
        repositionInlineEditorIfNeeded()
        needsDisplay = true
    }

    func benchmarkHitTest(at point: CGPoint) -> String? {
        if let id = hitCollapseBadge(at: point) { return id }
        if let id = hitCheckbox(at: point) { return id }
        return hitNode(at: point)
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
        cancelCameraAnimation()
        let point = convert(event.locationInWindow, from: nil)
        currentPointerInView = point

        if editingNodeId != nil {
            finishInlineEditing(commit: true)
        }

        // Space + drag pans anywhere, even over nodes (S5-08 / DESIGN.md §4.1)
        if isSpaceHeld {
            isPanning = true
            panStartedOnEmptySpace = false
            panMoved = false
            panStartPoint = point
            panLastPoint = point
            spaceDidPan = true
            NSCursor.closedHand.set()
            return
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

        // 2b. Attachment thumbnail click -> Lightbox
        for entry in attachmentViewRects where entry.rect.contains(point) {
            delegate?.canvasDidSelectNode(entry.nodeId)
            delegate?.canvasDidClickAttachment(nodeId: entry.nodeId, attachment: entry.attachment)
            return
        }

        // 2c. Paperless document chip click -> Open in browser
        for entry in paperlessChipRects where entry.rect.contains(point) {
            delegate?.canvasDidClickPaperlessLink(entry.link)
            return
        }

        // 3. Node click / double-click / drag start (all nodes including root can be freely moved)
        if let nodeId = hitNode(at: point) {
            delegate?.canvasDidSelectNode(nodeId)
            if event.clickCount == 2 {
                beginInlineEditing(nodeId: nodeId)
                return
            }
            if let node = document.nodes[nodeId] {
                let worldStart = viewToCanvas(point)
                dragCandidateNodeId = nodeId
                dragStartPoint = point
                dragCurrentPoint = point
                dragGrabOffsetWorld = CGPoint(
                    x: CGFloat(worldStart.x - node.position.x),
                    y: CGFloat(worldStart.y - node.position.y)
                )
            }
            return
        }

        // 4. Empty space: double-click zooms to 100%, drag pans (only click without movement > 3 pt deselects)
        if event.clickCount == 2 {
            setZoom(1.0, anchorViewPoint: point)
            return
        }

        isPanning = true
        panStartedOnEmptySpace = true
        panMoved = false
        panStartPoint = point
        panLastPoint = point
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentPointerInView = point

        if isPanning {
            if hypot(point.x - panStartPoint.x, point.y - panStartPoint.y) > 3 {
                panMoved = true
            }
            canvasOrigin.x += point.x - panLastPoint.x
            canvasOrigin.y += point.y - panLastPoint.y
            panLastPoint = point
            clampCanvasOrigin()
            repositionInlineEditorIfNeeded()
            needsDisplay = true
            return
        }

        if let candidate = dragCandidateNodeId {
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            if !isDraggingNode && moved > 5 {
                isDraggingNode = true
                draggingNodeId = candidate
            }
            if isDraggingNode, let draggedId = draggingNodeId, let dragged = document.nodes[draggedId] {
                dragCurrentPoint = point
                let cursorWorld = viewToCanvas(point)
                dragMoveSubtree = !event.modifierFlags.contains(.option)

                let targetX = CGFloat(cursorWorld.x) - dragGrabOffsetWorld.x
                let targetY = CGFloat(cursorWorld.y) - dragGrabOffsetWorld.y
                dragDeltaWorld = CGPoint(
                    x: targetX - CGFloat(dragged.position.x),
                    y: targetY - CGFloat(dragged.position.y)
                )

                if dragMoveSubtree {
                    var ids = MindmapOperations.descendantIds(in: document, of: draggedId)
                    ids.insert(draggedId)
                    dragMovingIds = ids
                } else {
                    dragMovingIds = [draggedId]
                }

                dropTargetNodeId = nil
                dropTargetSide = nil
                dropInsertParentId = nil
                dropInsertIndex = nil
                dropInsertLineWorld = nil

                if draggedId != document.rootId {
                    let visible = MindmapOperations.visibleNodeIds(in: document)
                    let cursorCG = CGPoint(x: CGFloat(cursorWorld.x), y: CGFloat(cursorWorld.y))

                    for id in visible {
                        if id == draggedId { continue }
                        if MindmapOperations.isDescendant(in: document, candidateId: id, of: draggedId) { continue }
                        if id == dragged.parentId && dragged.manualPosition != true { continue }
                        guard let candidateNode = document.nodes[id] else { continue }
                        let hitRect = worldRect(for: candidateNode).insetBy(dx: -4, dy: -4)
                        if hitRect.contains(cursorCG) {
                            dropTargetNodeId = id
                            if id == document.rootId {
                                dropTargetSide = (cursorWorld.x < candidateNode.position.x) ? .left : .right
                            }
                            break
                        }
                    }

                    // Narrow sibling reorder gap only between/outside other same-side siblings when order changes
                    if dropTargetNodeId == nil,
                       let parentId = dragged.parentId,
                       let parent = document.nodes[parentId],
                       parent.childIds.count > 1 {
                        let oldIdx = parent.childIds.firstIndex(of: draggedId) ?? -1
                        let otherSameSide = parent.childIds.filter { cid -> Bool in
                            guard cid != draggedId, let sib = document.nodes[cid] else { return false }
                            if parentId == document.rootId && document.layout.direction == .balanced {
                                return sib.side == dragged.side
                            }
                            return true
                        }

                        var bestAdjusted: Int? = nil
                        var bestDist = CGFloat.greatestFiniteMagnitude
                        var bestLine: (x: CGFloat, y: CGFloat, width: CGFloat)? = nil

                        for sibId in otherSameSide {
                            guard let sib = document.nodes[sibId],
                                  let sibRawIdx = parent.childIds.firstIndex(of: sibId) else { continue }
                            if abs(cursorCG.x - CGFloat(sib.position.x)) > CGFloat(sib.size.width) * 0.65 {
                                continue
                            }
                            let topEdge = CGFloat(sib.position.y - sib.size.height / 2.0 - 9.0)
                            let botEdge = CGFloat(sib.position.y + sib.size.height / 2.0 + 9.0)
                            let candidates: [(rawIdx: Int, edgeY: CGFloat)] = [
                                (sibRawIdx, topEdge),
                                (sibRawIdx + 1, botEdge)
                            ]
                            for c in candidates {
                                let adjusted = (oldIdx != -1 && c.rawIdx > oldIdx) ? (c.rawIdx - 1) : c.rawIdx
                                if adjusted == oldIdx { continue }
                                let dist = abs(cursorCG.y - c.edgeY)
                                if dist < 10.0 && dist < bestDist {
                                    bestDist = dist
                                    bestAdjusted = adjusted
                                    bestLine = (CGFloat(sib.position.x), c.edgeY, CGFloat(sib.size.width) + 10.0)
                                }
                            }
                        }

                        if let idx = bestAdjusted, let line = bestLine {
                            dropInsertParentId = parentId
                            dropInsertIndex = idx
                            dropInsertLineWorld = line
                        }
                    }
                }
                needsDisplay = true
            }
        }
    }

    private func resetDragState() {
        isPanning = false
        panStartedOnEmptySpace = false
        panMoved = false
        isDraggingNode = false
        dragCandidateNodeId = nil
        draggingNodeId = nil
        dragDeltaWorld = .zero
        dragMoveSubtree = true
        dragMovingIds.removeAll()
        dropTargetNodeId = nil
        dropTargetSide = nil
        dropInsertParentId = nil
        dropInsertIndex = nil
        dropInsertLineWorld = nil
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingNode, let draggedId = draggingNodeId, let orig = document.nodes[draggedId] {
            if let targetId = dropTargetNodeId {
                let side = dropTargetSide
                resetDragState()
                delegate?.canvasDidMoveNode(draggedId, toParentId: targetId, index: nil, side: side)
            } else if let parentId = dropInsertParentId, let insertIdx = dropInsertIndex {
                resetDragState()
                delegate?.canvasDidMoveNode(draggedId, toParentId: parentId, index: insertIdx, side: nil)
            } else if hypot(dragDeltaWorld.x, dragDeltaWorld.y) > 1.0 {
                let newPos = CanvasPoint(
                    x: (orig.position.x + Double(dragDeltaWorld.x)).rounded(),
                    y: (orig.position.y + Double(dragDeltaWorld.y)).rounded()
                )
                let moveSub = dragMoveSubtree
                resetDragState()
                delegate?.canvasDidSetNodePosition(draggedId, position: newPos, moveSubtree: moveSub)
            } else {
                resetDragState()
            }
        } else {
            let clickedEmptySpace = isPanning && panStartedOnEmptySpace && !panMoved
            resetDragState()
            if clickedEmptySpace { delegate?.canvasDidSelectNode(nil) }
        }
        if isSpaceHeld { NSCursor.openHand.set() }
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        cancelCameraAnimation()
        let point = convert(event.locationInWindow, from: nil)
        isPanning = true
        panStartedOnEmptySpace = false
        panMoved = false
        panStartPoint = point
        panLastPoint = point
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseDragged(with: event)
    }

    override func otherMouseUp(with event: NSEvent) {
        isPanning = false
        panStartedOnEmptySpace = false
        panMoved = false
    }

    override func scrollWheel(with event: NSEvent) {
        cancelCameraAnimation()
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            // Ignore trackpad momentum so zooming stops cleanly when fingers lift (runde-5 kleine Punkte).
            guard event.momentumPhase.isEmpty else { return }
            let factor = CGFloat(CameraMath.wheelZoomFactor(
                deltaY: Double(event.scrollingDeltaY),
                hasPreciseDeltas: event.hasPreciseScrollingDeltas
            ))
            setZoom(zoomScale * factor, anchorViewPoint: point)
        } else {
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
            canvasOrigin.x += event.scrollingDeltaX * multiplier
            canvasOrigin.y += event.scrollingDeltaY * multiplier
            clampCanvasOrigin()
            repositionInlineEditorIfNeeded()
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        cancelCameraAnimation()
        let point = convert(event.locationInWindow, from: nil)
        let nextZoom = zoomScale * (1.0 + event.magnification)
        setZoom(nextZoom, anchorViewPoint: point)
    }

    /// Two-finger double-tap: zooms to the subtree under the pointer, second tap returns (runde-5 kleine Punkte).
    override func smartMagnify(with event: NSEvent) {
        if let saved = savedSmartMagnifyCamera {
            savedSmartMagnifyCamera = nil
            animateCamera(to: saved, animated: !GlassEnvironment.isMotionReduced)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let hitId = hitNode(at: point), let hitNode = document.nodes[hitId] else { return }
        savedSmartMagnifyCamera = CameraMath.Camera(
            origin: CanvasPoint(x: Double(canvasOrigin.x), y: Double(canvasOrigin.y)),
            zoom: Double(zoomScale)
        )
        var box = LayoutEngine.nodeRect(for: hitNode)
        let visible = MindmapOperations.visibleNodeIds(in: document)
        for descId in MindmapOperations.descendantIds(in: document, of: hitId) where visible.contains(descId) {
            if let n = document.nodes[descId] {
                let r = LayoutEngine.nodeRect(for: n)
                box = CanvasRect(
                    left: min(box.left, r.left),
                    top: min(box.top, r.top),
                    right: max(box.right, r.right),
                    bottom: max(box.bottom, r.bottom)
                )
            }
        }
        let target = CameraMath.fitCamera(
            bounds: box,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: 64, left: 48, bottom: 76, right: 48),
            padding: 36,
            maxScale: 1.5
        )
        animateCamera(to: target, animated: !GlassEnvironment.isMotionReduced)
    }

    // MARK: - Context Menu (Right-Click, S5-11)

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let nodeId = hitNode(at: point), let node = document.nodes[nodeId] else {
            let menu = NSMenu(title: "Mindmap")
            menu.autoenablesItems = false
            func addCanvasItem(_ title: String, action: Selector, enabled: Bool = true) {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                item.isEnabled = enabled
                menu.addItem(item)
            }
            addCanvasItem("Neuer Ast", action: #selector(ctxAddMainBranch(_:)))
            addCanvasItem("Einsetzen", action: #selector(ctxPaste(_:)), enabled: hasPasteableContent())
            menu.addItem(.separator())
            addCanvasItem("Einpassen", action: #selector(ctxFit(_:)))
            addCanvasItem("Alles ausklappen", action: #selector(ctxExpandAll(_:)))
            return menu
        }
        delegate?.canvasDidSelectNode(nodeId)

        let menu = NSMenu(title: "Knoten")
        menu.autoenablesItems = false
        func addItem(_ title: String, action: Selector, key: String = "", enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.isEnabled = enabled
            item.representedObject = nodeId
            menu.addItem(item)
        }

        addItem("Bearbeiten", action: #selector(ctxEditNode(_:)))
        menu.addItem(.separator())
        addItem("Kind anlegen", action: #selector(ctxAddChild(_:)))
        addItem("Daneben anlegen", action: #selector(ctxAddSibling(_:)), enabled: nodeId != document.rootId)
        addItem("Duplizieren", action: #selector(ctxDuplicate(_:)), enabled: nodeId != document.rootId)
        menu.addItem(.separator())
        addItem("Kopieren", action: #selector(ctxCopy(_:)))
        addItem("Ausschneiden", action: #selector(ctxCut(_:)), enabled: nodeId != document.rootId)
        addItem("Einsetzen", action: #selector(ctxPaste(_:)), enabled: hasPasteableContent())
        menu.addItem(.separator())
        addItem(node.task == nil ? "Checkbox hinzufügen" : "Checkbox entfernen", action: #selector(ctxToggleTask(_:)))
        if node.task != nil {
            addItem(node.task?.checked == true ? "Als offen markieren" : "Als erledigt markieren", action: #selector(ctxToggleDone(_:)))
        }
        if !node.childIds.isEmpty {
            addItem(node.collapsed ? "Ausklappen" : "Einklappen", action: #selector(ctxToggleCollapse(_:)))
        }
        addItem("Querverbindung anlegen…", action: #selector(ctxStartCrossLink(_:)))

        let hasAnyManual = MindmapOperations.hasManualPositions(in: document)
        if node.manualPosition == true || hasAnyManual {
            menu.addItem(.separator())
            if node.manualPosition == true {
                addItem("Position zurücksetzen", action: #selector(ctxResetNodePosition(_:)))
            }
            if hasAnyManual {
                addItem("Alle automatisch anordnen", action: #selector(ctxResetLayout(_:)))
            }
        }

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

    private func hasPasteableContent() -> Bool {
        let pb = NSPasteboard.general
        let custom = NSPasteboard.PasteboardType("de.cvl.mindmap.subtree")
        return pb.data(forType: custom) != nil
            || pb.data(forType: .png) != nil
            || pb.data(forType: .tiff) != nil
            || (pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    }

    @objc private func ctxAddMainBranch(_ sender: NSMenuItem) { delegate?.canvasDidRequestAddMainBranch() }
    @objc private func ctxFit(_ sender: NSMenuItem) { delegate?.canvasDidRequestFit() }
    @objc private func ctxExpandAll(_ sender: NSMenuItem) { delegate?.canvasDidRequestExpandAll() }
    @objc private func ctxCopy(_ sender: NSMenuItem) { delegate?.canvasDidRequestCopy() }
    @objc private func ctxCut(_ sender: NSMenuItem) { delegate?.canvasDidRequestCut() }
    @objc private func ctxPaste(_ sender: NSMenuItem) { delegate?.canvasDidRequestPaste() }
    @objc private func ctxDuplicate(_ sender: NSMenuItem) { delegate?.canvasDidRequestDuplicate() }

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
    @objc private func ctxResetNodePosition(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidResetNodePosition(id) }
    }
    @objc private func ctxResetLayout(_ sender: NSMenuItem) {
        delegate?.canvasDidResetLayout()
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

    // MARK: - Keyboard Shortcuts (DESIGN.md §6.4 & S5-08)

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if event.keyCode == 53 { // Escape
            if isDraggingNode {
                resetDragState()
                needsDisplay = true
            } else if linkingFromNodeId != nil {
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

        // Space held: pan mode on drag; tapping Space opens editor on keyUp (S5-08)
        if event.keyCode == 49 && flags.isEmpty {
            if !event.isARepeat {
                isSpaceHeld = true
                spaceDidPan = false
                NSCursor.openHand.set()
            }
            return
        }

        // Without selection, the first navigation/action key brings back the last selected node (or root) without mutating.
        guard let selId = selectedNodeId, document.nodes[selId] != nil else {
            let isRestoreKey = [48, 36, 76, 120, 123, 124, 125, 126].contains(event.keyCode)
                || isPrintableStartTypingEvent(event, flags: flags)
            if isRestoreKey {
                let fallback = delegate?.canvasLastSelectedNodeId().flatMap { document.nodes[$0] != nil ? $0 : nil } ?? document.rootId
                delegate?.canvasDidSelectNodeByKeyboard(fallback)
                return
            }
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 48: // Tab -> add child (Shift+Tab does NOT add a child on canvas)
            if flags.isEmpty {
                delegate?.canvasDidAddChild(parentId: selId)
                return
            }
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
        case 120: // F2 -> edit text
            if flags.isEmpty {
                beginInlineEditing(nodeId: selId)
                return
            }
        case 123: // Left arrow
            if flags == .command {
                delegate?.canvasDidSetCollapsed(selId, collapsed: true)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .left) {
                delegate?.canvasDidSelectNodeByKeyboard(next)
            }
            return
        case 124: // Right arrow
            if flags == .command {
                delegate?.canvasDidSetCollapsed(selId, collapsed: false)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .right) {
                delegate?.canvasDidSelectNodeByKeyboard(next)
            }
            return
        case 126: // Up arrow
            if flags == .option {
                delegate?.canvasDidReorderSibling(selId, moveUp: true)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .up) {
                delegate?.canvasDidSelectNodeByKeyboard(next)
            }
            return
        case 125: // Down arrow
            if flags == .option {
                delegate?.canvasDidReorderSibling(selId, moveUp: false)
            } else if let next = MindmapOperations.findNextNode(in: document, from: selId, direction: .down) {
                delegate?.canvasDidSelectNodeByKeyboard(next)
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

        // Printable character without ⌘/⌃: open inline editor replacing text and forward event for IME/accents (S5-08)
        if isPrintableStartTypingEvent(event, flags: flags) {
            beginInlineEditing(nodeId: selId, replaceWithEvent: event)
            return
        }

        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 && isSpaceHeld {
            let didPan = spaceDidPan
            isSpaceHeld = false
            spaceDidPan = false
            NSCursor.arrow.set()
            if !didPan {
                if let selId = selectedNodeId, document.nodes[selId] != nil {
                    beginInlineEditing(nodeId: selId)
                } else {
                    let fallback = delegate?.canvasLastSelectedNodeId().flatMap { document.nodes[$0] != nil ? $0 : nil } ?? document.rootId
                    delegate?.canvasDidSelectNodeByKeyboard(fallback)
                }
            }
            return
        }
        super.keyUp(with: event)
    }

    private func isPrintableStartTypingEvent(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        guard !flags.contains(.command), !flags.contains(.control) else { return false }
        guard let chars = event.characters, !chars.isEmpty else { return false }
        for scalar in chars.unicodeScalars {
            // Exclude control chars, DEL, and macOS function key private-use range U+F700...U+F8FF
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        }
        return true
    }

    // MARK: - Inline Node Text Editor (S5-08)

    func beginInlineEditing(nodeId: String, replaceWithEvent initialEvent: NSEvent? = nil) {
        guard let node = document.nodes[nodeId] else { return }
        finishInlineEditing(commit: true)

        editingNodeId = nodeId
        editingOriginalText = node.text
        let depth = MindmapOperations.nodeDepth(in: document, nodeId: nodeId)
        let palette = MindmapTheme.palette(for: effectiveAppearance)

        let editorFrame = computeEditorFrame(for: node, text: initialEvent != nil ? "" : node.text)
        let container = NSView(frame: editorFrame)
        container.wantsLayer = true
        container.layer?.cornerRadius = min((depth == 0 ? 18 : (depth == 1 ? 14 : 10)) * max(0.8, zoomScale), editorFrame.height / 2)
        container.layer?.cornerCurve = .continuous
        container.layer?.backgroundColor = (depth == 0 ? palette.nodeRootBg : palette.surface).cgColor
        container.layer?.borderWidth = 2.0
        container.layer?.borderColor = palette.nodeSelectedRing.cgColor

        let scroll = OverlayScrollView(frame: container.bounds.insetBy(dx: 8, dy: 5))
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autoresizingMask = [.width, .height]

        let tv = InlineEditorTextView(frame: scroll.bounds)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        let fontSize = editorFontSize(forDepth: depth)
        let weight: NSFont.Weight = depth == 0 ? .semibold : (depth == 1 ? .semibold : .regular)
        tv.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        tv.textColor = (depth == 0 ? palette.nodeRootText : palette.nodeText).nsColor
        tv.insertionPointColor = palette.nodeSelectedRing.nsColor
        tv.placeholderText = "Neuer Knoten"
        tv.placeholderColor = (depth == 0 ? palette.nodeRootText.withAlpha(0.5) : palette.textTertiary).nsColor
        tv.drawsBackground = false
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.string = initialEvent != nil ? "" : node.text
        tv.textContainerInset = NSSize(width: 2, height: 2)
        editorUndoManager.removeAllActions()
        tv.allowsUndo = true
        tv.delegate = self
        tv.onCommit = { [weak self] in self?.finishInlineEditing(commit: true) }
        tv.onTab = { [weak self] isShift in self?.handleEditorTab(isShift: isShift) }
        // Esc commits text and keeps selection (S5-08 / DESIGN.md §6.4); empty fresh node is discarded.
        tv.onEscape = { [weak self] in self?.finishInlineEditing(commit: true) }

        scroll.documentView = tv
        container.addSubview(scroll)
        addSubview(container)

        editorContainer = container
        editorScrollView = scroll
        editorTextView = tv

        window?.makeFirstResponder(tv)
        if let evt = initialEvent {
            tv.keyDown(with: evt)
        } else {
            tv.selectAll(nil)
        }
        needsDisplay = true
    }

    private func handleEditorTab(isShift: Bool) {
        guard let nodeId = editingNodeId, let tv = editorTextView else { return }
        let trimmed = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        if isShift {
            finishInlineEditing(commit: true)
            return
        }
        // Tab while a freshly created node is still empty keeps the editor open (DESIGN.md §6.4).
        if trimmed.isEmpty && (delegate?.canvasIsFreshEmptyNode(nodeId) == true) {
            return
        }
        finishInlineEditing(commit: true)
        if document.nodes[nodeId] != nil {
            delegate?.canvasDidAddChild(parentId: nodeId)
        }
    }

    func finishInlineEditing(commit: Bool) {
        guard let nodeId = editingNodeId, let tv = editorTextView else { return }
        let newText = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = editingOriginalText
        editingNodeId = nil
        editorContainer?.removeFromSuperview()
        editorContainer = nil
        editorScrollView = nil
        editorTextView = nil
        editorUndoManager.removeAllActions()

        if commit {
            if newText.isEmpty {
                if delegate?.canvasIsFreshEmptyNode(nodeId) == true {
                    delegate?.canvasDidDiscardEmptyFreshNode(nodeId)
                } else if !original.isEmpty {
                    delegate?.canvasDidRejectEmptyRename()
                }
            } else if newText != original {
                delegate?.canvasDidRenameNode(nodeId, text: newText)
            }
        }
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func editorFontSize(forDepth depth: Int) -> CGFloat {
        max(12, (depth == 0 ? 21 : (depth == 1 ? 17 : 16)) * zoomScale)
    }

    /// Computes growing editor frame keeping the parent-facing edge anchored (S5-08).
    private func computeEditorFrame(for node: MindmapNode, text: String) -> CGRect {
        let baseRect = viewRect(for: node)
        let depth = MindmapOperations.nodeDepth(in: document, nodeId: node.id)
        let progress = MindmapOperations.taskProgress(in: document, for: node.id)
        let estimated = LayoutEngine.estimateNodeSize(
            text: text.isEmpty ? "Neuer Knoten" : text,
            depth: depth,
            hasTask: node.task != nil,
            hasProgressPill: progress.total > 0
        )
        let targetW = max(baseRect.width + 8, max(160, CGFloat(estimated.width) * zoomScale + 12))
        let targetH = max(baseRect.height + 6, max(38, CGFloat(estimated.height) * zoomScale + 8))

        let x: CGFloat
        if depth == 0 {
            x = baseRect.midX - targetW / 2
        } else if node.side == .left {
            // Right edge faces parent -> grow leftward
            x = baseRect.maxX - targetW
        } else {
            // Left edge faces parent -> grow rightward
            x = baseRect.minX
        }
        // Top edge stays fixed -> grow downward
        let y = baseRect.minY - 3
        return CGRect(x: x, y: y, width: targetW, height: targetH)
    }

    private func repositionInlineEditorIfNeeded() {
        guard let nodeId = editingNodeId,
              let node = document.nodes[nodeId],
              let container = editorContainer,
              let tv = editorTextView else {
            return
        }
        let depth = MindmapOperations.nodeDepth(in: document, nodeId: nodeId)
        let weight: NSFont.Weight = depth == 0 ? .semibold : (depth == 1 ? .semibold : .regular)
        tv.font = NSFont.systemFont(ofSize: editorFontSize(forDepth: depth), weight: weight)
        container.frame = computeEditorFrame(for: node, text: tv.string)
    }

    /// Only for the open editor. Undo in the text never touches the map.
    func undoManager(for view: NSTextView) -> UndoManager? {
        return editorUndoManager
    }

    func textDidChange(_ notification: Notification) {
        repositionInlineEditorIfNeeded()
        editorTextView?.needsDisplay = true
    }

    func textDidEndEditing(_ notification: Notification) {
        finishInlineEditing(commit: true)
    }

    // MARK: - Clipboard Actions (⌘C, ⌘X, ⌘V on Canvas, S5-11)

    @objc func copy(_ sender: Any?) {
        guard editingNodeId == nil else { return }
        delegate?.canvasDidRequestCopy()
    }

    @objc func cut(_ sender: Any?) {
        guard editingNodeId == nil else { return }
        delegate?.canvasDidRequestCut()
    }

    @objc func paste(_ sender: Any?) {
        guard editingNodeId == nil else { return }
        delegate?.canvasDidRequestPaste()
    }

    // MARK: - Etappe 5: Full-Canvas PNG (2x) & PDF Export

    func renderExportPNGData(scale: CGFloat = 2.0) -> Data? {
        let offscreen = makeExportCanvasView()
        let pixelW = max(1, Int((offscreen.bounds.width * scale).rounded()))
        let pixelH = max(1, Int((offscreen.bounds.height * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = offscreen.bounds.size
        let prevAppearance = NSAppearance.current
        NSAppearance.current = offscreen.appearance
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            // The canvas is flipped, a bitmap context is not: without this the image is upside down.
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: offscreen.bounds.height)
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            offscreen.draw(offscreen.bounds)
            ctx.flushGraphics()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSAppearance.current = prevAppearance
        return rep.representation(using: .png, properties: [:])
    }

    func renderExportPDFData() -> Data {
        let offscreen = makeExportCanvasView()
        let prevAppearance = NSAppearance.current
        NSAppearance.current = offscreen.appearance
        let data = offscreen.dataWithPDF(inside: offscreen.bounds)
        NSAppearance.current = prevAppearance
        return data
    }

    /// Always light, without dot grid, with all collapsed branches expanded (S6-11).
    func makeExportCanvasView() -> MindmapCanvasView {
        var expanded = document
        var didExpand = false
        for (id, var node) in expanded.nodes where node.collapsed {
            node.collapsed = false
            expanded.nodes[id] = node
            didExpand = true
        }
        if didExpand {
            expanded = LayoutEngine.computeLayout(expanded)
        }

        let box = LayoutEngine.boundingBox(of: expanded)
        let pad: CGFloat = 64
        let width = max(640, ceil(CGFloat(box.width)) + pad * 2)
        let height = max(420, ceil(CGFloat(box.height)) + pad * 2)

        let exportView = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        exportView.appearance = NSAppearance(named: .aqua)
        exportView.isExportMode = true
        exportView.assetImageProvider = assetImageProvider
        exportView.document = expanded
        exportView.selectedNodeId = nil
        exportView.zoomScale = 1.0
        exportView.canvasOrigin = CGPoint(x: width / 2 - CGFloat(box.midX), y: height / 2 - CGFloat(box.midY))
        exportView.hasInitializedOrigin = true
        return exportView
    }

    // MARK: - VoiceOver / NSAccessibility (S7-04, built lazily only when queried)

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .outline }
    override func accessibilityLabel() -> String? { document.title }

    private func buildAccessibilityRowsIfNeeded() -> [CanvasNodeAccessibilityElement] {
        if let cached = cachedAccessibilityRows { return cached }
        let order = MindmapOperations.visibleOutlineOrder(in: document)
        var elements: [CanvasNodeAccessibilityElement] = []
        elements.reserveCapacity(order.count)

        for id in order {
            guard let node = document.nodes[id] else { continue }
            let depth = MindmapOperations.nodeDepth(in: document, nodeId: id)
            let label = MindmapOperations.accessibleNodeLabel(in: document, nodeId: id)
            let viewRect = worldRectToViewRect(worldRect(for: node))
            let screenRect: NSRect
            if let win = window {
                screenRect = win.convertToScreen(convert(viewRect, to: nil))
            } else {
                screenRect = viewRect
            }

            let elem = CanvasNodeAccessibilityElement(
                nodeId: id,
                parent: self,
                label: label,
                depth: depth,
                hasChildren: !node.childIds.isEmpty,
                isExpanded: !node.collapsed,
                isSelected: id == selectedNodeId,
                screenFrame: screenRect
            ) { [weak self] targetId in
                self?.delegate?.canvasDidSelectNode(targetId)
            }
            elements.append(elem)
        }
        cachedAccessibilityRows = elements
        return elements
    }

    override func accessibilityChildren() -> [Any]? {
        buildAccessibilityRowsIfNeeded()
    }

    override func accessibilityRows() -> [Any]? {
        buildAccessibilityRowsIfNeeded()
    }

    override func accessibilitySelectedRows() -> [Any]? {
        guard let selId = selectedNodeId else { return [] }
        return buildAccessibilityRowsIfNeeded().filter { $0.nodeId == selId }
    }
}

private final class CanvasNodeAccessibilityElement: NSAccessibilityElement {
    let nodeId: String
    private let onPress: (String) -> Void

    init(
        nodeId: String,
        parent: NSView,
        label: String,
        depth: Int,
        hasChildren: Bool,
        isExpanded: Bool,
        isSelected: Bool,
        screenFrame: NSRect,
        onPress: @escaping (String) -> Void
    ) {
        self.nodeId = nodeId
        self.onPress = onPress
        super.init()
        setAccessibilityRole(.row)
        setAccessibilityParent(parent)
        setAccessibilityLabel(label)
        setAccessibilityDisclosureLevel(depth)
        if hasChildren {
            setAccessibilityDisclosed(isExpanded)
        }
        setAccessibilitySelected(isSelected)
        setAccessibilityFrame(screenFrame)
    }

    override func accessibilityPerformPress() -> Bool {
        onPress(nodeId)
        return true
    }
}

private final class InlineEditorTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onEscape: (() -> Void)?
    var onTab: ((_ isShift: Bool) -> Void)?
    var placeholderText: String = ""
    var placeholderColor: NSColor = .secondaryLabelColor

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty && !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 16),
                .foregroundColor: placeholderColor
            ]
            let inset = textContainerInset
            let pad = textContainer?.lineFragmentPadding ?? 5
            (placeholderText as NSString).draw(at: NSPoint(x: inset.width + pad, y: inset.height), withAttributes: attrs)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Let IME / dead-key composition finish before interpreting Enter/Esc/Tab (runde-5 kleine Punkte).
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 { // Escape -> commit & keep selection
            onEscape?()
            return
        }
        if event.keyCode == 48 { // Tab -> commit & add child (Shift+Tab -> commit only)
            onTab?(event.modifierFlags.contains(.shift))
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
