import AppKit
import MindmapCore

protocol OutlineViewDelegate: AnyObject {
    func outlineDidSelectNode(_ nodeId: String?)
    func outlineDidRenameNode(_ nodeId: String, text: String)
    func outlineDidDiscardEmptyFreshNode(_ nodeId: String)
    func outlineIsFreshEmptyNode(_ nodeId: String) -> Bool
    func outlineDidRejectEmptyRename()
    func outlineLastSelectedNodeId() -> String?
    func outlineDidToggleTaskChecked(_ nodeId: String)
    func outlineDidToggleCollapse(_ nodeId: String)
    func outlineDidSetCollapsed(_ nodeId: String, collapsed: Bool)
    func outlineDidSetColor(_ nodeId: String, color: NodeColorId?)
    func outlineDidAddChild(parentId: String) -> String?
    func outlineDidAddSibling(siblingId: String, before: Bool) -> String?
    func outlineDidIndentNode(_ nodeId: String) -> Bool
    func outlineDidOutdentNode(_ nodeId: String) -> Bool
    func outlineDidReorderSibling(_ nodeId: String, moveUp: Bool)
    func outlineDidDeleteNode(_ nodeId: String)
    func outlineDidRequestShortcutsHelp()
    func outlineDidRequestCopy()
    func outlineDidRequestCut()
    func outlineDidRequestPaste()
}

