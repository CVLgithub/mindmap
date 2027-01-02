import AppKit
import MindmapCore

protocol OutlineViewDelegate: AnyObject {
    func outlineDidSelectNode(_ nodeId: String?)
    func outlineDidRenameNode(_ nodeId: String, text: String)
    func outlineDidChangeOpenNodeText(_ nodeId: String, text: String)
    func outlineDidEndOpenNodeText()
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
///
/// Only the rows on the screen (and a few around it) have views. A row that scrolls away is used again for
/// another node. The one text box for editing does not belong to a row, so typing survives scrolling.
final class OutlineView: NSView {
    weak var delegate: OutlineViewDelegate?
    /// True while a map switch is waiting on the server: no keystrokes must land in the old map (F6-02).
    var isAwaitingMapSwitch = false
    var onPendingKey: ((NSEvent) -> Bool)?

    static let rowHeight: CGFloat = 40
    static let rowDistance: CGFloat = 44
    /// Rows that are ready above and below the visible part.
    private static let spareRows = 6

    private let scrollView = OverlayScrollView()
    private let docView = OutlineDocumentView()
    private let editBox = PaddedTextFieldBox(placeholder: "Neuer Knoten", showSearchIcon: false, isOnGlass: false)

    private var document: MindmapDocument = MindmapOperations.createMindmap(title: "Mindmap")
    private var model = OutlineModel()
    private var selectedNodeId: String?
    private var contentInsets = NSEdgeInsets(top: 62, left: 264, bottom: 72, right: 28)

    /// Views of the rows on and near the screen.
    private var rowViews: [String: OutlineRowView] = [:]
    /// Hidden views that wait for the next node.
    private var freeRows: [OutlineRowView] = []
    private var shownRange = 0..<0
    private var rowX: CGFloat = 0
    private var rowWidth: CGFloat = 0
    private var isLayingOut = false

    /// The node whose text is being edited, and its text at the start.
    private var edit: (nodeId: String, original: String)?

    /// What VoiceOver gets: one element for every row, also for those without a view.
    private var spokenRows: [OutlineRowElement]?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        docView.wantsLayer = true
        docView.owner = self
        docView.autoresizingMask = [.width]
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.documentView = docView
        scrollView.onResize = { [weak self] in self?.layoutRows() }
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        editBox.isHidden = true
        editBox.onChange = { [weak self] text in
            if let nodeId = self?.edit?.nodeId { self?.delegate?.outlineDidChangeOpenNodeText(nodeId, text: text) }
        }
        editBox.onReturn = { [weak self] in self?.finishEditing(endsFieldEditing: true, followUp: .addSibling) }
        editBox.onEscape = { [weak self] in self?.finishEditing(endsFieldEditing: true, followUp: .none) }
        editBox.onTab = { [weak self] isShift in
            self?.finishEditing(endsFieldEditing: true, followUp: isShift ? .outdent : .indent)
        }
        editBox.onCommit = { [weak self] _ in self?.finishEditing(endsFieldEditing: false, followUp: .none) }
        docView.addSubview(editBox)

        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // Takes the keyboard from the hidden canvas and ends a running text edit.
    override var acceptsFirstResponder: Bool { true }

    /// Horizontal origin of outline rows, for gliding alongside sidebar animations.
    var currentRowX: CGFloat { rowX }

    func glideHorizontalShift(from oldRowX: CGFloat, with spring: Spring) {
        let delta = oldRowX - rowX
        guard abs(delta) > 0.5 else { return }
        Motion.glide(docView, fromX: delta, with: spring)
    }

    func update(document: MindmapDocument, selectedNodeId: String?, insets: NSEdgeInsets) {
        let isSameMap = self.document.id == document.id && self.document.rootId == document.rootId
        let isSameContent = isSameMap && !model.rows.isEmpty && self.document.nodes == document.nodes
        let isSameSelection = self.selectedNodeId == selectedNodeId
        self.document = document
        self.selectedNodeId = selectedNodeId
        self.contentInsets = insets
        if !isSameContent {
            model = OutlineModel(document: document)
            spokenRows = nil
            // Node ids like "root" are the same in every map
            if !isSameMap { freeAllRows() }
            if let edited = edit?.nodeId, !isSameMap || model.index(of: edited) == nil { discardEditing() }
        }
        layoutRows()
        if !isSameContent {
            NSAccessibility.post(element: docView, notification: .layoutChanged)
        } else if !isSameSelection {
            NSAccessibility.post(element: docView, notification: .selectedChildrenChanged)
        }
    }

