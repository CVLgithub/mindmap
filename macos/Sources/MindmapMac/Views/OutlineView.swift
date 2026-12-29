import AppKit
import MindmapCore

protocol OutlineViewDelegate: AnyObject {
    func outlineDidSelectNode(_ nodeId: String)
    func outlineDidRenameNode(_ nodeId: String, text: String)
    func outlineDidToggleTaskChecked(_ nodeId: String)
    func outlineDidToggleCollapse(_ nodeId: String)
    func outlineDidAddChild(parentId: String)
    func outlineDidAddSibling(siblingId: String)
    func outlineDidDeleteNode(_ nodeId: String)
}

/// Etappe 5: Indented tree Outline View ("Gliederung") with branch dots, checkboxes,
/// `3/5` progress pills, math-rendered text, inline rename, and `+ Kind` / delete controls.
final class OutlineView: NSView {
    weak var delegate: OutlineViewDelegate?

    private let scrollView = OverlayScrollView()
    private let docView = FlippedDocumentView()
    private var rowViews: [OutlineRowView] = []

    private var document: MindmapDocument = MindmapOperations.createMindmap(title: "Mindmap")
    private var selectedNodeId: String?
    private var contentInsets = NSEdgeInsets(top: 62, left: 264, bottom: 72, right: 28)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Takes the keyboard from the hidden canvas and ends a running text edit.
    override var acceptsFirstResponder: Bool { true }

    func update(document: MindmapDocument, selectedNodeId: String?, insets: NSEdgeInsets) {
        // Autosave and image loading also report "changes": they must not throw away a running edit.
        let sameContent = hasRows
            && self.document.id == document.id
            && self.document.rootId == document.rootId
            && self.document.nodes == document.nodes
            && self.selectedNodeId == selectedNodeId
        self.document = document
        self.selectedNodeId = selectedNodeId
        self.contentInsets = insets
        if sameContent {
            layoutRows()
        } else {
            rebuildRows()
        }
    }

    private var hasRows: Bool { !rowViews.isEmpty }

    private func commitActiveEdit() {
        rowViews.first { $0.isEditing }?.finishEditing(commit: true, endsFieldEditing: true)
    }

    /// Every row action first saves a running edit; afterwards the rows may be new objects.
    private func act(_ action: (OutlineViewDelegate) -> Void) {
        commitActiveEdit()
        if let delegate = delegate { action(delegate) }
    }

    private func beginEditing(_ nodeId: String) {
        if selectedNodeId != nodeId { act { $0.outlineDidSelectNode(nodeId) } }
        rowViews.first { $0.nodeId == nodeId }?.beginEditing()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        rebuildRows()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.canvas.cgColor
    }

    private func rebuildRows() {
        let oldRows = rowViews
        for r in oldRows {
            r.discardEditing()
            r.removeFromSuperview()
        }
        rowViews.removeAll(keepingCapacity: true)
        // A row usually triggers this from its own mouse or text event: keep it alive until that is done.
        DispatchQueue.main.async { withExtendedLifetime(oldRows) {} }

        var flatEntries: [(node: MindmapNode, depth: Int)] = []
        var visited: Set<String> = []

        func visit(_ nodeId: String, depth: Int) {
            guard !visited.contains(nodeId), let node = document.nodes[nodeId] else { return }
            visited.insert(nodeId)
            flatEntries.append((node, depth))
            if !node.collapsed {
                for cid in node.childIds {
                    visit(cid, depth: depth + 1)
                }
            }
        }
        visit(document.rootId, depth: 0)

        for entry in flatEntries {
            let node = entry.node
            let color = MindmapOperations.effectiveColor(in: document, for: node.id) ?? .slate
            let progress = MindmapOperations.taskProgress(in: document, for: node.id)
            let hiddenCount = MindmapOperations.hiddenDescendantCount(in: document, for: node.id)
            let row = OutlineRowView(
                node: node,
                depth: entry.depth,
                isRoot: node.id == document.rootId,
                isSelected: node.id == selectedNodeId,
                branchColor: MindmapTheme.branchTokens(for: color, appearance: effectiveAppearance).line,
                progress: progress,
                hiddenCount: hiddenCount,
                onSelect: { [weak self] in self?.act { $0.outlineDidSelectNode(node.id) } },
                onBeginEdit: { [weak self] in self?.beginEditing(node.id) },
                onRename: { [weak self] text in self?.delegate?.outlineDidRenameNode(node.id, text: text) },
                onToggleDone: { [weak self] in self?.act { $0.outlineDidToggleTaskChecked(node.id) } },
                onToggleCollapse: { [weak self] in self?.act { $0.outlineDidToggleCollapse(node.id) } },
                onAddChild: { [weak self] in self?.act { $0.outlineDidAddChild(parentId: node.id) } },
                onDelete: { [weak self] in self?.act { $0.outlineDidDeleteNode(node.id) } }
            )
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()
    }

    private func layoutRows() {
        let totalW = max(320, scrollView.contentView.bounds.width)
        let leftPad = contentInsets.left
        let rightPad = contentInsets.right
        let cardWidth = min(760, max(280, totalW - leftPad - rightPad))
        let startX = leftPad + max(0, floor((totalW - leftPad - rightPad - cardWidth) / 2))

        var y: CGFloat = contentInsets.top
        for row in rowViews {
            row.frame = NSRect(x: startX, y: y, width: cardWidth, height: 40)
            y += 44
        }
        let minH = scrollView.contentView.bounds.height
        docView.frame = NSRect(x: 0, y: 0, width: totalW, height: max(minH, y + contentInsets.bottom))
    }
}

private final class OutlineRowView: NSView {
    private let node: MindmapNode
    private let depth: Int
    private let isRoot: Bool
    private let isSelected: Bool
    private let branchColor: RGBAColor
    private let progress: TaskProgress
    private let hiddenCount: Int

