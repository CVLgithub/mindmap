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
    func canvasDidChangeOpenNodeText(_ nodeId: String, text: String)
    func canvasDidEndOpenNodeText()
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
    func canvasDidSelectCrossLink(_ linkId: String?)
    func canvasDidUpdateCrossLinkLabel(_ linkId: String, label: String)
    func canvasDidReconnectCrossLink(_ linkId: String, end: CrossLinkEnd, toNodeId: String)
    func canvasDidDeleteCrossLink(_ linkId: String)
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
    /// True while a map switch is waiting on the server: no keystrokes must land in the old map (F6-02).
    var isAwaitingMapSwitch = false
    var onPendingKey: ((NSEvent) -> Bool)?

    private(set) var document: MindmapDocument
    /// Visible nodes with everything needed to draw and hit them. Belongs to `document`.
    fileprivate var scene: CanvasScene
    private let caches = CanvasCaches()
    private(set) var selectedNodeId: String?
    private(set) var selectedLinkId: String?
    private var hoveredLinkId: String?
    private(set) var zoomScale: CGFloat = 1.0
    private var canvasOrigin: CGPoint = .zero
    private var hasInitializedOrigin = false
    /// Export / print rendering: always light, no dot grid, all branches expanded (S6-11).
    private var isExportMode = false
    var isDrawnInStrips = false

    // Cross-link creation, editing, floating bar & endpoint-handle dragging state
    private(set) var linkingFromNodeId: String?
    private var currentPointerInView: CGPoint = .zero
    private var draggingLinkEnd: (linkId: String, end: CrossLinkEnd, fixedNodeId: String)?
    private var draggingLinkHoverNodeId: String?
    private var draggingLinkInvalidMessage: String?
    private var dragLinkPreferredSides: [String: CrossLinkPreferredSides] = [:]
    private(set) var editingLinkId: String?
    private var editingLinkOriginalLabel: String = ""
    private var linkEditorField: CrossLinkInlineEditorField?
    private var linkBarView: CrossLinkActionBarView?
    private var linkInvalidHintView: CrossLinkHintPillView?

    /// Safe screen-space insets keeping cross-link overlays clear of sidebar, topbar, bottom toolbar, and inspector.
    var overlaySafeInsets = NSEdgeInsets(top: 56, left: 16, bottom: 72, right: 16) {
        didSet {
            guard oldValue.top != overlaySafeInsets.top
                || oldValue.left != overlaySafeInsets.left
                || oldValue.bottom != overlaySafeInsets.bottom
                || oldValue.right != overlaySafeInsets.right else { return }
            syncCrossLinkOverlays()
        }
    }

    /// Updates `overlaySafeInsets` and glides any shifted cross-link overlay with the sidebar spring.
    func updateOverlaySafeInsets(_ insets: NSEdgeInsets, animated: Bool) {
        let oldBarX = (linkBarView?.isHidden == false) ? linkBarView?.frame.minX : nil
        let oldEditorX = (linkEditorField?.superview != nil) ? linkEditorField?.frame.minX : nil
        overlaySafeInsets = insets
        guard animated else { return }
        if let oldX = oldBarX, let bar = linkBarView, !bar.isHidden {
            let shift = oldX - bar.frame.minX
            if abs(shift) > 0.5 { Motion.glide(bar, fromX: shift, with: .shell) }
        }
        if let oldX = oldEditorX, let editor = linkEditorField, editor.superview != nil {
            let shift = oldX - editor.frame.minX
            if abs(shift) > 0.5 { Motion.glide(editor, fromX: shift, with: .shell) }
        }
    }

    #if DEBUG
    var checkLinkActionBarFrameInWindow: NSRect? {
        guard let bar = linkBarView, !bar.isHidden else { return nil }
        return bar.convert(bar.bounds, to: nil)
    }
    var checkLinkEditorFrameInWindow: NSRect? {
        guard let field = linkEditorField, field.superview != nil else { return nil }
        return field.convert(field.bounds, to: nil)
    }
    var checkLinkActionBarIsMoving: Bool {
        Motion.isMoving(linkBarView?.layer)
    }
    /// Moves the map until the label of the link is at `x`. Returns where it really is.
    func checkMoveLink(_ linkId: String, toViewX x: CGFloat) -> CGFloat? {
        guard let route = scene.crossLinkRoute(linkId) else { return nil }
        cancelCameraAnimation()
        moveCanvas(by: CGPoint(x: x - canvasToView(route.labelPoint).x, y: 0))
        return canvasToView(route.labelPoint).x
    }
    #endif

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
    private var dragDeltaWorld: CGPoint = .zero
    private var dragMoveSubtree = true
    private var dropTargetNodeId: String?
    private var dropTargetSide: NodeSide?
    private var dropInsertParentId: String?
    private var dropInsertIndex: Int?
    private var dropInsertLine: CGRect?
    /// Which nodes move with the dragged one. Only changes with ⌥ or the document, not with the pointer.
    private var dragState: (isMoving: [Bool], subtree: Set<String>, bounds: CGRect, restingEnds: CGRect)?

    // Inline editor overlay
    private(set) var editingNodeId: String?
    private var editingOriginalText: String = ""
    private var editorContainer: NSView?
    private var editorScrollView: NSScrollView?
    private var editorTextView: InlineEditorTextView?
    private let editorUndoManager = UndoManager()
    /// Animation timer for smooth 160 ms reveal (S5-09).
    private var cameraAnimTimer: Timer?

    private var trackingArea: NSTrackingArea?
    private var glassObserver: GlassObserver?
    private var resignActiveObserver: NSObjectProtocol?
    /// Built lazily on demand for VoiceOver and cleared when the map changes (zero cost when off, S7-04).
    private var cachedAccessibilityRows: (all: [CanvasNodeAccessibilityElement], byId: [String: CanvasNodeAccessibilityElement])?
    private var cachedAccessibilityLinks: [CanvasCrossLinkAccessibilityElement]?

    override init(frame frameRect: NSRect) {
        let empty = MindmapOperations.createMindmap(title: "Mindmap")
        document = empty
        scene = CanvasScene(document: empty)
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        glassObserver = GlassObserver { [weak self] in
            self?.redraw()
        }
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.clearSpacePanState()
        }
    }

    deinit {
        if let resignActiveObserver = resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        clearSpacePanState()
        return super.resignFirstResponder()
    }

    private func clearSpacePanState() {
        guard isSpaceHeld else { return }
        isSpaceHeld = false
        spaceDidPan = false
        NSCursor.arrow.set()
    }

    // MARK: - Public Updates

    func update(document: MindmapDocument, selectedNodeId: String?, selectedLinkId: String? = nil) {
        let previous = self.document
        let previousSelection = self.selectedNodeId
        let previousLinkSelection = self.selectedLinkId
        let mapChanged = previous.id != document.id
        // Every letter of a note changes the document, but nothing on the canvas.
        let change = document.canvasChange(since: previous)
        let contentChanged = change != .none
        self.document = document
        self.selectedNodeId = selectedNodeId
        self.selectedLinkId = selectedLinkId.flatMap { id in
            document.crossLinks.contains(where: { $0.id == id }) ? id : nil
        }
        if contentChanged {
            if mapChanged { caches.removeTexts() }
            scene = CanvasScene(document: document, previous: mapChanged ? nil : scene)
            caches.trim(to: scene)
            cachedAccessibilityRows = nil
            cachedAccessibilityLinks = nil
        }
        if mapChanged {
            resetDragState()
            resetLinkDragState()
            finishInlineEditing(commit: false)
            finishInlineLinkEditing(commit: false)
            linkingFromNodeId = nil
            hoveredLinkId = nil
            hasInitializedOrigin = false
        } else {
            if let editId = editingNodeId, document.nodes[editId] == nil {
                finishInlineEditing(commit: false)
            }
            if let editLink = editingLinkId, !document.crossLinks.contains(where: { $0.id == editLink }) {
                finishInlineLinkEditing(commit: false)
            }
            if let fromId = linkingFromNodeId, document.nodes[fromId] == nil {
                cancelCrossLinkMode()
            }
            if let hov = hoveredLinkId, !document.crossLinks.contains(where: { $0.id == hov }) {
                hoveredLinkId = nil
            }
        }

        if contentChanged, isDraggingNode, let draggedId = draggingNodeId {
            dragState = makeDragState(for: draggedId, movesSubtree: dragMoveSubtree)
            // Another device deleted the node or hid it in a collapsed branch
            if dragState == nil { resetDragState() }
        }
        if change == .visible {
            redraw()
        } else {
            // An image that was still missing may have arrived
            let waiting = caches.nodesWithoutImage
            caches.nodesWithoutImage.removeAll()
            for id in waiting { redrawNode(id) }
            if previousSelection != selectedNodeId {
                redrawNode(previousSelection)
                redrawNode(selectedNodeId)
            }
            if previousLinkSelection != self.selectedLinkId {
                redrawCrossLink(previousLinkSelection)
                redrawCrossLink(self.selectedLinkId)
            }
        }
        syncCrossLinkOverlays()
        if previousSelection != selectedNodeId {
            previousSelection.flatMap { cachedAccessibilityRows?.byId[$0] }?.setAccessibilitySelected(false)
            selectedNodeId.flatMap { cachedAccessibilityRows?.byId[$0] }?.setAccessibilitySelected(true)
            NSAccessibility.post(element: self, notification: .selectedRowsChanged)
        }
    }

    /// The images now come from another server.
    func forgetImages() {
        caches.removeImages()
        redraw()
    }

    /// What is on screen stays there. The next drawing prepares again what it needs.
    func releaseMemory() { caches.releaseMemory() }

    /// Redraws everything, including the views that lie on top during a drag.
    private func redraw() {
        needsDisplay = true
        updateInteractionViews()
    }

    /// Redraws one node with its ring and shadow. What else lies there is drawn again with it.
    private func redrawNode(_ nodeId: String?) {
        guard let item = nodeId.flatMap({ scene.item($0) }) else { return }
        let area = worldRectToViewRect(CGRect(item.rect).insetBy(dx: -14, dy: -14)).insetBy(dx: -2, dy: -2).integral
        guard area.intersects(bounds) else { return }
        setNeedsDisplay(area)
        restingNodesView?.setNeedsDisplay(area)
        if isDraggingNode { movingNodesView?.needsDisplay = true }
    }

    /// Redraws the exact bounding area of one cross-link (curve, halo, handles and label pill).
    private func redrawCrossLink(_ linkId: String?) {
        guard let linkId = linkId, let route = scene.crossLinkRoute(linkId) else { return }
        let pad = max(24.0, 24.0 / max(0.25, zoomScale))
        let area = worldRectToViewRect(CGRect(route.bounds).insetBy(dx: -pad, dy: -pad)).insetBy(dx: -4, dy: -4).integral
        guard area.intersects(bounds) else { return }
        setNeedsDisplay(area)
        linesView?.setNeedsDisplay(area)
        restingNodesView?.setNeedsDisplay(area)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let nodeId = editingNodeId, let container = editorContainer, let tv = editorTextView {
            let depth = nodeDepth(nodeId)
            let palette = MindmapTheme.palette(for: effectiveAppearance)
            container.layer?.backgroundColor = (depth == 0 ? palette.nodeRootBg : palette.surface).cgColor
            container.layer?.borderColor = palette.nodeSelectedRing.cgColor
            tv.textColor = (depth == 0 ? palette.nodeRootText : palette.nodeText).nsColor
            tv.insertionPointColor = palette.nodeSelectedRing.nsColor
            tv.placeholderColor = (depth == 0 ? palette.nodeRootText.withAlpha(0.5) : palette.textTertiary).nsColor
            tv.needsDisplay = true
        }
        linkEditorField?.applyAppearance(effectiveAppearance)
        redraw()
    }

    var isInCrossLinkMode: Bool { linkingFromNodeId != nil }

    func startCrossLinkMode(from nodeId: String) {
        guard document.nodes[nodeId] != nil else { return }
        finishInlineEditing(commit: true)
        linkingFromNodeId = nodeId
        redraw()
    }

    func cancelCrossLinkMode() {
        guard linkingFromNodeId != nil else { return }
        linkingFromNodeId = nil
        delegate?.canvasDidCancelCrossLink()
        redraw()
    }

    func setZoom(_ newZoom: CGFloat, anchorViewPoint: CGPoint? = nil, allowFitMin: Bool = false) {
        let floorZoom: CGFloat = allowFitMin ? CGFloat(CameraMath.fitMinZoom) : DesignMetrics.minZoom
        let clamped = max(floorZoom, min(DesignMetrics.maxZoom, newZoom))
        guard abs(clamped - zoomScale) > 0.001 else { return }
        cancelCameraAnimation()
        savedSmartMagnifyCamera = nil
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
        redraw()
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
        let contentBounds = document.crossLinks.isEmpty ? scene.bounds : scene.boundsIncludingCrossLinks
        let cam = CameraMath.fitCamera(
            bounds: contentBounds,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom), right: Double(insets.right))
        )
        zoomScale = CGFloat(cam.zoom)
        canvasOrigin = CGPoint(x: CGFloat(cam.origin.x), y: CGFloat(cam.origin.y))
        hasInitializedOrigin = true
        savedSmartMagnifyCamera = nil
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        redraw()
    }

    /// First view when opening a map (D-02 / S6-11): never below 60%, centered on root if larger.
    func applyInitialView(insets: NSEdgeInsets) {
        guard bounds.width > 40, bounds.height > 40 else { return }
        cancelCameraAnimation()
        let contentBounds = document.crossLinks.isEmpty ? scene.bounds : scene.boundsIncludingCrossLinks
        let cam = CameraMath.initialCamera(
            for: document,
            docBounds: contentBounds,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            insets: CameraMath.Insets(top: Double(insets.top), left: Double(insets.left), bottom: Double(insets.bottom), right: Double(insets.right))
        )
        zoomScale = CGFloat(cam.zoom)
        canvasOrigin = CGPoint(x: CGFloat(cam.origin.x), y: CGFloat(cam.origin.y))
        hasInitializedOrigin = true
        savedSmartMagnifyCamera = nil
        repositionInlineEditorIfNeeded()
        delegate?.canvasDidChangeZoom(zoomScale)
        redraw()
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
            redraw()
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
            self.redraw()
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
        let clamped = CameraMath.clampOrigin(
            CanvasPoint(x: Double(canvasOrigin.x), y: Double(canvasOrigin.y)),
            zoom: Double(zoomScale),
            docBounds: scene.bounds,
            viewport: CanvasSize(width: Double(bounds.width), height: Double(bounds.height)),
            minVisible: 80
        )
        canvasOrigin = CGPoint(x: CGFloat(clamped.x), y: CGFloat(clamped.y))
    }

    /// Draws only if the map really moved: at its edge, and with the last events of a gesture, nothing changes.
    @discardableResult
    private func moveCanvas(by delta: CGPoint) -> Bool {
        let before = canvasOrigin
        canvasOrigin.x += delta.x
        canvasOrigin.y += delta.y
        clampCanvasOrigin()
        guard canvasOrigin != before else { return false }
        savedSmartMagnifyCamera = nil
        repositionInlineEditorIfNeeded()
        redraw()
        return true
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
        redraw()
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

    fileprivate func canvasToView(_ point: CanvasPoint) -> CGPoint {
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
        CGRect(LayoutEngine.nodeRect(for: node))
    }

    private func viewRectToWorld(_ rect: CGRect) -> CanvasRect {
        CanvasRect(
            left: Double((rect.minX - canvasOrigin.x) / zoomScale),
            top: Double((rect.minY - canvasOrigin.y) / zoomScale),
            right: Double((rect.maxX - canvasOrigin.x) / zoomScale),
            bottom: Double((rect.maxY - canvasOrigin.y) / zoomScale)
        )
    }

    func worldRectToViewRect(_ rect: CGRect) -> CGRect {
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
        if !hasInitializedOrigin && bounds.width > 0 && bounds.height > 0 {
            canvasOrigin = CGPoint(x: bounds.midX, y: bounds.midY)
            hasInitializedOrigin = true
        }
        draw(restingNodesView == nil ? .everything : .base, dirtyRect: dirtyRect, offset: .zero, in: ctx)
    }

    /// Draws one part of the map. `offset` is where the view that asks for it lies in this view.
    func draw(_ part: CanvasPart, dirtyRect: CGRect, offset: CGPoint, in ctx: CGContext) {
        var painter = CanvasPainter(
            ctx: ctx,
            scene: scene,
            document: document,
            theme: CanvasTheme.theme(for: effectiveAppearance),
            caches: caches,
            zoom: zoomScale,
            isExport: isExportMode,
            isHighContrast: GlassEnvironment.shared.isHighContrast
        )
        painter.selectedNodeId = selectedNodeId
        painter.editingNodeId = editingNodeId
        painter.dropTargetNodeId = dropTargetNodeId
        painter.invalidDropTargetNodeId = (draggingLinkInvalidMessage != nil) ? draggingLinkHoverNodeId : nil
        painter.selectedLinkId = selectedLinkId
        painter.hoveredLinkId = hoveredLinkId
        painter.editingLinkId = editingLinkId
        painter.hiddenLinkId = draggingLinkEnd?.linkId
        painter.liveCrossLinkRoutes = isDraggingNode ? computeLiveCrossLinkRoutesForDrag() : nil
        painter.drag = currentDrag
        painter.imageProvider = assetImageProvider
        painter.isStrip = isDrawnInStrips

        if part == .everything || part == .base {
            ctx.setFillColor(painter.theme.canvas.cg)
            ctx.fill(dirtyRect)
            // The dot grid is omitted in export/print (S6-11)
            if !isExportMode { painter.drawDotGrid(in: dirtyRect.intersection(bounds), origin: canvasOrigin) }
        }

        // Uniform 1.0x world-coordinate transform, so that text, badges, thumbnails and chips scale
        // proportionally at every zoom level (25%..300%) and never overflow their node box
        ctx.saveGState()
        ctx.translateBy(x: canvasOrigin.x - offset.x, y: canvasOrigin.y - offset.y)
        ctx.scaleBy(x: zoomScale, y: zoomScale)
        let area = viewRectToWorld(dirtyRect.offsetBy(dx: offset.x, dy: offset.y))

        if part == .everything || part == .base || (part == .lines && isDraggingNode) {
            painter.drawBranches(part, in: area)
        }
        // During a drag all links lie above all branches, so they move to the view with the moving lines
        if part == .everything || (part == .lines && isDraggingNode) || (part == .base && !isDraggingNode) {
            painter.drawCrossLinks(in: area)
        }
        if part == .everything || part == .lines {
            if let preview = currentLinkPreview() {
                painter.drawLinkPreview(preview.preview, isInvalid: preview.isInvalid)
            }
            painter.drawInsertLine()
        }
        if part == .everything || part == .restingNodes || part == .movingNodes {
            painter.drawNodes(part, in: area)
            if part == .everything || part == .restingNodes {
                painter.drawSelectedCrossLinkHandles(in: area)
            }
        }
        ctx.restoreGState()
    }

    #if DEBUG
    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue { CanvasSelfCheck.onInvalidate?(self, bounds) }
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        CanvasSelfCheck.onInvalidate?(self, invalidRect)
    }
    #endif

    private func computeLiveCrossLinkRoutesForDrag() -> [CrossLinkRoute] {
        guard !document.crossLinks.isEmpty else { return [] }
        var nodeRects: [String: CanvasRect] = [:]
        nodeRects.reserveCapacity(scene.items.count)
        let moving = dragState?.isMoving
        for index in scene.items.indices {
            let item = scene.items[index]
            var r = item.rect
            if let moving = moving, moving[index] {
                r = CanvasRect(
                    left: r.left + Double(dragDeltaWorld.x),
                    top: r.top + Double(dragDeltaWorld.y),
                    right: r.right + Double(dragDeltaWorld.x),
                    bottom: r.bottom + Double(dragDeltaWorld.y)
                )
            }
            nodeRects[item.node.id] = r
        }
        if dragLinkPreferredSides.isEmpty {
            for route in scene.crossLinkRoutes {
                dragLinkPreferredSides[route.id] = CrossLinkPreferredSides(fromSide: route.fromSide, toSide: route.toSide)
            }
        }
        let routes = CrossLinkGeometry.computeRoutes(
            links: document.crossLinks,
            nodeRects: nodeRects,
            preferredSides: dragLinkPreferredSides
        )
        var nextPref: [String: CrossLinkPreferredSides] = [:]
        nextPref.reserveCapacity(routes.count)
        for route in routes {
            nextPref[route.id] = CrossLinkPreferredSides(fromSide: route.fromSide, toSide: route.toSide)
        }
        dragLinkPreferredSides = nextPref
        return routes
    }

    private func currentLinkPreview() -> (preview: CrossLinkPreview, isInvalid: Bool)? {
        if let dragEnd = draggingLinkEnd, let fixedItem = scene.item(dragEnd.fixedNodeId) {
            let pointer = viewToCanvas(currentPointerInView)
            let targetRect = draggingLinkHoverNodeId.flatMap { scene.item($0)?.rect }
            let preview = CrossLinkGeometry.computePreview(
                fixedRect: fixedItem.rect,
                cursorPoint: pointer,
                targetRect: targetRect,
                draggingEnd: dragEnd.end
            )
            return (preview, draggingLinkInvalidMessage != nil)
        }
        if let fromId = linkingFromNodeId, let fromItem = scene.item(fromId) {
            let pointer = viewToCanvas(currentPointerInView)
            let hovered = hitNode(at: currentPointerInView)
            let targetRect = (hovered != nil && hovered != fromId) ? hovered.flatMap { scene.item($0)?.rect } : nil
            let preview = CrossLinkGeometry.computePreview(
                fixedRect: fromItem.rect,
                cursorPoint: pointer,
                targetRect: targetRect,
                draggingEnd: .to
            )
            return (preview, false)
        }
        return nil
    }

    // MARK: - Views on Top During Drags and While Linking

    // From bottom to top: this view with everything that rests except the nodes, moving lines, resting
    // nodes, moving nodes. So the pointer only moves or redraws what follows it, and lines still run
    // behind nodes.
    private var linesView: CanvasPartView?
    private var restingNodesView: CanvasPartView?
    private var movingNodesView: CanvasPartView?
    /// Where the moving lines were drawn last, in view coordinates.
    private var linesArea: CGRect = .null

    /// Adds, places or removes these views to match the current state and redraws them.
    private func updateInteractionViews() {
        let isNeeded = isDraggingNode || linkingFromNodeId != nil || draggingLinkEnd != nil
        if restingNodesView != nil, !isNeeded || isDraggingNode != (movingNodesView != nil) {
            for view in [linesView, restingNodesView, movingNodesView] { view?.removeFromSuperview() }
            linesView = nil
            restingNodesView = nil
            movingNodesView = nil
            linesArea = .null
            needsDisplay = true
        }
        guard isNeeded else { return }

        func makeView(_ part: CanvasPart) -> CanvasPartView {
            let view = CanvasPartView(frame: bounds)
            view.drawContent = { [weak self, weak view] dirtyRect, ctx in
                guard let self = self, let view = view else { return }
                self.draw(part, dirtyRect: dirtyRect, offset: view.frame.origin, in: ctx)
            }
            // Below the text editor
            addSubview(view, positioned: .below, relativeTo: subviews.first)
            return view
        }
        if restingNodesView == nil {
            if isDraggingNode { movingNodesView = makeView(.movingNodes) }
            restingNodesView = makeView(.restingNodes)
            linesView = makeView(.lines)
            needsDisplay = true
        }
        for view in [linesView, restingNodesView] {
            view?.frame = bounds
            view?.needsDisplay = true
        }
        linesArea = linesFollowingPointer()
        placeMovingNodes()
        movingNodesView?.needsDisplay = true
    }

    /// Moves the image of the dragged nodes to the pointer. Only a branch that is much larger than the
    /// window is redrawn instead, because its image would take too much memory.
    private func placeMovingNodes() {
        guard let view = movingNodesView, let drag = dragState else { return }
        let area = worldRectToViewRect(drag.bounds.offsetBy(dx: dragDeltaWorld.x, dy: dragDeltaWorld.y))
            .insetBy(dx: -96 * zoomScale - 2, dy: -24 * zoomScale - 2)
        guard area.width <= max(bounds.width * 2, 1000), area.height <= max(bounds.height * 2, 1000) else {
            if view.frame != bounds { view.frame = bounds }
            view.needsDisplay = true
            return
        }
        // On whole pixels, so that text stays sharp
        let scale = window?.backingScaleFactor ?? 2
        let origin = CGPoint(x: (area.minX * scale).rounded() / scale, y: (area.minY * scale).rounded() / scale)
        let size = CGSize(width: ceil(area.width), height: ceil(area.height))
        if abs(view.frame.width - size.width) > 1 || abs(view.frame.height - size.height) > 1 {
            view.frame = CGRect(origin: origin, size: size)
            view.needsDisplay = true
        } else {
            view.setFrameOrigin(origin)
        }
    }

    /// The area in which lines depend on the pointer, in view coordinates.
    private func linesFollowingPointer() -> CGRect {
        if let drag = dragState {
            // The curve of a link depends on the root and reaches far beyond its nodes
            guard document.crossLinks.isEmpty else { return bounds }
            var area = drag.bounds.offsetBy(dx: dragDeltaWorld.x, dy: dragDeltaWorld.y).union(drag.restingEnds)
            if let line = dropInsertLine { area = area.union(line) }
            return worldRectToViewRect(area).insetBy(dx: -6 * zoomScale - 4, dy: -6 * zoomScale - 4)
        }
        guard let preview = currentLinkPreview() else { return .null }
        return worldRectToViewRect(CGRect(preview.preview.bounds)).insetBy(dx: -8, dy: -8)
    }

    /// After the pointer moved: redraws the lines that follow it, at the old and the new place.
    private func redrawLinesFollowingPointer() {
        let area = linesFollowingPointer()
        let dirty = area.union(linesArea).intersection(bounds)
        if !dirty.isNull { linesView?.setNeedsDisplay(dirty.integral) }
        linesArea = area
    }

    // MARK: - Hit Testing

    // Nothing here depends on what was drawn. Where nodes overlap, the uppermost one gets the click, also
    // instead of a checkbox or badge it covers.

    private func hitNode(at point: CGPoint) -> String? {
        scene.topItem(at: viewToCanvas(point)).map { scene.items[$0].node.id }
    }

    /// The uppermost node for which `isHit` is true and that no other node covers at this point.
    private func topNode(near point: CGPoint, tolerance: CGFloat, where isHit: (CanvasScene.Item, NodeGeometry) -> Bool) -> CanvasScene.Item? {
        let world = viewToCanvas(point)
        let covering = scene.topItem(at: world) ?? 0
        let area = CanvasRect(left: world.x, top: world.y, right: world.x, bottom: world.y)
            .expanded(by: Double(tolerance / zoomScale))
        for index in scene.items(in: area).reversed() where index >= covering {
            let item = scene.items[index]
            if isHit(item, NodeGeometry(node: item.node, depth: item.depth, rect: CGRect(item.rect))) { return item }
        }
        return nil
    }

    private func hitCheckbox(at point: CGPoint) -> String? {
        topNode(near: point, tolerance: 5) { _, geometry in
            guard let box = geometry.checkbox else { return false }
            return self.worldRectToViewRect(box).insetBy(dx: -5, dy: -5).contains(point)
        }?.node.id
    }

    private func hitCollapseBadge(at point: CGPoint) -> String? {
        let world = viewToCanvas(point)
        let covering = scene.topItem(at: world) ?? 0
        let theme = CanvasTheme.theme(for: effectiveAppearance)
        for index in scene.collapsed.reversed() where index >= covering {
            let item = scene.items[index]
            // Most badges are far away, their text need not be measured
            guard abs(world.x - item.rect.midX) < item.rect.width / 2 + 200, abs(world.y - item.rect.midY) < 60 else { continue }
            let width = caches.badgeLabel(for: item, theme: theme).size.width
            let badge = NodeGeometry.collapseBadge(for: item, in: CGRect(item.rect), labelWidth: width)
            if worldRectToViewRect(badge).insetBy(dx: -6, dy: -6).contains(point) { return item.node.id }
        }
        return nil
    }

    private func hitAttachment(at point: CGPoint) -> (nodeId: String, attachment: NodeAttachment)? {
        guard zoomScale >= DesignMetrics.detailMinZoom else { return nil }
        let item = topNode(near: point, tolerance: 0) { _, geometry in
            geometry.thumbnail.map { self.worldRectToViewRect($0).contains(point) } ?? false
        }
        return item.flatMap { item in item.node.attachments.first.map { (item.node.id, $0) } }
    }

    private func hitPaperlessLink(at point: CGPoint) -> PaperlessLink? {
        guard zoomScale >= DesignMetrics.detailMinZoom else { return nil }
        var found: PaperlessLink?
        _ = topNode(near: point, tolerance: 0) { item, geometry in
            for (link, chip) in zip(item.node.paperlessLinks, geometry.paperlessChips)
            where self.worldRectToViewRect(chip).contains(point) {
                found = link
                return true
            }
            return false
        }
        return found
    }

    private func hitSelectedLinkHandle(at point: CGPoint) -> CrossLinkEnd? {
        guard let selId = selectedLinkId,
              let route = scene.crossLinkRoute(selId) else { return nil }
        let worldRadius = Double(max(10.0, 10.0 / max(0.25, zoomScale)))
        return CrossLinkGeometry.hitTestHandle(point: viewToCanvas(point), route: route, worldRadius: worldRadius)
    }

    private func hitCrossLink(at point: CGPoint) -> String? {
        guard !document.crossLinks.isEmpty else { return nil }
        let worldTolerance = CrossLinkGeometry.hitTolerancePt / Double(max(0.1, zoomScale))
        return scene.hitCrossLink(at: viewToCanvas(point), worldTolerance: worldTolerance)
    }

    // MARK: - Benchmark Helpers (used only by `--run-benchmarks`)

    func benchmarkPan(dx: CGFloat, dy: CGFloat) {
        cancelCameraAnimation()
        canvasOrigin.x += dx
        canvasOrigin.y += dy
        clampCanvasOrigin()
        repositionInlineEditorIfNeeded()
        redraw()
    }

    func benchmarkHitTest(at point: CGPoint) -> String? {
        if let id = hitCollapseBadge(at: point) { return id }
        if let id = hitCheckbox(at: point) { return id }
        return hitNode(at: point)
    }

    // MARK: - Mouse & Trackpad Events

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        currentPointerInView = point
        if linkingFromNodeId != nil {
            redrawLinesFollowingPointer()
            return
        }
        guard !isDraggingNode, !isPanning, draggingLinkEnd == nil, !isSpaceHeld else { return }

        if hitSelectedLinkHandle(at: point) != nil {
            if hoveredLinkId != nil {
                let prev = hoveredLinkId
                hoveredLinkId = nil
                redrawCrossLink(prev)
            }
            NSCursor.openHand.set()
            return
        }

        // Nodes always have priority over cross-links
        if hitNode(at: point) != nil {
            if hoveredLinkId != nil {
                let prev = hoveredLinkId
                hoveredLinkId = nil
                redrawCrossLink(prev)
            }
            NSCursor.arrow.set()
            return
        }

        let nextHover = hitCrossLink(at: point)
        if nextHover != hoveredLinkId {
            let prev = hoveredLinkId
            hoveredLinkId = nextHover
            redrawCrossLink(prev)
            redrawCrossLink(nextHover)
        }
        if nextHover != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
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
        if editingLinkId != nil {
            finishInlineLinkEditing(commit: true)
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
                redraw()
            } else {
                cancelCrossLinkMode()
            }
            return
        }

        // 0. Endpoint handle drag on the currently selected cross-link
        if let selLinkId = selectedLinkId,
           let link = document.crossLinks.first(where: { $0.id == selLinkId }),
           let end = hitSelectedLinkHandle(at: point) {
            let fixedNodeId = (end == .from) ? link.toId : link.fromId
            draggingLinkEnd = (linkId: link.id, end: end, fixedNodeId: fixedNodeId)
            draggingLinkHoverNodeId = nil
            draggingLinkInvalidMessage = nil
            hoveredLinkId = nil
            NSCursor.closedHand.set()
            syncCrossLinkOverlays()
            redraw()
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
        if let hit = hitAttachment(at: point) {
            delegate?.canvasDidSelectNode(hit.nodeId)
            delegate?.canvasDidClickAttachment(nodeId: hit.nodeId, attachment: hit.attachment)
            return
        }

        // 2c. Paperless document chip click -> Open in browser
        if let link = hitPaperlessLink(at: point) {
            delegate?.canvasDidClickPaperlessLink(link)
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
                dragGrabOffsetWorld = CGPoint(
                    x: CGFloat(worldStart.x - node.position.x),
                    y: CGFloat(worldStart.y - node.position.y)
                )
            }
            return
        }

        // 3b. Cross-link click / double-click (nodes always checked first above!)
        if let linkId = hitCrossLink(at: point) {
            delegate?.canvasDidSelectCrossLink(linkId)
            if event.clickCount == 2 {
                beginInlineLinkEditing(linkId: linkId)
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

        if let dragEnd = draggingLinkEnd {
            let prevTarget = draggingLinkHoverNodeId
            let hovered = hitNode(at: point)
            var invalidMsg: String? = nil
            var validTarget: String? = nil
            if let hovered = hovered {
                let check = MindmapOperations.validateCrossLinkReconnect(
                    in: document,
                    linkId: dragEnd.linkId,
                    end: dragEnd.end,
                    targetNodeId: hovered
                )
                if check.ok {
                    validTarget = check.unchanged ? nil : hovered
                } else {
                    invalidMsg = check.message
                }
            }
            draggingLinkHoverNodeId = hovered
            draggingLinkInvalidMessage = invalidMsg
            dropTargetNodeId = validTarget
            redrawLinesFollowingPointer()
            if prevTarget != hovered {
                redrawRestingNode(prevTarget)
                redrawRestingNode(hovered)
            }
            updateLinkInvalidHint(at: point, message: invalidMsg)
            return
        }

        if isPanning {
            if hypot(point.x - panStartPoint.x, point.y - panStartPoint.y) > 3 {
                panMoved = true
            }
            let delta = CGPoint(x: point.x - panLastPoint.x, y: point.y - panLastPoint.y)
            panLastPoint = point
            // The end of a new link follows the pointer even where the map stops.
            if !moveCanvas(by: delta), linkingFromNodeId != nil { redrawLinesFollowingPointer() }
            return
        }

        if let candidate = dragCandidateNodeId {
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            if !isDraggingNode && moved > 5 {
                isDraggingNode = true
                draggingNodeId = candidate
            }
            if isDraggingNode, let draggedId = draggingNodeId, let dragged = document.nodes[draggedId] {
                let cursorWorld = viewToCanvas(point)
                let movesSubtree = !event.modifierFlags.contains(.option)
                let isFirst = dragState == nil || movesSubtree != dragMoveSubtree
                dragMoveSubtree = movesSubtree
                dragDeltaWorld = CGPoint(
                    x: CGFloat(cursorWorld.x) - dragGrabOffsetWorld.x - CGFloat(dragged.position.x),
                    y: CGFloat(cursorWorld.y) - dragGrabOffsetWorld.y - CGFloat(dragged.position.y)
                )
                if isFirst { dragState = makeDragState(for: draggedId, movesSubtree: movesSubtree) }

                let previousTarget = dropTargetNodeId
                let wasReparenting = isReparentingDrag
                updateDropTarget(for: dragged, at: cursorWorld)

                if isFirst {
                    redraw()
                } else {
                    placeMovingNodes()
                    redrawLinesFollowingPointer()
                    if previousTarget != dropTargetNodeId {
                        redrawRestingNode(previousTarget)
                        redrawRestingNode(dropTargetNodeId)
                    }
                    if wasReparenting != isReparentingDrag { movingNodesView?.needsDisplay = true }
                }
            }
        }
    }

    private var isReparentingDrag: Bool { isDraggingNode && (dropTargetNodeId != nil || dropInsertLine != nil) }

    /// Highlight of a drop target. Only the view with the resting nodes shows it during a drag.
    private func redrawRestingNode(_ nodeId: String?) {
        guard let item = nodeId.flatMap({ scene.item($0) }) else { return }
        let area = worldRectToViewRect(CGRect(item.rect).insetBy(dx: -14, dy: -14)).insetBy(dx: -2, dy: -2).integral
        restingNodesView?.setNeedsDisplay(area)
    }

    private func makeDragState(
        for nodeId: String, movesSubtree: Bool
    ) -> (isMoving: [Bool], subtree: Set<String>, bounds: CGRect, restingEnds: CGRect)? {
        guard let dragged = scene.index(of: nodeId) else { return nil }
        let subtree = MindmapOperations.descendantIds(in: document, of: nodeId).union([nodeId])
        var isMoving = [Bool](repeating: false, count: scene.items.count)
        if movesSubtree {
            for id in subtree {
                if let index = scene.index(of: id) { isMoving[index] = true }
            }
        } else {
            isMoving[dragged] = true
        }
        var bounds = CGRect.null
        var restingEnds = CGRect.null
        for index in scene.items.indices {
            let rect = CGRect(scene.items[index].rect)
            if isMoving[index] { bounds = bounds.union(rect) }
            let parent = scene.items[index].parent
            guard parent >= 0, isMoving[index] != isMoving[parent] else { continue }
            restingEnds = restingEnds.union(isMoving[index] ? CGRect(scene.items[parent].rect) : rect)
        }
        return (isMoving, subtree, bounds, restingEnds)
    }

    private var currentDrag: CanvasDrag? {
        guard isDraggingNode, let state = dragState, let dragged = draggingNodeId.flatMap({ scene.index(of: $0) }) else { return nil }
        return CanvasDrag(
            isMoving: state.isMoving,
            draggedIndex: dragged,
            delta: dragDeltaWorld,
            isReparenting: isReparentingDrag,
            insertLine: dropInsertLine
        )
    }

    /// Finds out what happens if the button is released here: into another node, between two siblings or
    /// neither, which leaves the node at this place.
    private func updateDropTarget(for dragged: MindmapNode, at cursor: CanvasPoint) {
        dropTargetNodeId = nil
        dropTargetSide = nil
        dropInsertParentId = nil
        dropInsertIndex = nil
        dropInsertLine = nil
        guard dragged.id != document.rootId, let subtree = dragState?.subtree else { return }

        let nearby = CanvasRect(left: cursor.x, top: cursor.y, right: cursor.x, bottom: cursor.y).expanded(by: 4)
        for index in scene.items(in: nearby).reversed() {
            let candidate = scene.items[index]
            let id = candidate.node.id
            if subtree.contains(id) || (id == dragged.parentId && dragged.manualPosition != true) { continue }
            dropTargetNodeId = id
            if id == document.rootId { dropTargetSide = (cursor.x < candidate.node.position.x) ? .left : .right }
            return
        }

        // Narrow sibling reorder gap only between/outside other same-side siblings when order changes
        guard let parentId = dragged.parentId, let parent = document.nodes[parentId], parent.childIds.count > 1 else { return }
        let oldIdx = parent.childIds.firstIndex(of: dragged.id) ?? -1
        var bestDist = Double.greatestFiniteMagnitude
        for (sibRawIdx, sibId) in parent.childIds.enumerated() where sibId != dragged.id {
            guard let sib = document.nodes[sibId] else { continue }
            if parentId == document.rootId && document.layout.direction == .balanced && sib.side != dragged.side { continue }
            if abs(cursor.x - sib.position.x) > sib.size.width * 0.65 { continue }
            let candidates = [
                (rawIdx: sibRawIdx, edgeY: sib.position.y - sib.size.height / 2.0 - 9.0),
                (rawIdx: sibRawIdx + 1, edgeY: sib.position.y + sib.size.height / 2.0 + 9.0)
            ]
            for c in candidates {
                let adjusted = (oldIdx != -1 && c.rawIdx > oldIdx) ? (c.rawIdx - 1) : c.rawIdx
                if adjusted == oldIdx { continue }
                let dist = abs(cursor.y - c.edgeY)
                if dist < 10.0 && dist < bestDist {
                    bestDist = dist
                    dropInsertParentId = parentId
                    dropInsertIndex = adjusted
                    let width = CGFloat(sib.size.width) + 10.0
                    dropInsertLine = CGRect(x: CGFloat(sib.position.x) - width / 2, y: CGFloat(c.edgeY) - 1.5, width: width, height: 3.0)
                }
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
        dragState = nil
        dragLinkPreferredSides.removeAll()
        dropTargetNodeId = nil
        dropTargetSide = nil
        dropInsertParentId = nil
        dropInsertIndex = nil
        dropInsertLine = nil
        if restingNodesView != nil { redraw() }
    }

    private func resetLinkDragState() {
        let wasDragging = draggingLinkEnd != nil
        draggingLinkEnd = nil
        draggingLinkHoverNodeId = nil
        draggingLinkInvalidMessage = nil
        dropTargetNodeId = nil
        updateLinkInvalidHint(at: .zero, message: nil)
        if wasDragging {
            NSCursor.arrow.set()
            syncCrossLinkOverlays()
            redraw()
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let dragEnd = draggingLinkEnd {
            let targetId = draggingLinkHoverNodeId
            resetLinkDragState()
            if let targetId = targetId {
                delegate?.canvasDidReconnectCrossLink(dragEnd.linkId, end: dragEnd.end, toNodeId: targetId)
            }
            return
        }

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
            if clickedEmptySpace {
                delegate?.canvasDidSelectNode(nil)
                delegate?.canvasDidSelectCrossLink(nil)
            }
        }
        if isSpaceHeld { NSCursor.openHand.set() }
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
            moveCanvas(by: CGPoint(x: event.scrollingDeltaX * multiplier, y: event.scrollingDeltaY * multiplier))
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
        for descId in MindmapOperations.descendantIds(in: document, of: hitId) {
            if let item = scene.item(descId) { box = box.union(item.rect) }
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
            if let linkId = hitCrossLink(at: point) {
                delegate?.canvasDidSelectCrossLink(linkId)
                return makeCrossLinkContextMenu(for: linkId)
            }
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
        // Asks only for the types: reading a large image just to open the menu takes noticeable time
        return pb.availableType(from: [custom, .png, .tiff]) != nil
            || !ImageImport.imageFileURLs(from: pb).isEmpty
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

    fileprivate func makeCrossLinkContextMenu(for linkId: String) -> NSMenu {
        let menu = NSMenu(title: "Querverbindung")
        menu.autoenablesItems = false
        let editItem = NSMenuItem(title: "Beschriften", action: #selector(ctxEditCrossLink(_:)), keyEquivalent: "\r")
        editItem.keyEquivalentModifierMask = []
        editItem.target = self
        editItem.representedObject = linkId
        menu.addItem(editItem)
        menu.addItem(.separator())
        let deleteItem = NSMenuItem(title: "Löschen", action: #selector(ctxDeleteCrossLink(_:)), keyEquivalent: "\u{08}")
        deleteItem.keyEquivalentModifierMask = []
        deleteItem.target = self
        deleteItem.representedObject = linkId
        menu.addItem(deleteItem)
        return menu
    }

    @objc private func ctxEditCrossLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { beginInlineLinkEditing(linkId: id) }
    }

    @objc private func ctxDeleteCrossLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { delegate?.canvasDidDeleteCrossLink(id) }
    }

    // MARK: - Keyboard Shortcuts (DESIGN.md §6.4 & S5-08)

    override func keyDown(with event: NSEvent) {
        guard !isHidden else { return }
        if isAwaitingMapSwitch {
            _ = onPendingKey?(event)
            return
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if event.keyCode == 53 { // Escape
            if draggingLinkEnd != nil {
                resetLinkDragState()
            } else if isDraggingNode {
                resetDragState()
            } else if linkingFromNodeId != nil {
                cancelCrossLinkMode()
            } else if selectedLinkId != nil {
                delegate?.canvasDidSelectCrossLink(nil)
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

        // Cross-link selection shortcuts: Backspace/Delete deletes, Enter/F2 edits label inline
        if let linkId = selectedLinkId, selectedNodeId == nil,
           document.crossLinks.contains(where: { $0.id == linkId }) {
            if event.keyCode == 51 || event.keyCode == 117 {
                delegate?.canvasDidDeleteCrossLink(linkId)
                return
            }
            if (event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 120) && flags.isEmpty {
                beginInlineLinkEditing(linkId: linkId)
                return
            }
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
        let raw = (event.characters?.isEmpty == false) ? event.characters : event.charactersIgnoringModifiers
        guard let chars = raw, !chars.isEmpty else { return false }
        for scalar in chars.unicodeScalars {
            // Exclude control chars, DEL, and macOS function key private-use range U+F700...U+F8FF
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        }
        return true
    }

    // MARK: - Inline Node Text Editor (S5-08)

    func beginInlineEditing(nodeId: String, replaceWithEvent initialEvent: NSEvent? = nil, initialText: String? = nil) {
        guard let node = document.nodes[nodeId] else { return }
        finishInlineEditing(commit: true)

        editingNodeId = nodeId
        editingOriginalText = node.text
        let depth = nodeDepth(nodeId)
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let buffered = (initialEvent == nil && initialText?.isEmpty == false) ? initialText : nil
        let startText = initialEvent != nil ? "" : (buffered ?? node.text)

        let editorFrame = computeEditorFrame(for: node, text: startText)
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
        tv.font = editorFont(forDepth: depth)
        tv.textColor = (depth == 0 ? palette.nodeRootText : palette.nodeText).nsColor
        tv.insertionPointColor = palette.nodeSelectedRing.nsColor
        tv.placeholderText = "Neuer Knoten"
        tv.placeholderColor = (depth == 0 ? palette.nodeRootText.withAlpha(0.5) : palette.textTertiary).nsColor
        tv.drawsBackground = false
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.string = startText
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
        } else if let buffered = buffered {
            tv.setSelectedRange(NSRange(location: (buffered as NSString).length, length: 0))
            repositionInlineEditorIfNeeded()
        } else {
            tv.selectAll(nil)
        }
        redrawNode(nodeId)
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
        delegate?.canvasDidEndOpenNodeText()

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
        redrawNode(nodeId)
    }

    private func editorFont(forDepth depth: Int) -> NSFont {
        let size = max(12, (depth == 0 ? 21 : (depth == 1 ? 17 : 16)) * zoomScale)
        return NSFont.systemFont(ofSize: size, weight: depth <= 1 ? .semibold : .regular)
    }

    private func nodeDepth(_ nodeId: String) -> Int {
        scene.item(nodeId)?.depth ?? MindmapOperations.nodeDepth(in: document, nodeId: nodeId)
    }

    /// Computes growing editor frame keeping the parent-facing edge anchored (S5-08).
    private func computeEditorFrame(for node: MindmapNode, text: String) -> CGRect {
        let baseRect = viewRect(for: node)
        let depth = nodeDepth(node.id)
        let progress = scene.item(node.id)?.progress ?? MindmapOperations.taskProgress(in: document, for: node.id)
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
        syncCrossLinkOverlays()
        guard let nodeId = editingNodeId,
              let node = document.nodes[nodeId],
              let container = editorContainer,
              let tv = editorTextView else {
            return
        }
        // A new font or size lays out the whole text again, so only set what is different
        let font = editorFont(forDepth: nodeDepth(nodeId))
        if tv.font != font { tv.font = font }
        let frame = computeEditorFrame(for: node, text: tv.string)
        let old = container.frame
        if abs(old.width - frame.width) > 0.5 || abs(old.height - frame.height) > 0.5 {
            container.frame = frame
        } else if old.origin != frame.origin {
            container.setFrameOrigin(frame.origin)
        }
    }

    /// Only for the open editor. Undo in the text never touches the map.
    func undoManager(for view: NSTextView) -> UndoManager? {
        return editorUndoManager
    }

    func textDidChange(_ notification: Notification) {
        repositionInlineEditorIfNeeded()
        editorTextView?.needsDisplay = true
        if let nodeId = editingNodeId, let text = editorTextView?.string {
            delegate?.canvasDidChangeOpenNodeText(nodeId, text: text)
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        finishInlineEditing(commit: true)
    }

    // MARK: - Inline Cross-Link Label Editor, Floating Bar & Invalid Target Hint

    func beginInlineLinkEditing(linkId: String) {
        guard let link = document.crossLinks.first(where: { $0.id == linkId }),
              let route = scene.crossLinkRoute(linkId) else { return }
        finishInlineEditing(commit: true)
        finishInlineLinkEditing(commit: true)

        editingLinkId = linkId
        editingLinkOriginalLabel = link.label
        syncCrossLinkOverlays()

        let field = CrossLinkInlineEditorField(frame: .zero)
        field.stringValue = link.label
        field.placeholderString = "Beschriftung…"
        field.setAccessibilityLabel("Beschriftung der Querverbindung")
        field.applyAppearance(effectiveAppearance)
        field.onCommit = { [weak self] in self?.finishInlineLinkEditing(commit: true) }
        field.onEscape = { [weak self] in self?.finishInlineLinkEditing(commit: true) }
        addSubview(field)
        linkEditorField = field
        positionLinkEditorField(at: route.labelPoint)

        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        redrawCrossLink(linkId)
    }

    func finishInlineLinkEditing(commit: Bool) {
        guard let linkId = editingLinkId, let field = linkEditorField else { return }
        let typed = field.stringValue
        let original = editingLinkOriginalLabel
        editingLinkId = nil
        linkEditorField = nil
        field.onCommit = nil
        field.onEscape = nil
        field.removeFromSuperview()

        if commit {
            let next = MindmapOperations.crossLinkLabel(typed: typed, before: original)
            if next != original {
                delegate?.canvasDidUpdateCrossLinkLabel(linkId, label: next)
            }
        }
        window?.makeFirstResponder(self)
        syncCrossLinkOverlays()
        redrawCrossLink(linkId)
    }

    private func positionLinkEditorField(at worldPoint: CanvasPoint) {
        guard let field = linkEditorField else { return }
        let pt = canvasToView(worldPoint)
        let w: CGFloat = 190
        let h: CGFloat = 28
        let minX = overlaySafeInsets.left
        let maxX = max(minX, bounds.width - w - overlaySafeInsets.right)
        let minY = overlaySafeInsets.top
        let maxY = max(minY, bounds.height - h - overlaySafeInsets.bottom)
        let x = max(minX, min(maxX, pt.x - w / 2))
        let y = max(minY, min(maxY, pt.y - h / 2))
        field.frame = NSRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }

    private func syncCrossLinkOverlays() {
        if let editId = editingLinkId, let route = scene.crossLinkRoute(editId) {
            positionLinkEditorField(at: route.labelPoint)
        }

        let shouldShowBar = !isExportMode
            && selectedLinkId != nil
            && editingLinkId == nil
            && draggingLinkEnd == nil
            && !isDraggingNode
            && linkingFromNodeId == nil

        guard shouldShowBar,
              let selId = selectedLinkId,
              let route = scene.crossLinkRoute(selId) else {
            linkBarView?.isHidden = true
            return
        }

        let bar: CrossLinkActionBarView
        if let existing = linkBarView {
            bar = existing
        } else {
            let created = CrossLinkActionBarView(frame: .zero)
            created.onEditLabel = { [weak self] in
                if let id = self?.selectedLinkId { self?.beginInlineLinkEditing(linkId: id) }
            }
            created.onDelete = { [weak self] in
                if let id = self?.selectedLinkId { self?.delegate?.canvasDidDeleteCrossLink(id) }
            }
            addSubview(created)
            linkBarView = created
            bar = created
        }

        bar.sizeToFitBar()
        let pt = canvasToView(route.labelPoint)
        let startPt = canvasToView(route.curve.start)
        let endPt = canvasToView(route.curve.end)
        let barW = bar.frame.width
        let barH = bar.frame.height
        let barHalfW = barW / 2
        let barHalfH = barH / 2
        let labelHalfW: CGFloat = route.labelRect.map { CGFloat($0.width) * zoomScale / 2 } ?? 12
        let labelHalfH: CGFloat = route.labelRect != nil ? 14 : 6
        let handlePad: CGFloat = 16

        let candidates: [CGPoint] = [
            CGPoint(x: pt.x, y: pt.y - labelHalfH - barHalfH - 10),
            CGPoint(x: pt.x, y: pt.y + labelHalfH + barHalfH + 10),
            CGPoint(x: pt.x + labelHalfW + barHalfW + 12, y: pt.y),
            CGPoint(x: pt.x - labelHalfW - barHalfW - 12, y: pt.y)
        ]

        func clampOrigin(center: CGPoint) -> CGPoint {
            let minX = overlaySafeInsets.left
            let maxX = max(minX, bounds.width - barW - overlaySafeInsets.right)
            let minY = overlaySafeInsets.top
            let maxY = max(minY, bounds.height - barH - overlaySafeInsets.bottom)
            let x = max(minX, min(maxX, center.x - barHalfW))
            let y = max(minY, min(maxY, center.y - barHalfH))
            return CGPoint(x: x, y: y)
        }

        var bestOrigin = clampOrigin(center: candidates[0])
        var bestScore = CGFloat.greatestFiniteMagnitude
        for (i, cand) in candidates.enumerated() {
            let origin = clampOrigin(center: cand)
            let cx = origin.x + barHalfW
            let cy = origin.y + barHalfH
            var score = CGFloat(i)
            if abs(startPt.x - cx) <= barHalfW + handlePad && abs(startPt.y - cy) <= barHalfH + handlePad {
                score += 100
            }
            if abs(endPt.x - cx) <= barHalfW + handlePad && abs(endPt.y - cy) <= barHalfH + handlePad {
                score += 100
            }
            if abs(pt.x - cx) <= barHalfW + labelHalfW + 4 && abs(pt.y - cy) <= barHalfH + labelHalfH + 4 {
                score += 80
            }
            score += hypot(cx - cand.x, cy - cand.y) * 0.2
            if score < bestScore {
                bestScore = score
                bestOrigin = origin
            }
        }
        bar.setFrameOrigin(NSPoint(x: bestOrigin.x.rounded(), y: bestOrigin.y.rounded()))
        bar.isHidden = false
    }

    private func updateLinkInvalidHint(at point: CGPoint, message: String?) {
        guard let message = message, !message.isEmpty else {
            linkInvalidHintView?.removeFromSuperview()
            linkInvalidHintView = nil
            return
        }
        let pill: CrossLinkHintPillView
        if let existing = linkInvalidHintView {
            pill = existing
        } else {
            let created = CrossLinkHintPillView(frame: .zero)
            addSubview(created)
            linkInvalidHintView = created
            pill = created
        }
        pill.update(text: message, appearance: effectiveAppearance)
        let w = pill.frame.width
        let h = pill.frame.height
        let minX = overlaySafeInsets.left
        let maxX = max(minX, bounds.width - w - overlaySafeInsets.right)
        let minY = overlaySafeInsets.top
        let maxY = max(minY, bounds.height - h - overlaySafeInsets.bottom)
        let x = max(minX, min(maxX, point.x - w / 2))
        let y = max(minY, min(maxY, point.y - h - 18))
        pill.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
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

    // MARK: - Etappe 5: Full-Canvas PNG & PDF Export

    func renderExportPDFData(of document: MindmapDocument, images: [String: NSImage]) -> Data {
        let offscreen = makeExportCanvasView(of: document, images: images)
        let prevAppearance = NSAppearance.current
        NSAppearance.current = offscreen.appearance
        let data = offscreen.dataWithPDF(inside: offscreen.bounds)
        NSAppearance.current = prevAppearance
        return data
    }

    /// Always light, without dot grid, with all collapsed branches expanded (S6-11).
    /// `images` as `AttachmentImages.loadAll` hands them over.
    /// `forStrips`: it is not drawn at once but in strips, and each one only needs what touches it.
    func makeExportCanvasView(
        of document: MindmapDocument, images: [String: NSImage], forStrips: Bool = false
    ) -> MindmapCanvasView {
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
        expanded = MindmapOperations.ensureMinimumNodeSizes(in: expanded)

        let box = LayoutEngine.boundingBoxIncludingCrossLinks(of: expanded)
        let pad: CGFloat = 64
        let width = max(640, ceil(CGFloat(box.width)) + pad * 2)
        let height = max(420, ceil(CGFloat(box.height)) + pad * 2)

        let exportView = MindmapCanvasView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        exportView.appearance = NSAppearance(named: .aqua)
        exportView.isExportMode = true
        exportView.isDrawnInStrips = forStrips
        exportView.assetImageProvider = { images["\($0)/\($1.filename)"] }
        exportView.document = expanded
        exportView.scene = CanvasScene(document: expanded)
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

    private func accessibilityRowsBuiltIfNeeded() -> (all: [CanvasNodeAccessibilityElement], byId: [String: CanvasNodeAccessibilityElement]) {
        if let cached = cachedAccessibilityRows { return cached }
        var all: [CanvasNodeAccessibilityElement] = []
        var byId: [String: CanvasNodeAccessibilityElement] = [:]
        all.reserveCapacity(scene.items.count)
        byId.reserveCapacity(scene.items.count)
        for id in MindmapOperations.visibleOutlineOrder(in: document) {
            guard let item = scene.item(id) else { continue }
            let row = CanvasNodeAccessibilityElement(item: item, canvas: self, isSelected: id == selectedNodeId)
            all.append(row)
            byId[id] = row
        }
        cachedAccessibilityRows = (all, byId)
        return (all, byId)
    }

    private func accessibilityLinksBuiltIfNeeded() -> [CanvasCrossLinkAccessibilityElement] {
        if let cached = cachedAccessibilityLinks { return cached }
        var result: [CanvasCrossLinkAccessibilityElement] = []
        result.reserveCapacity(scene.crossLinkRoutes.count)
        let byId = Dictionary(uniqueKeysWithValues: document.crossLinks.map { ($0.id, $0) })
        for route in scene.crossLinkRoutes {
            guard let link = byId[route.id] else { continue }
            result.append(CanvasCrossLinkAccessibilityElement(
                link: link,
                route: route,
                document: document,
                canvas: self
            ))
        }
        cachedAccessibilityLinks = result
        return result
    }

    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = accessibilityRowsBuiltIfNeeded().all
        children.append(contentsOf: accessibilityLinksBuiltIfNeeded())
        if let bar = linkBarView, !bar.isHidden { children.append(bar) }
        return children
    }

    override func accessibilityRows() -> [Any]? {
        accessibilityRowsBuiltIfNeeded().all
    }

    override func accessibilitySelectedRows() -> [Any]? {
        guard let selId = selectedNodeId, let row = accessibilityRowsBuiltIfNeeded().byId[selId] else { return [] }
        return [row]
    }

    fileprivate func accessibilityFrame(ofNode rect: CGRect) -> NSRect {
        let viewRect = worldRectToViewRect(rect)
        return window?.convertToScreen(convert(viewRect, to: nil)) ?? viewRect
    }
}

/// Shows one part of the map while a node is dragged or a link is created, see `CanvasPart`.
final class CanvasPartView: NSView {
    var drawContent: ((CGRect, CGContext) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.stopImplicitAnimations()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawContent?(dirtyRect, ctx)
    }

    #if DEBUG
    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue { CanvasSelfCheck.onInvalidate?(self, bounds) }
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        CanvasSelfCheck.onInvalidate?(self, invalidRect)
    }
    #endif
}

/// A node for VoiceOver. Its place on the screen is only computed when asked for, so moving the map costs nothing.
private final class CanvasNodeAccessibilityElement: NSAccessibilityElement {
    private let nodeId: String
    private let rect: CGRect
    private weak var canvas: MindmapCanvasView?

    init(item: CanvasScene.Item, canvas: MindmapCanvasView, isSelected: Bool) {
        nodeId = item.node.id
        rect = CGRect(item.rect)
        self.canvas = canvas
        super.init()
        setAccessibilityRole(.row)
        setAccessibilityParent(canvas)
        setAccessibilityLabel(MindmapOperations.accessibleNodeLabel(
            of: item.node, progress: item.progress, hiddenCount: item.hiddenCount
        ))
        setAccessibilityDisclosureLevel(item.depth)
        if !item.node.childIds.isEmpty {
            setAccessibilityDisclosed(!item.node.collapsed)
        }
        setAccessibilitySelected(isSelected)
    }

    override func accessibilityFrame() -> NSRect {
        canvas?.accessibilityFrame(ofNode: rect) ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        guard let canvas = canvas else { return false }
        canvas.delegate?.canvasDidSelectNode(nodeId)
        return true
    }
}

/// A cross-link for VoiceOver (built lazily only when queried).
private final class CanvasCrossLinkAccessibilityElement: NSAccessibilityElement {
    private let linkId: String
    private let rect: CGRect
    private weak var canvas: MindmapCanvasView?

    init(link: CrossLink, route: CrossLinkRoute, document: MindmapDocument, canvas: MindmapCanvasView) {
        linkId = link.id
        rect = CGRect(route.bounds)
        self.canvas = canvas
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(canvas)
        setAccessibilityLabel(MindmapOperations.accessibleCrossLinkLabel(in: document, link: link))
    }

    override func accessibilityFrame() -> NSRect {
        canvas?.accessibilityFrame(ofNode: rect) ?? .zero
    }

    override func accessibilityPerformPress() -> Bool {
        guard let canvas = canvas else { return false }
        canvas.delegate?.canvasDidSelectCrossLink(linkId)
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let canvas = canvas, let route = canvas.scene.crossLinkRoute(linkId) else { return false }
        canvas.delegate?.canvasDidSelectCrossLink(linkId)
        let menu = canvas.makeCrossLinkContextMenu(for: linkId)
        let pt = canvas.canvasToView(route.labelPoint)
        menu.popUp(positioning: nil, at: pt, in: canvas)
        return true
    }
}

private final class CrossLinkInlineEditorField: NSTextField, NSTextFieldDelegate {
    var onCommit: (() -> Void)?
    var onEscape: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        alignment = .center
        font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        maximumNumberOfLines = 1
        cell?.usesSingleLineMode = true
        cell?.isScrollable = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 2
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func applyAppearance(_ appearance: NSAppearance) {
        let palette = MindmapTheme.palette(for: appearance)
        layer?.backgroundColor = palette.surface.cgColor
        layer?.borderColor = palette.nodeSelectedRing.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        textColor = palette.text.nsColor
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onCommit?()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onEscape?()
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        onCommit?()
    }
}

private final class CrossLinkHintPillView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0.14
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.isSelectable = false
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(text: String, appearance: NSAppearance) {
        let isDark = MindmapTheme.isDark(appearance)
        let palette = MindmapTheme.palette(for: appearance)
        layer?.backgroundColor = GlassKind.bar.solid(isDark: isDark).cgColor
        layer?.borderColor = palette.dangerBorder.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        label.textColor = palette.danger.nsColor
        label.stringValue = text
        label.sizeToFit()
        let w = ceil(label.frame.width) + 20
        let h: CGFloat = 26
        label.frame = NSRect(x: 10, y: floor((h - label.frame.height) / 2), width: ceil(label.frame.width), height: ceil(label.frame.height))
        setFrameSize(NSSize(width: w, height: h))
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

/// For `EfficiencyProbe`.
extension MindmapCanvasView {
    var visibleNodeCount: Int { scene.items.count }
    var isWaitingForImages: Bool { !caches.nodesWithoutImage.isEmpty }

    var cacheContents: CanvasCaches.Contents {
        caches.contents(imageKeys: Set(document.nodes.values.flatMap { $0.attachments }.map { "\(document.id)/\($0.filename)" }))
    }

    /// Shows the whole map piece by piece. Returns the number of pieces.
    func tour(zoom: CGFloat, afterStep: () -> Void) -> Int {
        setZoom(zoom)
        let width = bounds.width / zoomScale, height = bounds.height / zoomScale
        let area = CGRect(scene.bounds)
        var steps = 0
        for y in stride(from: area.minY, through: area.maxY, by: height) {
            for x in stride(from: area.minX, through: area.maxX, by: width) {
                canvasOrigin = CGPoint(x: -x * zoomScale, y: -y * zoomScale)
                redraw()
                afterStep()
                steps += 1
            }
        }
        return steps
    }
}