    // MARK: - Editing

    enum EditFollowUp {
        case none
        case addSibling
        case indent
        case outdent
    }

    private func commitActiveEdit() {
        finishEditing(endsFieldEditing: true, followUp: .none)
    }

    /// Every row action first saves a running edit; afterwards the rows may show other nodes.
    fileprivate func act(_ action: (OutlineViewDelegate) -> Void) {
        commitActiveEdit()
        if let delegate = delegate { action(delegate) }
    }

    func beginEditing(nodeId: String, replaceWithEvent initialEvent: NSEvent? = nil) {
        if edit?.nodeId != nodeId { commitActiveEdit() }
        if selectedNodeId != nodeId { delegate?.outlineDidSelectNode(nodeId) }
        scrollToRow(nodeId: nodeId)
        guard edit == nil else { return }
        guard model.index(of: nodeId) != nil, let node = document.nodes[nodeId] else {
            // Hidden below a collapsed node. The keyboard must not stay nowhere.
            window?.makeFirstResponder(self)
            return
        }

        edit = (nodeId, node.text)
        editBox.stringValue = initialEvent != nil ? "" : node.text
        editBox.isHidden = false
        placeEditBox()
        rowViews[nodeId]?.isEditing = true
        window?.makeFirstResponder(editBox.textField)
        if let event = initialEvent, let editor = editBox.textField.currentEditor() as? NSTextView {
            editor.keyDown(with: event)
        }
    }

    /// Takes over the text. `endsFieldEditing` is false when the text field itself just reported the end of its edit.
    private func finishEditing(endsFieldEditing: Bool, followUp: EditFollowUp) {
        guard let edit = edit else { return }
        self.edit = nil
        delegate?.outlineDidEndOpenNodeText()
        let text = editBox.stringValue
        if endsFieldEditing { window?.makeFirstResponder(nil) }
        editBox.isHidden = true
        rowViews[edit.nodeId]?.isEditing = false
        takeOver(text, for: edit.nodeId, original: edit.original, followUp: followUp)
    }

    /// The edited node has disappeared underneath the text.
    private func discardEditing() {
        guard let edit = edit else { return }
        self.edit = nil
        delegate?.outlineDidEndOpenNodeText()
        let hadKeyboard = editBox.textField.currentEditor() != nil
        editBox.cancelEditing()
        editBox.isHidden = true
        rowViews[edit.nodeId]?.isEditing = false
        if hadKeyboard { window?.makeFirstResponder(self) }
    }

    private func takeOver(_ text: String, for nodeId: String, original: String, followUp: EditFollowUp) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            if delegate?.outlineIsFreshEmptyNode(nodeId) == true {
                // Enter or Esc on an empty freshly created row discards it and ends editing (S5-10 / DESIGN.md §6.4).
                if followUp == .indent || followUp == .outdent {
                    // Tab while new row is still empty keeps editor open.
                    beginEditing(nodeId: nodeId)
                    return
                }
                delegate?.outlineDidDiscardEmptyFreshNode(nodeId)
            } else {
                delegate?.outlineDidRejectEmptyRename()
            }
            window?.makeFirstResponder(self)
            return
        }