    private let onSelect: () -> Void
    private let onBeginEdit: () -> Void
    private let onRename: (String) -> Void
    private let onToggleDone: () -> Void
    private let onToggleCollapse: () -> Void
    private let onAddChild: () -> Void
    private let onDelete: () -> Void

    private let collapseBtn: CustomButton
    private let dotView = NSView()
    private let checkboxView = OutlineCheckboxView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let editBox = PaddedTextFieldBox(placeholder: "Knotentext", showSearchIcon: false, isOnGlass: false)
    private let badgeLabel = NSTextField(labelWithString: "")
    private let addChildBtn: CustomButton
    private let deleteBtn: CustomButton

    private(set) var isEditing = false
    var nodeId: String { node.id }
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        node: MindmapNode,
        depth: Int,
        isRoot: Bool,
        isSelected: Bool,
        branchColor: RGBAColor,
        progress: TaskProgress,
        hiddenCount: Int,
        onSelect: @escaping () -> Void,
        onBeginEdit: @escaping () -> Void,
        onRename: @escaping (String) -> Void,
        onToggleDone: @escaping () -> Void,
        onToggleCollapse: @escaping () -> Void,
        onAddChild: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.node = node
        self.depth = depth
        self.isRoot = isRoot
        self.isSelected = isSelected
        self.branchColor = branchColor
        self.progress = progress
        self.hiddenCount = hiddenCount
        self.onSelect = onSelect
        self.onBeginEdit = onBeginEdit
        self.onRename = onRename
        self.onToggleDone = onToggleDone
        self.onToggleCollapse = onToggleCollapse
        self.onAddChild = onAddChild
        self.onDelete = onDelete

        collapseBtn = CustomButton(icon: node.collapsed ? .expand : .collapse, iconSize: 11, tooltip: "Ein-/Ausklappen", style: .glassSubtle, cornerRadius: 7)
        addChildBtn = CustomButton(icon: .plus, iconSize: 12, tooltip: "Unterknoten anlegen", style: .glassSubtle, cornerRadius: 8)
        deleteBtn = CustomButton(icon: .trash, iconSize: 12, tooltip: "Knoten löschen", style: .glassSubtle, cornerRadius: 8)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        collapseBtn.isHidden = isRoot || node.childIds.isEmpty
        collapseBtn.onClick = onToggleCollapse

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4

        checkboxView.isHidden = (node.task == nil)
        checkboxView.isChecked = (node.task?.checked == true)
        checkboxView.onToggle = onToggleDone

        let display = MathSupport.displayText(for: node.text)
        titleLabel.stringValue = display
        titleLabel.font = NSFont.systemFont(
            ofSize: isRoot ? 15.5 : (depth == 1 ? 14 : 13.5),
            weight: isRoot ? .bold : (depth == 1 ? .semibold : .regular)
        )
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        editBox.stringValue = node.text
        editBox.isHidden = true
        editBox.onReturn = { [weak self] in self?.finishEditing(commit: true, endsFieldEditing: true) }
        editBox.onEscape = { [weak self] in self?.finishEditing(commit: false, endsFieldEditing: true) }
        editBox.onCommit = { [weak self] _ in self?.finishEditing(commit: true, endsFieldEditing: false) }

        var badgeParts: [String] = []
        if progress.total > 0 { badgeParts.append(progress.label) }
        if hiddenCount > 0 { badgeParts.append("+\(hiddenCount)") }
        if !node.attachments.isEmpty { badgeParts.append("\(node.attachments.count) Anhang") }
        if !node.paperlessLinks.isEmpty { badgeParts.append("\(node.paperlessLinks.count) Dok.") }
        badgeLabel.stringValue = badgeParts.joined(separator: " · ")
        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.alignment = .right
        badgeLabel.isSelectable = false

        addChildBtn.isHidden = true
        addChildBtn.onClick = onAddChild

        deleteBtn.isHidden = true
        deleteBtn.onClick = onDelete