/// Indented tree Outline View ("Gliederung") with full keyboard navigation, inline creation/editing,
/// Tab/Shift+Tab indent/outdent, branch dots, checkboxes, progress pills, and scroll/focus preservation (S5-10).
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

    func commitActiveEdit() {
        rowViews.first { $0.isEditing }?.finishEditing(commit: true, endsFieldEditing: true)
    }

    /// Every row action first saves a running edit; afterwards the rows may be new objects.
    private func act(_ action: (OutlineViewDelegate) -> Void) {
        commitActiveEdit()
        if let delegate = delegate { action(delegate) }
    }

    func beginEditing(nodeId: String, replaceWithEvent initialEvent: NSEvent? = nil) {
        if selectedNodeId != nodeId {
            act { $0.outlineDidSelectNode(nodeId) }
        }
        scrollToRow(nodeId: nodeId)
        rowViews.first { $0.nodeId == nodeId }?.beginEditing(replaceWithEvent: initialEvent)
    }

    func scrollToSelectedRow() {
        guard let sel = selectedNodeId else { return }
        scrollToRow(nodeId: sel)
    }

    @objc func copy(_ sender: Any?) { delegate?.outlineDidRequestCopy() }
    @objc func cut(_ sender: Any?) { delegate?.outlineDidRequestCut() }
    @objc func paste(_ sender: Any?) { delegate?.outlineDidRequestPaste() }

    private func scrollToRow(nodeId: String) {
        guard let row = rowViews.first(where: { $0.nodeId == nodeId }) else { return }
        let target = row.frame.insetBy(dx: 0, dy: -12)
        docView.scrollToVisible(target)
    }

    // MARK: - Keyboard Navigation & Editing (S5-10 / DESIGN.md §6.4)

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if event.keyCode == 53 { // Escape
            delegate?.outlineDidSelectNode(nil)
            return
        }

        if let typed = event.characters, typed == "?" {
            delegate?.outlineDidRequestShortcutsHelp()
            return
        }

        // Without selection, first key restores last selected node (or root) without mutating.
        guard let selId = selectedNodeId, let selNode = document.nodes[selId] else {
            let isRestoreKey = [48, 36, 76, 49, 120, 123, 124, 125, 126].contains(event.keyCode)
                || isPrintableStartTypingEvent(event, flags: flags)
            if isRestoreKey {
                let fallback = delegate?.outlineLastSelectedNodeId().flatMap { document.nodes[$0] != nil ? $0 : nil } ?? document.rootId
                delegate?.outlineDidSelectNode(fallback)
                scrollToRow(nodeId: fallback)
                return
            }
            super.keyDown(with: event)
            return
        }

        if flags == .option && (event.keyCode == 126 || event.keyCode == 125) { // ⌥↑ / ⌥↓ -> reorder siblings
            delegate?.outlineDidReorderSibling(selId, moveUp: event.keyCode == 126)
            scrollToSelectedRow()
            return
        }

        let visibleOrder = MindmapOperations.visibleOutlineOrder(in: document)

        switch event.keyCode {
        case 126: // Up arrow -> previous visible row
            if let idx = visibleOrder.firstIndex(of: selId), idx > 0 {
                let prev = visibleOrder[idx - 1]
                delegate?.outlineDidSelectNode(prev)
                scrollToRow(nodeId: prev)
            }
            return

        case 125: // Down arrow -> next visible row
            if let idx = visibleOrder.firstIndex(of: selId), idx + 1 < visibleOrder.count {
                let next = visibleOrder[idx + 1]
                delegate?.outlineDidSelectNode(next)
                scrollToRow(nodeId: next)
            }
            return

        case 123: // Left arrow -> collapse if expanded with children, else move to parent
            if flags == .command {
                delegate?.outlineDidSetCollapsed(selId, collapsed: true)
            } else if selId != document.rootId && !selNode.childIds.isEmpty && !selNode.collapsed {
                delegate?.outlineDidSetCollapsed(selId, collapsed: true)
            } else if let parentId = selNode.parentId {
                delegate?.outlineDidSelectNode(parentId)
                scrollToRow(nodeId: parentId)
            }
            return

        case 124: // Right arrow -> expand if collapsed with children, else move to first child
            if flags == .command {
                delegate?.outlineDidSetCollapsed(selId, collapsed: false)
            } else if !selNode.childIds.isEmpty && selNode.collapsed {
                delegate?.outlineDidSetCollapsed(selId, collapsed: false)
            } else if let firstChild = selNode.childIds.first, document.nodes[firstChild] != nil {
                delegate?.outlineDidSelectNode(firstChild)
                scrollToRow(nodeId: firstChild)
            }
            return

        case 49, 120: // Space or F2 -> edit text
            if flags.isEmpty {
                beginEditing(nodeId: selId)
                return
            }

        case 36, 76: // Return / Enter
            if flags == .command {
                delegate?.outlineDidToggleTaskChecked(selId)
                return
            } else if flags == .shift {
                if let newId = delegate?.outlineDidAddSibling(siblingId: selId, before: true) {
                    beginEditing(nodeId: newId)
                }
                return
            } else if flags.isEmpty {
                if let newId = delegate?.outlineDidAddSibling(siblingId: selId, before: false) {
                    beginEditing(nodeId: newId)
                }
                return
            }

        case 48: // Tab -> indent (or add child if first child); Shift+Tab -> outdent
            if flags == .shift {
                _ = delegate?.outlineDidOutdentNode(selId)
                scrollToSelectedRow()
                return
            } else if flags.isEmpty {
                if delegate?.outlineDidIndentNode(selId) == true {
                    scrollToSelectedRow()
                } else if let newId = delegate?.outlineDidAddChild(parentId: selId) {
                    beginEditing(nodeId: newId)
                }
                return
            }

        case 51, 117: // Backspace / Forward Delete
            delegate?.outlineDidDeleteNode(selId)
            scrollToSelectedRow()
            return

        default:
            break
        }

        // Number keys 1..8 set branch color, 0 clears color
        if flags.isEmpty, let chars = event.charactersIgnoringModifiers, chars.count == 1 {
            if chars == "0" {
                delegate?.outlineDidSetColor(selId, color: nil)
                return
            }
            if let num = Int(chars), num >= 1, num <= NodeColorId.allCases.count {
                delegate?.outlineDidSetColor(selId, color: NodeColorId.allCases[num - 1])
                return
            }
        }

        if isPrintableStartTypingEvent(event, flags: flags) {
            beginEditing(nodeId: selId, replaceWithEvent: event)
            return
        }

        super.keyDown(with: event)
    }

    private func isPrintableStartTypingEvent(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        guard !flags.contains(.command), !flags.contains(.control) else { return false }
        guard let chars = event.characters, !chars.isEmpty else { return false }
        for scalar in chars.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        }
        return true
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
        // Preserve scroll position and focus across rebuilds (S5-10 point 5).
        let savedScrollOrigin = scrollView.contentView.bounds.origin
        let hadFocus: Bool = {
            guard let fr = window?.firstResponder as? NSView else { return false }
            return fr === self || fr.isDescendant(of: self)
        }()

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
                accessibleLabel: MindmapOperations.accessibleNodeLabel(in: document, nodeId: node.id),
                onSelect: { [weak self] in
                    self?.act { $0.outlineDidSelectNode(node.id) }
                    if let self = self { self.window?.makeFirstResponder(self) }
                },
                onBeginEdit: { [weak self] in self?.beginEditing(nodeId: node.id) },
                onCommitText: { [weak self] text, followUp in
                    self?.handleRowCommit(nodeId: node.id, text: text, followUp: followUp)
                },
                onToggleDone: { [weak self] in self?.act { $0.outlineDidToggleTaskChecked(node.id) } },
                onToggleCollapse: { [weak self] in self?.act { $0.outlineDidToggleCollapse(node.id) } },
                onAddChild: { [weak self] in
                    guard let self = self else { return }
                    self.commitActiveEdit()
                    if let newId = self.delegate?.outlineDidAddChild(parentId: node.id) {
                        self.beginEditing(nodeId: newId)
                    }
                },
                onDelete: { [weak self] in self?.act { $0.outlineDidDeleteNode(node.id) } }
            )
            docView.addSubview(row)
            rowViews.append(row)
        }
        layoutRows()

        let maxScrollY = max(0, docView.frame.height - scrollView.contentView.bounds.height)
        let clampedY = max(0, min(savedScrollOrigin.y, maxScrollY))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        if hadFocus && !isHidden {
            window?.makeFirstResponder(self)
        }
    }

    enum EditFollowUp {
        case none
        case addSibling
        case indent
        case outdent
    }

    private func handleRowCommit(nodeId: String, text: String, followUp: EditFollowUp) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFresh = delegate?.outlineIsFreshEmptyNode(nodeId) == true

        if trimmed.isEmpty {
            if isFresh {
                // Enter or Esc on an empty freshly created row discards it and ends editing (S5-10 / DESIGN.md §6.4).
                if followUp == .indent || followUp == .outdent {
                    // Tab while new row is still empty keeps editor open.
                    beginEditing(nodeId: nodeId)
                    return
                }
                delegate?.outlineDidDiscardEmptyFreshNode(nodeId)
                window?.makeFirstResponder(self)
                return
            } else {
                delegate?.outlineDidRejectEmptyRename()
                window?.makeFirstResponder(self)
                return
            }
        }

        if document.nodes[nodeId]?.text != trimmed {
            delegate?.outlineDidRenameNode(nodeId, text: trimmed)
        }

        switch followUp {
        case .none:
            window?.makeFirstResponder(self)
        case .addSibling:
            if let newId = delegate?.outlineDidAddSibling(siblingId: nodeId, before: false) {
                beginEditing(nodeId: newId)
            } else {
                window?.makeFirstResponder(self)
            }
        case .indent:
            if delegate?.outlineDidIndentNode(nodeId) == true {
                beginEditing(nodeId: nodeId)
            } else if let newId = delegate?.outlineDidAddChild(parentId: nodeId) {
                beginEditing(nodeId: newId)
            } else {
                beginEditing(nodeId: nodeId)
            }
        case .outdent:
            _ = delegate?.outlineDidOutdentNode(nodeId)
            beginEditing(nodeId: nodeId)
        }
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
    private let onCommitText: (String, OutlineView.EditFollowUp) -> Void
    private let onToggleDone: () -> Void
    private let onToggleCollapse: () -> Void
    private let onAddChild: () -> Void
    private let onDelete: () -> Void

    private let collapseBtn: CustomButton
    private let dotView = NSView()
    private let checkboxView = OutlineCheckboxView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let editBox = PaddedTextFieldBox(placeholder: "Neuer Knoten", showSearchIcon: false, isOnGlass: false)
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
        accessibleLabel: String,
        onSelect: @escaping () -> Void,
        onBeginEdit: @escaping () -> Void,
        onCommitText: @escaping (String, OutlineView.EditFollowUp) -> Void,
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
        self.onCommitText = onCommitText
        self.onToggleDone = onToggleDone
        self.onToggleCollapse = onToggleCollapse
        self.onAddChild = onAddChild
        self.onDelete = onDelete

        collapseBtn = CustomButton(icon: node.collapsed ? .expand : .collapse, iconSize: 11, tooltip: "Ein-/Ausklappen", style: .glassSubtle, cornerRadius: 7)
        addChildBtn = CustomButton(icon: .plus, iconSize: 12, tooltip: "Kind anlegen", style: .glassSubtle, cornerRadius: 8)
        deleteBtn = CustomButton(icon: .trash, iconSize: 12, tooltip: "Knoten löschen", style: .glassSubtle, cornerRadius: 8)
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        collapseBtn.isHidden = (isRoot && !node.collapsed) || node.childIds.isEmpty
        collapseBtn.onClick = onToggleCollapse

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4

        checkboxView.isHidden = (node.task == nil)
        checkboxView.isChecked = (node.task?.checked == true)
        checkboxView.onToggle = onToggleDone

        let display = node.text.isEmpty ? "Neuer Knoten" : MathSupport.displayText(for: node.text)
        titleLabel.stringValue = display
        titleLabel.font = NSFont.systemFont(
            ofSize: isRoot ? 15.5 : (depth == 1 ? 14 : 13.5),
            weight: isRoot ? .bold : (depth == 1 ? .semibold : .regular)
        )
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(accessibleLabel)
        setAccessibilitySelected(isSelected)

        editBox.stringValue = node.text
        editBox.isHidden = true
        editBox.onReturn = { [weak self] in self?.finishEditing(commit: true, endsFieldEditing: true, followUp: .addSibling) }
        editBox.onEscape = { [weak self] in self?.finishEditing(commit: true, endsFieldEditing: true, followUp: .none) }
        editBox.onTab = { [weak self] isShift in
            self?.finishEditing(commit: true, endsFieldEditing: true, followUp: isShift ? .outdent : .indent)
        }
        editBox.onCommit = { [weak self] _ in self?.finishEditing(commit: true, endsFieldEditing: false, followUp: .none) }

        var badgeParts: [String] = []
        if progress.total > 0 { badgeParts.append(progress.label) }
        if hiddenCount > 0 { badgeParts.append("+\(hiddenCount)") }
        if !node.attachments.isEmpty {
            let n = node.attachments.count
            badgeParts.append(n == 1 ? "1 Anhang" : "\(n) Anhänge")
        }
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

    override func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions: [NSAccessibilityCustomAction] = [
            NSAccessibilityCustomAction(name: "Kind anlegen") { [weak self] in
                self?.onAddChild()
                return true
            }
        ]
        if !isRoot {
            actions.append(NSAccessibilityCustomAction(name: "Knoten löschen") { [weak self] in
                self?.onDelete()
                return true
            })
        }
        return actions
    }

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

        // Reserve fixed space on the right for hover buttons so badgeLabel never shifts on hover (AR-10)
        let rightControlsW: CGFloat = isRoot ? 34 : 62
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

        if event.clickCount == 2 {
            onBeginEdit()
        } else {
            onSelect()
        }
    }

    func beginEditing(replaceWithEvent initialEvent: NSEvent? = nil) {
        guard !isEditing else { return }
        isEditing = true
        titleLabel.isHidden = true
        editBox.stringValue = initialEvent != nil ? "" : node.text
        editBox.isHidden = false
        window?.makeFirstResponder(editBox.textField)
        if let evt = initialEvent, let editor = editBox.textField.currentEditor() as? NSTextView {
            editor.keyDown(with: evt)
        }
    }

    /// `endsFieldEditing` is false when the text field itself just reported the end of its edit.
    func finishEditing(commit: Bool, endsFieldEditing: Bool, followUp: OutlineView.EditFollowUp = .none) {
        guard isEditing else { return }
        isEditing = false
        let updated = editBox.stringValue
        if endsFieldEditing { window?.makeFirstResponder(nil) }
        editBox.isHidden = true
        titleLabel.isHidden = false
        if commit {
            onCommitText(updated, followUp)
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
        titleLabel.textColor = (node.text.isEmpty ? palette.textTertiary : (node.task?.checked == true ? palette.nodeTextDone : palette.text)).nsColor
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

#if DEBUG
extension OutlineRowView {
    var check: OutlineSelfCheck.Row {
        OutlineSelfCheck.Row(
            id: node.id, title: titleLabel.stringValue, fontSize: titleLabel.font?.pointSize ?? 0, badge: badgeLabel.stringValue,
            isCheckboxShown: !checkboxView.isHidden, isChecked: checkboxView.isChecked, isCollapseShown: !collapseBtn.isHidden,
            isExpandIcon: node.collapsed, indent: collapseBtn.frame.minX, dot: dotView.layer?.backgroundColor,
            background: layer?.backgroundColor, isHovered: isHovered
        )
    }
    func checkHover(_ isHovered: Bool) { setHovered(isHovered) }
    func checkClick() { onSelect() }
}
#endif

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

#if DEBUG
/// For `OutlineSelfCheck`.
extension OutlineView {
    static func checkRowY(_ index: Int) -> CGFloat { 64 + CGFloat(index) * 44 }
    var checkScrollView: NSScrollView { scrollView }
    var checkInsets: NSEdgeInsets { contentInsets }
    var checkViewCount: Int { rowViews.count }
    var checkRows: [OutlineSelfCheck.Row] { rowViews.map { $0.check } }
    func checkRowFrame(_ id: String) -> NSRect? { rowViews.first { $0.nodeId == id }?.frame }
    func checkHover(_ id: String?) { for row in rowViews { row.checkHover(row.nodeId == id) } }
    func checkClick(_ id: String) { rowViews.first { $0.nodeId == id }?.checkClick() }
    func checkPress(_ id: String) { _ = rowViews.first { $0.nodeId == id }?.accessibilityPerformPress() }
    var checkSpokenRows: [OutlineSelfCheck.SpokenRow] {
        rowViews.map { OutlineSelfCheck.SpokenRow(label: $0.accessibilityLabel() ?? "", isSelected: $0.isAccessibilitySelected()) }
    }
}
#endif