        // An untouched text must not undo a change that arrived from another device in the meantime.
        if text != original, document.nodes[nodeId]?.text != trimmed {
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

    func scrollToSelectedRow() {
        guard let sel = selectedNodeId else { return }
        scrollToRow(nodeId: sel)
    }

    @objc func copy(_ sender: Any?) { delegate?.outlineDidRequestCopy() }
    @objc func cut(_ sender: Any?) { delegate?.outlineDidRequestCut() }
    @objc func paste(_ sender: Any?) { delegate?.outlineDidRequestPaste() }

    fileprivate func scrollToRow(nodeId: String) {
        guard let index = model.index(of: nodeId) else { return }
        docView.scrollToVisible(rowFrame(at: index).insetBy(dx: 0, dy: -12))
    }

    // MARK: - Row Actions

    fileprivate func selectRow(_ nodeId: String) {
        window?.makeFirstResponder(self)
        act { $0.outlineDidSelectNode(nodeId) }
    }

    fileprivate func toggleTask(_ nodeId: String) { act { $0.outlineDidToggleTaskChecked(nodeId) } }
    fileprivate func toggleCollapse(_ nodeId: String) { act { $0.outlineDidToggleCollapse(nodeId) } }
    fileprivate func deleteRow(_ nodeId: String) { act { $0.outlineDidDeleteNode(nodeId) } }

    fileprivate func addChild(to nodeId: String) {
        commitActiveEdit()
        if let newId = delegate?.outlineDidAddChild(parentId: nodeId) { beginEditing(nodeId: newId) }
    }

    // MARK: - Keyboard Navigation & Editing (S5-10 / DESIGN.md §6.4)

    override func keyDown(with event: NSEvent) {
        guard !isHidden else { return }
        if isAwaitingMapSwitch {
            _ = onPendingKey?(event)
            return
        }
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

        switch event.keyCode {
        case 126: // Up arrow -> previous visible row
            if let idx = model.index(of: selId), idx > 0 {
                let prev = model.rows[idx - 1].id
                delegate?.outlineDidSelectNode(prev)
                scrollToRow(nodeId: prev)
            }
            return

        case 125: // Down arrow -> next visible row
            if let idx = model.index(of: selId), idx + 1 < model.rows.count {
                let next = model.rows[idx + 1].id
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
        let raw = (event.characters?.isEmpty == false) ? event.characters : event.charactersIgnoringModifiers
        guard let chars = raw, !chars.isEmpty else { return false }
        for scalar in chars.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        }
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        layer?.backgroundColor = palette.canvas.cgColor
    }

    // MARK: - Rows

    private func rowFrame(at index: Int) -> NSRect {
        NSRect(x: rowX, y: contentInsets.top + CGFloat(index) * Self.rowDistance, width: rowWidth, height: Self.rowHeight)
    }

    private func layoutRows() {
        // Changing the height can scroll, which would come back here half way through.
        isLayingOut = true
        let clipView = scrollView.contentView
        let width = max(320, clipView.bounds.width)
        let room = width - contentInsets.left - contentInsets.right
        rowWidth = min(760, max(280, room))
        rowX = contentInsets.left + max(0, floor((room - rowWidth) / 2))
        let end = contentInsets.top + CGFloat(model.rows.count) * Self.rowDistance + contentInsets.bottom
        let frame = NSRect(x: 0, y: 0, width: width, height: max(clipView.bounds.height, end))
        if docView.frame != frame { docView.frame = frame }

        let origin = NSPoint(x: 0, y: max(0, min(clipView.bounds.minY, frame.height - clipView.bounds.height)))
        if clipView.bounds.origin != origin {
            clipView.scroll(to: origin)
            scrollView.reflectScrolledClipView(clipView)
        }
        isLayingOut = false

        showRows()
        placeEditBox()
    }

    @objc private func didScroll() {
        guard !isLayingOut, neededRange() != shownRange else { return }
        showRows()
    }

    private func neededRange() -> Range<Int> {
        let shown = scrollView.contentView.bounds
        let count = model.rows.count
        let first = Int(((shown.minY - contentInsets.top) / Self.rowDistance).rounded(.down)) - Self.spareRows
        let end = Int(((shown.maxY - contentInsets.top) / Self.rowDistance).rounded(.up)) + Self.spareRows
        let start = max(0, min(count, first))
        return start..<max(start, min(count, end))
    }

    /// Gives every row near the visible part a view that shows the current state of its node.
    private func showRows() {
        shownRange = neededRange()
        for (nodeId, row) in rowViews where !(model.index(of: nodeId).map(shownRange.contains) ?? false) {
            free(row, of: nodeId)
        }
        for index in shownRange {
            let row = model.rows[index]
            guard let node = document.nodes[row.id] else { continue }
            let known = rowViews[row.id]
            let view = known ?? freeRows.popLast() ?? OutlineRowView(owner: self)
            view.show(
                node, row: row, isRoot: row.id == document.rootId, isSelected: row.id == selectedNodeId, isEditing: row.id == edit?.nodeId
            )
            let frame = rowFrame(at: index)
            if view.frame != frame { view.frame = frame }
            guard known == nil else { continue }
            rowViews[row.id] = view
            if view.superview == nil { docView.addSubview(view, positioned: .below, relativeTo: editBox) }
            view.isHidden = false
            view.updateHover()
        }
    }

    private func free(_ row: OutlineRowView, of nodeId: String) {
        rowViews[nodeId] = nil
        // With full keyboard control one of its buttons can have the keyboard
        if let focused = window?.firstResponder as? NSView, focused.isDescendant(of: row) { window?.makeFirstResponder(self) }
        row.empty()
        freeRows.append(row)
    }

    private func freeAllRows() {
        for (nodeId, row) in rowViews { free(row, of: nodeId) }
        shownRange = 0..<0
    }

    /// The part of the document that has rows, for scrolling ahead with the trackpad.
    fileprivate var preparedArea: NSRect {
        let top = shownRange.lowerBound == 0 ? 0 : rowFrame(at: shownRange.lowerBound).minY
        let bottom = shownRange.upperBound == model.rows.count ? docView.bounds.maxY : rowFrame(at: shownRange.upperBound).minY
        return NSRect(x: 0, y: top, width: docView.bounds.width, height: max(0, bottom - top))
    }

    private func placeEditBox() {
        guard let nodeId = edit?.nodeId, let index = model.index(of: nodeId), let node = document.nodes[nodeId] else { return }
        let row = rowFrame(at: index)
        let parts = OutlineRowLayout(node: node, row: model.rows[index], isRoot: nodeId == document.rootId, width: row.width)
        let frame = parts.editBox.offsetBy(dx: row.minX, dy: row.minY)
        if editBox.frame != frame { editBox.frame = frame }
    }

    // MARK: - Accessibility

    fileprivate var allSpokenRows: [OutlineRowElement] {
        if let known = spokenRows { return known }
        let rows = model.rows.map { OutlineRowElement(nodeId: $0.id, owner: self, parent: docView) }
        spokenRows = rows
        return rows
    }

    fileprivate var accessibleChildren: [Any] {
        var children: [Any] = allSpokenRows
        if let nodeId = edit?.nodeId, let index = model.index(of: nodeId) {
            children.insert(NSAccessibility.unignoredDescendant(of: editBox.textField) ?? editBox.textField, at: index + 1)
        }
        return children
    }

    fileprivate var selectedSpokenRow: OutlineRowElement? {
        selectedNodeId.flatMap { model.index(of: $0) }.map { allSpokenRows[$0] }
    }

    fileprivate func spokenElement(at point: NSPoint) -> Any? {
        if !editBox.isHidden, editBox.frame.contains(point) {
            return NSAccessibility.unignoredDescendant(of: editBox.textField)
        }
        let index = Int(((point.y - contentInsets.top) / Self.rowDistance).rounded(.down))
        guard model.rows.indices.contains(index), rowFrame(at: index).contains(point) else { return nil }
        return allSpokenRows[index]
    }

    fileprivate func spokenLabel(of nodeId: String) -> String? {
        guard let index = model.index(of: nodeId), let node = document.nodes[nodeId] else { return nil }
        let row = model.rows[index]
        return MindmapOperations.accessibleNodeLabel(of: node, progress: row.progress, hiddenCount: row.hiddenCount)
    }

    fileprivate func isSelected(_ nodeId: String) -> Bool { nodeId == selectedNodeId }

    fileprivate func screenFrame(of nodeId: String) -> NSRect {
        guard let window = window, let index = model.index(of: nodeId) else { return .zero }
        return window.convertToScreen(docView.convert(rowFrame(at: index), to: nil))
    }

    fileprivate func spokenActions(for nodeId: String) -> [NSAccessibilityCustomAction] {
        guard let node = document.nodes[nodeId] else { return [] }
        let isRoot = nodeId == document.rootId
        func action(_ name: String, _ run: @escaping (OutlineView) -> Void) -> NSAccessibilityCustomAction {
            NSAccessibilityCustomAction(name: name) { [weak self] in
                guard let self = self, self.model.index(of: nodeId) != nil else { return false }
                run(self)
                return true
            }
        }
        var actions = [action("Kind anlegen") { $0.addChild(to: nodeId) }]
        if !isRoot { actions.append(action("Knoten löschen") { $0.deleteRow(nodeId) }) }
        if OutlineRowLayout.canCollapse(node, isRoot: isRoot) {
            actions.append(action(node.collapsed ? "Ausklappen" : "Einklappen") { $0.toggleCollapse(nodeId) })
        }
        return actions
    }
}

/// The long view inside the scroll view. Speaks for the rows, because most of them have no view.
private final class OutlineDocumentView: NSView {
    weak var owner: OutlineView?

    override var isFlipped: Bool { true }

    override func prepareContent(in rect: NSRect) {
        // Further ahead there are no rows yet
        super.prepareContent(in: owner.map { rect.intersection($0.preparedArea.union(visibleRect)) } ?? rect)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Gliederung" }
    override func accessibilityChildren() -> [Any]? { owner?.accessibleChildren }
    override func accessibilitySelectedChildren() -> [Any]? { owner?.selectedSpokenRow.map { [$0] } ?? [] }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window = window else { return self }
        return owner?.spokenElement(at: convert(window.convertPoint(fromScreen: point), from: nil)) ?? self
    }
}

/// One row for VoiceOver. Asks the outline for everything, so it is right even after the node has changed.
private final class OutlineRowElement: NSAccessibilityElement {
    let nodeId: String
    private weak var owner: OutlineView?

    init(nodeId: String, owner: OutlineView, parent: NSView) {
        self.nodeId = nodeId
        self.owner = owner
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(parent)
    }

    override func accessibilityLabel() -> String? { owner?.spokenLabel(of: nodeId) }
    override func isAccessibilitySelected() -> Bool { owner?.isSelected(nodeId) == true }
    override func accessibilityFrame() -> NSRect { owner?.screenFrame(of: nodeId) ?? .zero }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? { owner?.spokenActions(for: nodeId) }

    override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        if accessibilityFocused { owner?.scrollToRow(nodeId: nodeId) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let owner = owner else { return false }
        owner.scrollToRow(nodeId: nodeId)
        owner.selectRow(nodeId)
        return true
    }
}

/// Where the parts of a row are. The text box for editing needs this for rows without a view as well.
private struct OutlineRowLayout: Equatable {
    var collapseButton = NSRect.zero
    var dot = NSRect.zero
    var checkbox = NSRect.zero
    var title = NSRect.zero
    var editBox = NSRect.zero
    var badge = NSRect.zero
    var addButton = NSRect.zero
    var deleteButton = NSRect.zero

    init() {}

    init(node: MindmapNode, row: OutlineModel.Row, isRoot: Bool, width w: CGFloat) {
        let h = OutlineView.rowHeight
        var x: CGFloat = 10 + CGFloat(min(row.depth, 8)) * 22
        func centered(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: x, y: floor((h - height) / 2), width: width, height: height)
        }

        collapseButton = centered(x, 20, 20)
        x += 22
        dot = centered(x, 8, 8)
        x += 16
        if node.task != nil {
            checkbox = centered(x, 18, 18)
            x += 24
        }

        // Reserve fixed space on the right for hover buttons so the badge never shifts on hover (AR-10)
        let buttonsWidth: CGFloat = isRoot ? 34 : 62
        let badgeWidth: CGFloat = Self.badgeText(for: node, row: row).isEmpty ? 0 : 120
        deleteButton = centered(w - 30, 24, 24)
        addButton = centered(w - (isRoot ? 30 : 58), 24, 24)
        badge = centered(w - buttonsWidth - badgeWidth - 10, badgeWidth, 15)

        let textWidth = max(40, w - x - buttonsWidth - badgeWidth - 18)
        title = centered(x, textWidth, 19)
        editBox = centered(x - 4, textWidth + 8, 28)
    }

    static func badgeText(for node: MindmapNode, row: OutlineModel.Row) -> String {
        var parts: [String] = []
        if row.progress.total > 0 { parts.append(row.progress.label) }
        if row.hiddenCount > 0 { parts.append("+\(row.hiddenCount)") }
        if !node.attachments.isEmpty {
            let n = node.attachments.count
            parts.append(n == 1 ? "1 Anhang" : "\(n) Anhänge")
        }
        if !node.paperlessLinks.isEmpty { parts.append("\(node.paperlessLinks.count) Dok.") }
        return parts.joined(separator: " · ")
    }

    static func canCollapse(_ node: MindmapNode, isRoot: Bool) -> Bool {
        !((isRoot && !node.collapsed) || node.childIds.isEmpty)
    }
}

/// Shows one node at a time. `show` has to set everything a node can change, because the view is used again.
private final class OutlineRowView: NSView {
    private struct Content: Equatable {
        let node: MindmapNode
        let row: OutlineModel.Row
        let isRoot: Bool
        let isSelected: Bool
    }