        for v in [collapseBtn, dotView, checkboxView, titleLabel, editBox, badgeLabel, addChildBtn, deleteBtn] {
            addSubview(v)
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let indent = CGFloat(min(depth, 8)) * 22
        var x: CGFloat = 10 + indent

        collapseBtn.frame = NSRect(x: x, y: floor((h - 20) / 2), width: 20, height: 20)
        x += 22

        dotView.frame = NSRect(x: x, y: floor((h - 8) / 2), width: 8, height: 8)
        x += 16

        if !checkboxView.isHidden {
            checkboxView.frame = NSRect(x: x, y: floor((h - 18) / 2), width: 18, height: 18)
            x += 24
        }

        let rightControlsW: CGFloat = isHovered ? (isRoot ? 34 : 62) : 0
        let badgeW: CGFloat = badgeLabel.stringValue.isEmpty ? 0 : 120

        deleteBtn.frame = NSRect(x: w - 30, y: floor((h - 24) / 2), width: 24, height: 24)
        addChildBtn.frame = NSRect(x: w - (isRoot ? 30 : 58), y: floor((h - 24) / 2), width: 24, height: 24)
        badgeLabel.frame = NSRect(x: w - rightControlsW - badgeW - 10, y: floor((h - 15) / 2), width: badgeW, height: 15)

        let textW = max(40, w - x - rightControlsW - badgeW - 18)
        titleLabel.frame = NSRect(x: x, y: floor((h - 19) / 2), width: textW, height: 19)
        editBox.frame = NSRect(x: x - 4, y: floor((h - 28) / 2), width: textW + 8, height: 28)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = trackingArea { removeTrackingArea(area) }
        // Rows are rebuilt below a resting pointer (e.g. after a click); AppKit reports no `mouseEntered` then.
        let isInside = isPointerInside
        var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
        if isInside { options.insert(.assumeInside) }
        let area = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        setHovered(isInside)
    }

    private var isPointerInside: Bool {
        guard let window = window, window.isKeyWindow else { return false }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(pointer) && visibleRect.contains(pointer)
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        addChildBtn.isHidden = !hovered
        deleteBtn.isHidden = !hovered || isRoot
        applyColors()
        needsLayout = true
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !collapseBtn.isHidden && collapseBtn.frame.contains(pt) { return }
        if !checkboxView.isHidden && checkboxView.frame.contains(pt) { return }
        if !addChildBtn.isHidden && addChildBtn.frame.contains(pt) { return }
        if !deleteBtn.isHidden && deleteBtn.frame.contains(pt) { return }
        if isEditing { return }

        // Selecting rebuilds the rows, so the outline view itself has to start the edit in the new row.
        if event.clickCount == 2 {
            onBeginEdit()
        } else {
            onSelect()
        }
    }

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        titleLabel.isHidden = true
        editBox.stringValue = node.text
        editBox.isHidden = false
        window?.makeFirstResponder(editBox.textField)
    }

    /// `endsFieldEditing` is false when the text field itself just reported the end of its edit.
    func finishEditing(commit: Bool, endsFieldEditing: Bool) {
        guard isEditing else { return }
        isEditing = false
        let updated = editBox.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if endsFieldEditing { window?.makeFirstResponder(nil) }
        editBox.isHidden = true
        titleLabel.isHidden = false
        if commit && !updated.isEmpty && updated != node.text {
            onRename(updated)
        }
    }

    /// The row is about to disappear because the document changed underneath it.
    func discardEditing() {
        guard isEditing else { return }
        isEditing = false
        editBox.cancelEditing()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        dotView.layer?.backgroundColor = (isRoot ? palette.nodeRootBg : branchColor).cgColor
        titleLabel.textColor = (node.task?.checked == true ? palette.nodeTextDone : palette.text).nsColor
        badgeLabel.textColor = palette.textSecondary.nsColor

        if isSelected {
            layer?.backgroundColor = palette.nodeSelectedBg.cgColor
            layer?.borderColor = palette.nodeSelectedRing.cgColor
        } else if isHovered {
            layer?.backgroundColor = palette.surfaceHover.cgColor
            layer?.borderColor = palette.borderMedium.cgColor
        } else {
            layer?.backgroundColor = palette.surface.cgColor
            layer?.borderColor = palette.borderSubtle.cgColor
        }
    }
}

private final class OutlineCheckboxView: NSView {
    var isChecked: Bool = false {
        didSet { needsDisplay = true }
    }
    var onToggle: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let r = bounds.insetBy(dx: 1, dy: 1)
        let path = CGPath(roundedRect: r, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil)
        if isChecked {
            ctx.addPath(path)
            ctx.setFillColor(palette.success.cgColor)
            ctx.fillPath()
            ctx.setStrokeColor(palette.successCheckmark.cgColor)
            ctx.setLineWidth(1.8)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: r.minX + 3.5, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.minX + 6.8, y: r.minY + 3.5))
            ctx.addLine(to: CGPoint(x: r.maxX - 3.2, y: r.maxY - 3.8))
            ctx.strokePath()
        } else {
            ctx.addPath(path)
            ctx.setStrokeColor(palette.borderControl.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if bounds.contains(pt) { onToggle?() }
    }
}
