import AppKit
import MindmapCore

/// Main application window controller following DESIGN.md §7 (Catalina AppKit + max 5 NSVisualEffectView).
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSTextFieldDelegate,
                                  MindmapCanvasDelegate,
                                  SidebarViewDelegate,
                                  InspectorViewDelegate,
                                  FloatingToolbarDelegate {

    let state: AppState

    private let canvasView = MindmapCanvasView()
    private let topbarBackdrop = GlassBackdropView()
    private let leadingCapsule = TopbarCapsuleView()
    private let trailingCapsule = TopbarCapsuleView()
    private let sidebarView = SidebarView()
    private let inspectorView = InspectorView()
    private let bottomToolbar = FloatingToolbarView()
    private let toastView = ToastView()

    // Leading topbar controls
    private let sidebarToggleButton: GlassActionButton
    private let mapTitleField = NSTextField()
    private let saveStatusView = SaveStatusIndicatorView()

    // Trailing topbar controls
    private let undoButton: GlassActionButton
    private let redoButton: GlassActionButton
    private let themeButton: GlassActionButton
    private let helpButton: GlassActionButton
    private let inspectorToggleButton: GlassActionButton

    // Dynamic layout constraints
    private var leadingCapsuleLeftConstraint: NSLayoutConstraint?
    private var isInspectorVisible = false

    // Retained modal sheet controllers while presented
    private var activeConflictSheet: ConflictSheetController?
    private var activeSettingsSheet: ServerSettingsSheetController?
    private var activeShortcutsSheet: ShortcutsHelpSheetController?

    init(state: AppState) {
        self.state = state

        sidebarToggleButton = GlassActionButton(icon: .sidebar, tooltip: "Seitenleiste ein-/ausblenden (⌥⌘S)", target: nil, action: nil)
        undoButton = GlassActionButton(icon: .undo, tooltip: "Rückgängig (⌘Z)", target: nil, action: nil)
        redoButton = GlassActionButton(icon: .redo, tooltip: "Wiederholen (⇧⌘Z)", target: nil, action: nil)
        themeButton = GlassActionButton(icon: .themeAuto, tooltip: "Erscheinungsbild wählen", target: nil, action: nil)
        helpButton = GlassActionButton(icon: .help, tooltip: "Tastenkürzel (?)", target: nil, action: nil)
        inspectorToggleButton = GlassActionButton(icon: .inspector, tooltip: "Inspektor ein-/ausblenden (⌥⌘I)", target: nil, action: nil)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mindmap"
        window.minSize = NSSize(width: 900, height: 600)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.center()

        super.init(window: window)
        window.delegate = self

        setupUI()
        observeState()
        syncAllViews()

        DispatchQueue.main.async { [weak self] in
            self?.fitCanvasToVisibleArea()
            self?.updateTopbarBackdropCapsules()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: - Setup

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true

        canvasView.delegate = self
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        sidebarView.delegate = self
        sidebarView.isHidden = !state.isSidebarVisible
        sidebarView.translatesAutoresizingMaskIntoConstraints = false

        inspectorView.delegate = self
        inspectorView.isHidden = !isInspectorVisible
        inspectorView.translatesAutoresizingMaskIntoConstraints = false

        bottomToolbar.delegate = self
        bottomToolbar.translatesAutoresizingMaskIntoConstraints = false

        topbarBackdrop.translatesAutoresizingMaskIntoConstraints = false
        leadingCapsule.translatesAutoresizingMaskIntoConstraints = false
        trailingCapsule.translatesAutoresizingMaskIntoConstraints = false
        toastView.translatesAutoresizingMaskIntoConstraints = false

        // Z-order (bottom -> top): Canvas -> Topbar Backdrop -> Sidebar -> Topbar Capsules -> Bottom Toolbar -> Inspector -> Toast
        root.addSubview(canvasView)
        root.addSubview(topbarBackdrop)
        root.addSubview(sidebarView)
        root.addSubview(leadingCapsule)
        root.addSubview(trailingCapsule)
        root.addSubview(bottomToolbar)
        root.addSubview(inspectorView)
        root.addSubview(toastView)

        setupLeadingCapsule()
        setupTrailingCapsule()

        let gap = DesignMetrics.shellGap
        let leadingLeft = leadingCapsule.leadingAnchor.constraint(
            equalTo: root.leadingAnchor,
            constant: state.isSidebarVisible ? (gap + DesignMetrics.sidebarWidth + gap) : 82
        )
        leadingCapsuleLeftConstraint = leadingLeft

        NSLayoutConstraint.activate([
            canvasView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasView.topAnchor.constraint(equalTo: root.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            topbarBackdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topbarBackdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topbarBackdrop.topAnchor.constraint(equalTo: root.topAnchor),
            topbarBackdrop.heightAnchor.constraint(equalToConstant: 64),

            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: gap),
            sidebarView.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -gap),
            sidebarView.widthAnchor.constraint(equalToConstant: DesignMetrics.sidebarWidth),

            leadingLeft,
            leadingCapsule.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            leadingCapsule.heightAnchor.constraint(equalToConstant: DesignMetrics.topbarHeight),

            trailingCapsule.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
            trailingCapsule.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            trailingCapsule.heightAnchor.constraint(equalToConstant: DesignMetrics.topbarHeight),

            bottomToolbar.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            bottomToolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),

            inspectorView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
            inspectorView.topAnchor.constraint(equalTo: trailingCapsule.bottomAnchor, constant: gap),
            inspectorView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -gap),
            inspectorView.widthAnchor.constraint(equalToConstant: DesignMetrics.inspectorWidth),

            toastView.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            toastView.bottomAnchor.constraint(equalTo: bottomToolbar.topAnchor, constant: -10)
        ])
    }

    private func setupLeadingCapsule() {
        sidebarToggleButton.target = self
        sidebarToggleButton.action = #selector(toggleSidebar)
        sidebarToggleButton.cornerRadius = 13
        sidebarToggleButton.translatesAutoresizingMaskIntoConstraints = false

        mapTitleField.isBordered = false
        mapTitleField.isBezeled = false
        mapTitleField.drawsBackground = false
        mapTitleField.focusRingType = .none
        mapTitleField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        mapTitleField.lineBreakMode = .byTruncatingTail
        mapTitleField.delegate = self
        mapTitleField.translatesAutoresizingMaskIntoConstraints = false

        saveStatusView.onConflictClick = { [weak self] in
            if case .conflict(let details) = self?.state.saveStatus {
                self?.presentConflictSheet(details: details)
            }
        }

        leadingCapsule.addSubview(sidebarToggleButton)
        leadingCapsule.addSubview(mapTitleField)
        leadingCapsule.addSubview(saveStatusView)

        NSLayoutConstraint.activate([
            sidebarToggleButton.leadingAnchor.constraint(equalTo: leadingCapsule.leadingAnchor, constant: 4),
            sidebarToggleButton.centerYAnchor.constraint(equalTo: leadingCapsule.centerYAnchor),
            sidebarToggleButton.widthAnchor.constraint(equalToConstant: 26),
            sidebarToggleButton.heightAnchor.constraint(equalToConstant: 26),

            mapTitleField.leadingAnchor.constraint(equalTo: sidebarToggleButton.trailingAnchor, constant: 6),
            mapTitleField.centerYAnchor.constraint(equalTo: leadingCapsule.centerYAnchor),
            mapTitleField.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            mapTitleField.widthAnchor.constraint(lessThanOrEqualToConstant: 260),

            saveStatusView.leadingAnchor.constraint(equalTo: mapTitleField.trailingAnchor, constant: 12),
            saveStatusView.trailingAnchor.constraint(equalTo: leadingCapsule.trailingAnchor, constant: -12),
            saveStatusView.centerYAnchor.constraint(equalTo: leadingCapsule.centerYAnchor)
        ])
    }

    private func setupTrailingCapsule() {
        undoButton.target = self; undoButton.action = #selector(performUndo)
        redoButton.target = self; redoButton.action = #selector(performRedo)
        themeButton.target = self; themeButton.action = #selector(showThemeMenu(_:))
        helpButton.target = self; helpButton.action = #selector(showShortcutsHelp)
        inspectorToggleButton.target = self; inspectorToggleButton.action = #selector(toggleInspector)

        let buttons = [undoButton, redoButton, themeButton, helpButton, inspectorToggleButton]
        for btn in buttons {
            btn.cornerRadius = 13
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 26),
                btn.heightAnchor.constraint(equalToConstant: 26)
            ])
        }

        let stack = NSStackView(views: buttons)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false

        trailingCapsule.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: trailingCapsule.leadingAnchor, constant: 5),
            stack.trailingAnchor.constraint(equalTo: trailingCapsule.trailingAnchor, constant: -5),
            stack.centerYAnchor.constraint(equalTo: trailingCapsule.centerYAnchor)
        ])
    }

    private func observeState() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleStateDidChange),
            name: AppState.didChangeNotification,
            object: state
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleToastNotification(_:)),
            name: AppState.toastNotification,
            object: state
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleConflictNotification(_:)),
            name: AppState.conflictDetectedNotification,
            object: state
        )
    }

    // MARK: - Syncing Views

    @objc private func handleStateDidChange() {
        syncAllViews()
    }

    private func syncAllViews() {
        let doc = state.currentDocument
        let selId = state.selectedNodeId
        let selNode = selId.flatMap { doc.nodes[$0] }

        canvasView.update(document: doc, selectedNodeId: selId)
        sidebarView.update(
            maps: state.mapSummaries,
            trash: state.trashItems,
            selectedMapId: doc.id,
            modeLabel: state.modeDisplayLabel
        )
        inspectorView.update(document: doc, selectedNodeId: selId)
        bottomToolbar.update(
            zoom: canvasView.zoomScale,
            selectedNode: selNode,
            isRoot: selId == doc.rootId
        )

        if window?.firstResponder !== mapTitleField.currentEditor() {
            mapTitleField.stringValue = doc.title
        }
        let palette = MindmapTheme.palette(for: window?.contentView?.effectiveAppearance)
        mapTitleField.textColor = palette.textOnGlass.nsColor
        saveStatusView.update(status: state.saveStatus)

        undoButton.isEnabled = state.history.canUndo
        redoButton.isEnabled = state.history.canRedo
        inspectorToggleButton.setActive(isInspectorVisible)
        sidebarToggleButton.setActive(state.isSidebarVisible)

        switch state.appearanceMode {
        case .system: themeButton.setIcon(.themeAuto)
        case .light: themeButton.setIcon(.sun)
        case .dark: themeButton.setIcon(.moon)
        }

        window?.title = doc.title
        DispatchQueue.main.async { [weak self] in
            self?.updateTopbarBackdropCapsules()
        }
    }

    private func updateTopbarBackdropCapsules() {
        guard let root = window?.contentView else { return }
        root.layoutSubtreeIfNeeded()
        let leadFrame = topbarBackdrop.convert(leadingCapsule.bounds, from: leadingCapsule)
        let trailFrame = topbarBackdrop.convert(trailingCapsule.bounds, from: trailingCapsule)
        topbarBackdrop.setCapsules([leadFrame, trailFrame])
    }

    func windowDidResize(_ notification: Notification) {
        updateTopbarBackdropCapsules()
    }

    private func visibleCanvasInsets() -> NSEdgeInsets {
        let gap = DesignMetrics.shellGap
        let left: CGFloat = state.isSidebarVisible ? (DesignMetrics.sidebarWidth + gap * 2) : 20
        let right: CGFloat = isInspectorVisible ? (DesignMetrics.inspectorWidth + gap * 2) : 20
        return NSEdgeInsets(top: 60, left: left, bottom: 72, right: right)
    }

    // MARK: - Commands (called by Menu & Buttons)

    @objc func createNewMap() {
        state.createNewMap(title: "Neue Mindmap") { [weak self] doc in
            self?.fitCanvasToVisibleArea()
            self?.canvasView.beginInlineEditing(nodeId: doc.rootId)
        }
    }

    @objc func createQuickNote() {
        state.createQuickNote { [weak self] newId in
            self?.canvasView.beginInlineEditing(nodeId: newId)
        }
    }

    @objc func performUndo() {
        state.undo()
    }

    @objc func performRedo() {
        state.redo()
    }

    @objc func addChildToSelected() {
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        if let newId = state.addChild(to: target) {
            canvasView.beginInlineEditing(nodeId: newId)
        }
    }

    @objc func addSiblingToSelected() {
        guard let target = state.selectedNodeId else { return }
        if let newId = state.addSibling(of: target) {
            canvasView.beginInlineEditing(nodeId: newId)
        }
    }

    @objc func deleteSelectedNode() {
        guard let target = state.selectedNodeId else { return }
        state.deleteNode(target)
    }

    @objc func editSelectedNode() {
        guard let target = state.selectedNodeId else { return }
        canvasView.beginInlineEditing(nodeId: target)
    }

    @objc func toggleSelectedTaskChecked() {
        guard let target = state.selectedNodeId else { return }
        state.toggleTaskChecked(target)
    }

    @objc func toggleSelectedCollapse() {
        guard let target = state.selectedNodeId else { return }
        state.toggleCollapse(target)
    }

    @objc func startCrossLinkFromSelected() {
        guard let target = state.selectedNodeId else { return }
        canvasView.startCrossLinkMode(from: target)
        toastView.show(message: "Klicke auf den Zielknoten für die Querverbindung (Esc zum Abbrechen)")
    }

    @objc func toggleSidebar() {
        state.isSidebarVisible.toggle()
        sidebarView.isHidden = !state.isSidebarVisible
        let gap = DesignMetrics.shellGap
        leadingCapsuleLeftConstraint?.constant = state.isSidebarVisible
            ? (gap + DesignMetrics.sidebarWidth + gap)
            : 82
        sidebarToggleButton.setActive(state.isSidebarVisible)
        window?.contentView?.layoutSubtreeIfNeeded()
        updateTopbarBackdropCapsules()
    }

    @objc func toggleInspector() {
        isInspectorVisible.toggle()
        inspectorView.isHidden = !isInspectorVisible
        inspectorToggleButton.setActive(isInspectorVisible)
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    @objc func toggleGlassEffect() {
        GlassEnvironment.shared.isWanted.toggle()
        let msg = GlassEnvironment.shared.isWanted ? "Glas-Effekt aktiviert" : "Glas-Effekt deaktiviert"
        toastView.show(message: msg)
    }

    @objc func zoomInCanvas() { canvasView.zoomIn() }
    @objc func zoomOutCanvas() { canvasView.zoomOut() }
    @objc func resetZoomCanvas() { canvasView.resetZoom() }

    @objc func fitCanvasToVisibleArea() {
        canvasView.fitToBounds(insets: visibleCanvasInsets())
    }

    @objc func openServerSettings() {
        guard let win = window else { return }
        let sheet = ServerSettingsSheetController(state: state)
        activeSettingsSheet = sheet
        if let sheetWin = sheet.window {
            win.beginSheet(sheetWin) { [weak self] _ in
                self?.activeSettingsSheet = nil
            }
        }
    }

    @objc func showShortcutsHelp() {
        guard let win = window else { return }
        let sheet = ShortcutsHelpSheetController()
        activeShortcutsSheet = sheet
        if let sheetWin = sheet.window {
            win.beginSheet(sheetWin) { [weak self] _ in
                self?.activeShortcutsSheet = nil
            }
        }
    }

    @objc private func showThemeMenu(_ sender: NSButton) {
        let menu = NSMenu(title: "Erscheinungsbild")
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectThemeItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (state.appearanceMode == mode) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 6), in: sender)
    }

    @objc private func selectThemeItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) {
            state.setAppearanceMode(mode)
        }
    }

    private func presentConflictSheet(details: ConflictDetails) {
        guard let win = window, activeConflictSheet == nil else { return }
        let sheet = ConflictSheetController(localDoc: state.currentDocument, details: details) { [weak self] choice in
            self?.activeConflictSheet = nil
            if let resolution = choice {
                self?.state.resolveConflict(resolution, details: details)
            }
        }
        activeConflictSheet = sheet
        if let sheetWin = sheet.window {
            win.beginSheet(sheetWin, completionHandler: nil)
        }
    }

    @objc private func handleToastNotification(_ note: Notification) {
        guard let message = note.userInfo?["message"] as? String else { return }
        let actionTitle = note.userInfo?["actionTitle"] as? String
        let action = (note.userInfo?["action"] as? ToastAction)?.run
        toastView.show(message: message, actionTitle: actionTitle, action: action)
    }

    @objc private func handleConflictNotification(_ note: Notification) {
        guard let details = note.userInfo?["details"] as? ConflictDetails else { return }
        toastView.show(message: "Diese Mindmap wurde woanders geändert.", actionTitle: "Ansehen") { [weak self] in
            self?.presentConflictSheet(details: details)
        }
    }

    // MARK: - NSTextFieldDelegate (Map Title)

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === mapTitleField else { return }
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            state.renameCurrentMap(title: trimmed)
        } else {
            field.stringValue = state.currentDocument.title
        }
        window?.makeFirstResponder(canvasView)
    }

    // MARK: - MindmapCanvasDelegate

    func canvasDidSelectNode(_ nodeId: String?) { state.selectNode(nodeId) }
    func canvasDidChangeZoom(_ zoom: CGFloat) {
        let selNode = state.selectedNodeId.flatMap { state.currentDocument.nodes[$0] }
        bottomToolbar.update(zoom: zoom, selectedNode: selNode, isRoot: state.selectedNodeId == state.currentDocument.rootId)
    }
    func canvasDidAddChild(parentId: String) {
        if let newId = state.addChild(to: parentId) {
            canvasView.beginInlineEditing(nodeId: newId)
        }
    }
    func canvasDidAddSibling(siblingId: String, before: Bool) {
        if let newId = state.addSibling(of: siblingId, before: before) {
            canvasView.beginInlineEditing(nodeId: newId)
        }
    }
    func canvasDidRenameNode(_ nodeId: String, text: String) { state.renameNode(nodeId, text: text) }
    func canvasDidDeleteNode(_ nodeId: String) { state.deleteNode(nodeId) }
    func canvasDidMoveNode(_ nodeId: String, toParentId: String) {
        _ = state.moveNode(nodeId, toParentId: toParentId)
    }
    func canvasDidToggleCollapse(_ nodeId: String) { state.toggleCollapse(nodeId) }
    func canvasDidSetCollapsed(_ nodeId: String, collapsed: Bool) { state.setCollapsed(nodeId, collapsed: collapsed) }
    func canvasDidToggleTaskChecked(_ nodeId: String) { state.toggleTaskChecked(nodeId) }
    func canvasDidToggleNodeTask(_ nodeId: String) { state.toggleNodeTask(nodeId) }
    func canvasDidSetColor(_ nodeId: String, color: NodeColorId?) { state.setNodeColor(nodeId, color: color) }
    func canvasDidCreateCrossLink(from fromId: String, to toId: String) {
        state.addCrossLink(from: fromId, to: toId)
        toastView.show(message: "Querverbindung erstellt")
    }
    func canvasDidRequestStartCrossLink(from nodeId: String) {
        canvasView.startCrossLinkMode(from: nodeId)
        toastView.show(message: "Klicke auf den Zielknoten für die Querverbindung (Esc zum Abbrechen)")
    }
    func canvasDidCancelCrossLink() {
        toastView.hide()
    }
    func canvasDidRequestFit() { fitCanvasToVisibleArea() }
    func canvasDidRequestShortcutsHelp() { showShortcutsHelp() }

    // MARK: - SidebarViewDelegate

    func sidebarDidSelectMap(id: String) {
        state.openMap(id: id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.fitCanvasToVisibleArea()
        }
    }
    func sidebarDidRequestNewMap() { createNewMap() }
    func sidebarDidRequestDeleteMap(id: String) { state.moveMapToTrash(id: id) }
    func sidebarDidRequestRestoreTrash(id: String) { state.restoreTrashItem(id: id) }
    func sidebarDidRequestPermanentDeleteTrash(item: TrashItem) {
        guard let win = window else { return }
        let alert = NSAlert()
        alert.messageText = "Endgültig löschen?"
        alert.informativeText = "„\(item.title)“ und alle \(item.nodeCount) Knoten werden entfernt. Das lässt sich nicht rückgängig machen."
        alert.alertStyle = .warning
        // Cancel is first (focused) so Return never triggers permanent deletion accidentally (DESIGN.md §8.3).
        alert.addButton(withTitle: "Abbrechen")
        alert.addButton(withTitle: "Löschen")
        alert.beginSheetModal(for: win) { [weak self] response in
            if response == .alertSecondButtonReturn {
                self?.state.deleteTrashPermanently(id: item.id)
            }
        }
    }
    func sidebarDidRequestSettings() { openServerSettings() }

    // MARK: - InspectorViewDelegate

    func inspectorDidRenameNode(_ nodeId: String, text: String) { state.renameNode(nodeId, text: text) }
    func inspectorDidSetColor(_ nodeId: String, color: NodeColorId?) { state.setNodeColor(nodeId, color: color) }
    func inspectorDidToggleTask(_ nodeId: String) { state.toggleNodeTask(nodeId) }
    func inspectorDidToggleTaskChecked(_ nodeId: String) { state.toggleTaskChecked(nodeId) }
    func inspectorDidToggleCollapse(_ nodeId: String) { state.toggleCollapse(nodeId) }
    func inspectorDidUpdateNote(_ nodeId: String, note: String) { state.setNodeNote(nodeId, note: note) }
    func inspectorDidRequestAddCrossLink(from nodeId: String) { canvasDidRequestStartCrossLink(from: nodeId) }
    func inspectorDidRemoveCrossLink(id linkId: String) { state.removeCrossLink(id: linkId) }
    func inspectorDidClose() { toggleInspector() }

    // MARK: - FloatingToolbarDelegate

    func toolbarDidZoomOut() { zoomOutCanvas() }
    func toolbarDidResetZoom() { resetZoomCanvas() }
    func toolbarDidZoomIn() { zoomInCanvas() }
    func toolbarDidFit() { fitCanvasToVisibleArea() }
    func toolbarDidAddMainBranch() {
        if let newId = state.addChild(to: state.currentDocument.rootId) {
            canvasView.beginInlineEditing(nodeId: newId)
        }
    }
    func toolbarDidAddChild() { addChildToSelected() }
    func toolbarDidAddSibling() { addSiblingToSelected() }
    func toolbarDidEditNode() { editSelectedNode() }
    func toolbarDidToggleTaskChecked() { toggleSelectedTaskChecked() }
    func toolbarDidSelectColor(_ color: NodeColorId?) {
        guard let sel = state.selectedNodeId else { return }
        state.setNodeColor(sel, color: color)
    }
    func toolbarDidToggleCollapse() { toggleSelectedCollapse() }
    func toolbarDidStartCrossLink() { startCrossLinkFromSelected() }
    func toolbarDidDeleteNode() { deleteSelectedNode() }

    // MARK: - Headless Demo Screenshot Renderer (`--render-demo-screenshots <dir>`)

    func captureDemoScreenshots(to outputDirectory: URL, completion: @escaping (Bool) -> Void) {
        guard let win = window, let content = win.contentView else {
            completion(false)
            return
        }

        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            fputs("ERROR: Could not create screenshot directory: \(error)\n", stderr)
            completion(false)
            return
        }

        state.activateDemoModeForScreenshots()
        state.isSidebarVisible = true
        sidebarView.isHidden = false
        leadingCapsuleLeftConstraint?.constant = DesignMetrics.shellGap + DesignMetrics.sidebarWidth + DesignMetrics.shellGap
        isInspectorVisible = true
        inspectorView.isHidden = false
        win.setContentSize(NSSize(width: 1280, height: 800))
        win.orderFrontRegardless()

        var allOk = true

        func renderShot(name: String, appearance: NSAppearance.Name, next: @escaping () -> Void) {
            NSApp.appearance = NSAppearance(named: appearance)
            win.appearance = NSAppearance(named: appearance)
            syncAllViews()
            content.layoutSubtreeIfNeeded()
            fitCanvasToVisibleArea()
            updateTopbarBackdropCapsules()

            // Verify DESIGN.md §7.2 glass budget: max 5 NSVisualEffectView visible simultaneously
            let materialCount = GlassBudgetCheck.countVisibleMaterials(in: content)
            if materialCount > 5 {
                fputs("ERROR: Too many NSVisualEffectViews visible in \(name): \(materialCount) > 5\n", stderr)
                allOk = false
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                content.layoutSubtreeIfNeeded()
                let bounds = content.bounds
                guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else {
                    fputs("ERROR: Could not create bitmap rep for \(name)\n", stderr)
                    allOk = false
                    next()
                    return
                }
                content.cacheDisplay(in: bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    let target = outputDirectory.appendingPathComponent(name)
                    do {
                        try png.write(to: target, options: .atomic)
                    } catch {
                        fputs("ERROR: Failed writing \(name): \(error)\n", stderr)
                        allOk = false
                    }
                } else {
                    allOk = false
                }
                next()
            }
        }

        renderShot(name: "demo-light.png", appearance: .aqua) {
            renderShot(name: "demo-dark.png", appearance: .darkAqua) {
                completion(allOk)
            }
        }
    }
}