    private weak var owner: OutlineView?
    private var content: Content?
    private var parts = OutlineRowLayout()

    private let collapseButton = CustomButton(
        icon: .collapse, iconSize: 11, tooltip: "Ein-/Ausklappen", style: .glassSubtle, cornerRadius: 7
    )
    private let dotView = NSView()
    private let checkboxView = OutlineCheckboxView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    /// Only made for rows that were below the pointer.
    private var hoverButtons: (add: CustomButton, delete: CustomButton)?

    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    /// The node below the pointer when the mouse button went down. The row can get another one before it goes up.
    private var pressedNodeId: String?

    /// The text box of the outline lies over the title meanwhile.
    var isEditing = false {
        didSet { titleLabel.isHidden = isEditing }
    }

    init(owner: OutlineView) {
        self.owner = owner
        super.init(frame: .zero)

        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        collapseButton.onClick = { [weak self] in self?.withNode { $0.toggleCollapse($1) } }
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        checkboxView.onToggle = { [weak self] in
            guard let self = self, self.pressedNodeId == self.content?.node.id else { return }
            self.withNode { $0.toggleTask($1) }
        }
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isSelectable = false
        badgeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badgeLabel.alignment = .right
        badgeLabel.isSelectable = false

        for view in [collapseButton, dotView, checkboxView, titleLabel, badgeLabel] { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override var isFlipped: Bool { true }

    private func withNode(_ action: (OutlineView, String) -> Void) {
        if let owner = owner, let nodeId = content?.node.id { action(owner, nodeId) }
    }

    func show(_ node: MindmapNode, row: OutlineModel.Row, isRoot: Bool, isSelected: Bool, isEditing: Bool) {
        if isEditing != self.isEditing { self.isEditing = isEditing }
        let new = Content(node: node, row: row, isRoot: isRoot, isSelected: isSelected)
        guard new != content else { return }
        content = new

        collapseButton.isHidden = !OutlineRowLayout.canCollapse(node, isRoot: isRoot)
        collapseButton.setIcon(node.collapsed ? .expand : .collapse)
        checkboxView.isHidden = node.task == nil
        checkboxView.isChecked = node.task?.checked == true

        let title = node.text.isEmpty ? "Neuer Knoten" : MathSupport.displayText(for: node.text)
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        let font = Self.titleFonts[min(row.depth, 2)]
        if titleLabel.font != font { titleLabel.font = font }
        let badge = OutlineRowLayout.badgeText(for: node, row: row)
        if badgeLabel.stringValue != badge { badgeLabel.stringValue = badge }

        updateHoverButtons()
        applyColors()
        needsLayout = true
    }

    private static let titleFonts = [
        NSFont.systemFont(ofSize: 15.5, weight: .bold),
        NSFont.systemFont(ofSize: 14, weight: .semibold),
        NSFont.systemFont(ofSize: 13.5, weight: .regular)
    ]

    /// Hiding also takes the look below the pointer away from the buttons, see `CustomButton.viewDidHide`.
    func empty() {
        setHovered(false)
        pressedNodeId = nil
        isEditing = false
        isHidden = true
        content = nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { needsLayout = true }
        super.setFrameSize(newSize)
    }

    override func layout() {
        super.layout()
        guard let content = content else { return }
        let new = OutlineRowLayout(node: content.node, row: content.row, isRoot: content.isRoot, width: bounds.width)
        if new != parts {
            parts = new
            collapseButton.frame = parts.collapseButton
            dotView.frame = parts.dot
            checkboxView.frame = parts.checkbox
            titleLabel.frame = parts.title
            badgeLabel.frame = parts.badge
        }
        hoverButtons?.add.frame = parts.addButton
        hoverButtons?.delete.frame = parts.deleteButton
    }

    // MARK: - Pointer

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
        guard !isHidden, let window = window, window.isKeyWindow else { return false }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(pointer) && visibleRect.contains(pointer)
    }

    func updateHover() { setHovered(isPointerInside) }

    override func mouseEntered(with event: NSEvent) { setHovered(!isHidden) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        updateHoverButtons()
        applyColors()
    }

    private func updateHoverButtons() {
        if isHovered && hoverButtons == nil {
            let add = CustomButton(icon: .plus, iconSize: 12, tooltip: "Kind anlegen", style: .glassSubtle, cornerRadius: 8)
            add.onClick = { [weak self] in self?.withNode { $0.addChild(to: $1) } }
            let delete = CustomButton(icon: .trash, iconSize: 12, tooltip: "Knoten löschen", style: .glassSubtle, cornerRadius: 8)
            delete.onClick = { [weak self] in self?.withNode { $0.deleteRow($1) } }
            addSubview(add)
            addSubview(delete)
            hoverButtons = (add, delete)
            needsLayout = true
        }
        hoverButtons?.add.isHidden = !isHovered
        hoverButtons?.delete.isHidden = !isHovered || content?.isRoot == true
    }

    /// The texts are only for looking at; a click on them belongs to the row.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === titleLabel || hit === badgeLabel ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        pressedNodeId = content?.node.id
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedNodeId = nil }
        guard let nodeId = content?.node.id, nodeId == pressedNodeId, !isEditing else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !collapseButton.isHidden && collapseButton.frame.contains(pt) { return }
        if !checkboxView.isHidden && checkboxView.frame.contains(pt) { return }
        if isHovered, parts.addButton.contains(pt) || (content?.isRoot == false && parts.deleteButton.contains(pt)) { return }

        if event.clickCount == 2 {
            owner?.beginEditing(nodeId: nodeId)
        } else {
            owner?.selectRow(nodeId)
        }
    }

    // MARK: - Colors

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        guard let content = content else { return }
        let palette = MindmapTheme.palette(for: effectiveAppearance)
        let branch = MindmapTheme.branchTokens(for: content.row.color ?? .slate, appearance: effectiveAppearance).line
        dotView.layer?.backgroundColor = (content.isRoot ? palette.nodeRootBg : branch).cgColor
        titleLabel.textColor = (content.node.text.isEmpty
            ? palette.textTertiary
            : (content.node.task?.checked == true ? palette.nodeTextDone : palette.text)).nsColor
        badgeLabel.textColor = palette.textSecondary.nsColor

        if content.isSelected {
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
            id: content?.node.id ?? "", title: titleLabel.stringValue, fontSize: titleLabel.font?.pointSize ?? 0,
            badge: badgeLabel.stringValue, isCheckboxShown: !checkboxView.isHidden, isChecked: checkboxView.isChecked,
            isCollapseShown: !collapseButton.isHidden, isExpandIcon: collapseButton.shownIcon == .expand,
            indent: collapseButton.frame.minX, dot: dotView.layer?.backgroundColor,
            background: layer?.backgroundColor, isHovered: isHovered
        )
    }
    func checkHover(_ isHovered: Bool) { setHovered(isHovered) }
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
    static func checkRowY(_ index: Int) -> CGFloat { 64 + CGFloat(index) * rowDistance }
    var checkScrollView: NSScrollView { scrollView }
    var checkInsets: NSEdgeInsets { contentInsets }
    var checkViewCount: Int { rowViews.count + freeRows.count }
    var checkRows: [OutlineSelfCheck.Row] { rowViews.values.map { $0.check } }
    func checkRowFrame(_ id: String) -> NSRect? { rowViews[id]?.frame }
    func checkHover(_ id: String?) { for (nodeId, row) in rowViews { row.checkHover(nodeId == id) } }
    func checkClick(_ id: String) { selectRow(id) }
    func checkPress(_ id: String) { _ = allSpokenRows.first { $0.nodeId == id }?.accessibilityPerformPress() }
    /// The row VoiceOver finds in the middle of a row on the screen.
    func checkSpokenId(at id: String) -> String? {
        let frame = screenFrame(of: id)
        return (docView.accessibilityHitTest(NSPoint(x: frame.midX, y: frame.midY)) as? OutlineRowElement)?.nodeId
    }
    var checkSpokenRows: [OutlineSelfCheck.SpokenRow] {
        (docView.accessibilityChildren() ?? []).compactMap { $0 as? OutlineRowElement }
            .map { OutlineSelfCheck.SpokenRow(label: $0.accessibilityLabel() ?? "", isSelected: $0.isAccessibilitySelected()) }
    }
}
#endif
