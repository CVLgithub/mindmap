import AppKit
import MindmapCore

/// Main application window controller following DESIGN.md §7 (Catalina AppKit, custom controls, max 5 NSVisualEffectView).
final class MainWindowController: NSWindowController,
                                  NSWindowDelegate,
                                  NSTextFieldDelegate,
                                  MindmapCanvasDelegate,
                                  OutlineViewDelegate,
                                  SidebarViewDelegate,
                                  InspectorViewDelegate,
                                  FloatingToolbarDelegate {

    enum DisplayMode: String {
        case mindmap
        case outline
    }

    private enum WindowKeys {
        static let displayMode = "de.cvl.mindmap-mac.displayMode"
        static let inspectorVisible = "de.cvl.mindmap-mac.inspectorVisible"
        static let frameAutosaveName = "MainWindow"
    }

    let state: AppState

    private let canvasView = MindmapCanvasView()
    private let outlineView = OutlineView()
    private let topDragStrip = WindowDragView()
    private let topbarBackdrop = GlassBackdropView()
    private let leadingCapsule = TopbarCapsuleView()
    private let trailingCapsule = TopbarCapsuleView()
    private let sidebarView = SidebarView()
    private let inspectorView = InspectorView()
    private let bottomToolbar = FloatingToolbarView()
    private let toastView = ToastView()
    private let inMapSearchBar = InMapSearchBarView()
    private let placeholderView = MapPlaceholderView()

    // In-map search state (⌘F, S5-09)
    private var inMapSearchMatches: [String] = []
    private var inMapSearchIndex: Int = 0
    private var inMapSearchDebounce: DispatchWorkItem?
    /// The matches still belong to an earlier text.
    private var isInMapSearchOutdated = false
    /// Whether the current match has already been revealed on screen (F6-14).
    private var hasShownCurrentSearchMatch = false
    private var inMapSearchMapId: String?
    private var inMapSearchChangeCount: Int = -1
    /// Imports and exports on a dedicated 8 MB stack thread so deep trees never overflow 512 KB GCD stacks (F2-12).
    private let fileJobs = DispatchGroup()
    private static let fileWorker = LargeStackWorker()
    /// Exports currently in progress, including loading images or downloading a ZIP before writing (F2-09, A-2).
    private var activeExportCount = 0
    private var activeWorkObservers: [() -> Void] = []

    // Leading topbar controls
    private let mapTitleClipView = NSView()
    private let mapTitleField = NSTextField()
    private let saveStatusView = SaveStatusIndicatorView()

    // Trailing topbar controls
    private let modeMindmapButton: CustomButton
    private let modeOutlineButton: CustomButton
    private let searchButton: CustomButton
    private let historyButton: CustomButton
    private let undoButton: CustomButton
    private let redoButton: CustomButton
    private let themeButton: CustomButton
    private let helpButton: CustomButton
    private let inspectorToggleButton: CustomButton

    // Dynamic layout constraints
    private var sidebarWidthConstraint: NSLayoutConstraint?
    private var leadingCapsuleLeftConstraint: NSLayoutConstraint?
    private var mapTitleWidthConstraint: NSLayoutConstraint?
    private var bottomToolbarCenterXConstraint: NSLayoutConstraint?
    private var isInspectorVisible = false
    private var seenProblem: SeenProblem?
    private var lastAnnouncedSaveStatus: MapSaveStatus?
    /// Every map that comes on screen is fitted once.
    private var fittedMapId: String?
    /// The canvas is hidden behind the outline and has not seen the last changes.
    private var isCanvasOutdated = false
    private var topbarContent: TopbarContent?
    /// Text typed right after ⇧⌘N while the quick-notes map is still loading from the server (F6-02).
    private var pendingQuickNoteText: String?
    private var pendingQuickNoteTargetId: String?
    /// Stores typed text from open fields after a short pause without uploading or redrawing per keystroke (F2-06).
    private let openTextTimer = OpenTextDraftTimer()
    /// Where the images on the canvas came from.
    private var imageSource: AttachmentImages?
    private var checkTimer: Timer?
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var isInFullScreen = false
    private var displayMode: DisplayMode = .mindmap

    // Retained modal sheet controllers while presented
    private var activeConflictSheet: ConflictSheetController?
    private var activeSettingsSheet: ServerSettingsSheetController?
    private var activeShortcutsSheet: ShortcutsHelpSheetController?
    private var activeConfirmSheet: ConfirmDialogController?
    private var activeDecisionSheet: DecisionSheetController?
    private var activeSketchSheet: SketchSheetController?
    private var activeLightboxSheet: AttachmentLightboxSheetController?
    private var activePaperlessSheet: PaperlessSearchSheetController?
    private var activeGlobalSearchSheet: GlobalSearchSheetController?
    private var activeHistorySheet: HistorySheetController?
    private var activeSheetController: NSWindowController?

    init(state: AppState) {
        self.state = state

        modeMindmapButton = CustomButton(icon: .mindmap, iconSize: 13, title: "Mindmap", tooltip: "Mindmap-Ansicht", style: .glassSubtle, cornerRadius: 13)
        modeOutlineButton = CustomButton(icon: .outline, iconSize: 13, title: "Gliederung", tooltip: "Gliederungsansicht (⌥⌘O)", style: .glassSubtle, cornerRadius: 13)
        searchButton = CustomButton(icon: .search, tooltip: "In allen Mindmaps suchen (⌘K)", style: .glassSubtle, cornerRadius: 13)
        historyButton = CustomButton(icon: .history, tooltip: "Verlauf", style: .glassSubtle, cornerRadius: 13)
        undoButton = CustomButton(icon: .undo, tooltip: "Rückgängig (⌘Z)", style: .glassSubtle, cornerRadius: 13)
        redoButton = CustomButton(icon: .redo, tooltip: "Wiederholen (⇧⌘Z)", style: .glassSubtle, cornerRadius: 13)
        themeButton = CustomButton(icon: .themeAuto, tooltip: "Erscheinungsbild wählen", style: .glassSubtle, cornerRadius: 13)
        helpButton = CustomButton(icon: .help, tooltip: "Tastenkürzel (?)", style: .glassSubtle, cornerRadius: 13)
        inspectorToggleButton = CustomButton(icon: .inspector, tooltip: "Details ein-/ausblenden (⌥⌘I)", style: .glassSubtle, cornerRadius: 13)

        let isHeadlessRun = CommandLine.arguments.contains("--render-demo-screenshots")
            || CommandLine.arguments.contains("--run-benchmarks")
        if !isHeadlessRun {
            if let rawMode = UserDefaults.standard.string(forKey: WindowKeys.displayMode),
               let savedMode = DisplayMode(rawValue: rawMode) {
                self.displayMode = savedMode
            }
            self.isInspectorVisible = UserDefaults.standard.bool(forKey: WindowKeys.inspectorVisible)
        }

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
        window.hideSystemButtons(true)
        if !isHeadlessRun {
            let hadSavedFrame = UserDefaults.standard.string(forKey: "NSWindow Frame \(WindowKeys.frameAutosaveName)") != nil
            window.setFrameAutosaveName(WindowKeys.frameAutosaveName)
            if !hadSavedFrame {
                window.center()
            }
        } else {
            window.center()
        }

        super.init(window: window)
        window.delegate = self

        setupUI()
        observeState()
        watchForChanges()
        watchMemory()
        state.willReplaceDocument = { [weak self] in
            guard let self = self, self.isEditingMapText else { return }
            self.commitPendingEdits()
        }
        state.isBusyWithMap = { [weak self] in
            guard let self = self else { return false }
            return self.isEditingMapText || self.window?.attachedSheet != nil
        }
        state.openSettings = { [weak self] in self?.openServerSettings() }
        syncAllViews()

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.canvasView.applyInitialView(insets: self.visibleCanvasInsets())
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: - Setup

    private func setupUI() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true

        canvasView.delegate = self
        canvasView.onPendingKey = { [weak self] event in self?.handlePendingSwitchKey(event) ?? false }
        canvasView.assetImageProvider = { [weak self] mapId, att in
            self?.state.images.image(mapId: mapId, attachment: att)
        }
        canvasView.translatesAutoresizingMaskIntoConstraints = false

        outlineView.delegate = self
        outlineView.onPendingKey = { [weak self] event in self?.handlePendingSwitchKey(event) ?? false }
        outlineView.isHidden = true
        outlineView.translatesAutoresizingMaskIntoConstraints = false

        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        topDragStrip.translatesAutoresizingMaskIntoConstraints = false

        sidebarView.delegate = self
        sidebarView.setCollapsed(!state.isSidebarVisible, animated: false)
        sidebarView.translatesAutoresizingMaskIntoConstraints = false

        inspectorView.delegate = self
        inspectorView.isHidden = !isInspectorVisible
        inspectorView.translatesAutoresizingMaskIntoConstraints = false

        bottomToolbar.delegate = self
        bottomToolbar.translatesAutoresizingMaskIntoConstraints = false

        inMapSearchBar.translatesAutoresizingMaskIntoConstraints = false
        inMapSearchBar.onQueryChange = { [weak self] q in self?.handleInMapSearchQueryChanged(q) }
        inMapSearchBar.onNext = { [weak self] in self?.findNextInMap() }
        inMapSearchBar.onPrevious = { [weak self] in self?.findPreviousInMap() }
        inMapSearchBar.onClose = { [weak self] in self?.closeInMapSearch() }

        topbarBackdrop.translatesAutoresizingMaskIntoConstraints = false
        leadingCapsule.translatesAutoresizingMaskIntoConstraints = false
        trailingCapsule.translatesAutoresizingMaskIntoConstraints = false
        toastView.translatesAutoresizingMaskIntoConstraints = false

        // Z-order: Canvas & Outline -> Top Drag Strip -> Topbar Backdrop -> Sidebar -> Topbar Capsules -> Bottom Toolbar -> Inspector -> Toast
        root.addSubview(canvasView)
        root.addSubview(outlineView)
        root.addSubview(placeholderView)
        root.addSubview(topDragStrip)
        root.addSubview(topbarBackdrop)
        root.addSubview(sidebarView)
        root.addSubview(leadingCapsule)
        root.addSubview(trailingCapsule)
        root.addSubview(bottomToolbar)
        root.addSubview(inspectorView)
        root.addSubview(inMapSearchBar)
        root.addSubview(toastView)

        setupLeadingCapsule()
        setupTrailingCapsule()

        let gap = DesignMetrics.shellGap
        let sidebarW = sidebarView.widthAnchor.constraint(equalToConstant: currentSidebarWidth())
        sidebarWidthConstraint = sidebarW

        let leadingLeft = leadingCapsule.leadingAnchor.constraint(
            equalTo: root.leadingAnchor,
            constant: leadingCapsuleLeftOffset()
        )
        leadingCapsuleLeftConstraint = leadingLeft

        let toolbarCenterX = bottomToolbar.centerXAnchor.constraint(
            equalTo: root.leadingAnchor,
            constant: CGFloat(CameraMath.toolbarCenterX(
                windowWidth: Double(root.bounds.width),
                toolbarWidth: 470,
                sidebarOccupiedWidth: Double(gap + currentSidebarWidth())
            ))
        )
        bottomToolbarCenterXConstraint = toolbarCenterX

        NSLayoutConstraint.activate([
            canvasView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvasView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvasView.topAnchor.constraint(equalTo: root.topAnchor),
            canvasView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            outlineView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            outlineView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            outlineView.topAnchor.constraint(equalTo: root.topAnchor),
            outlineView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            placeholderView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            placeholderView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            placeholderView.topAnchor.constraint(equalTo: root.topAnchor),
            placeholderView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            topDragStrip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topDragStrip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topDragStrip.topAnchor.constraint(equalTo: root.topAnchor),
            topDragStrip.heightAnchor.constraint(equalToConstant: 44),

            topbarBackdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topbarBackdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topbarBackdrop.topAnchor.constraint(equalTo: root.topAnchor),
            topbarBackdrop.heightAnchor.constraint(equalToConstant: 64),

            sidebarView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: gap),
            sidebarView.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            sidebarView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -gap),
            sidebarW,

            leadingLeft,
            leadingCapsule.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            leadingCapsule.heightAnchor.constraint(equalToConstant: DesignMetrics.topbarHeight),
            leadingCapsule.trailingAnchor.constraint(lessThanOrEqualTo: trailingCapsule.leadingAnchor, constant: -12),

            trailingCapsule.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
            trailingCapsule.topAnchor.constraint(equalTo: root.topAnchor, constant: gap),
            trailingCapsule.heightAnchor.constraint(equalToConstant: DesignMetrics.topbarHeight),

            toolbarCenterX,
            bottomToolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),

            inspectorView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
            inspectorView.topAnchor.constraint(equalTo: trailingCapsule.bottomAnchor, constant: gap),
            inspectorView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -64),
            inspectorView.widthAnchor.constraint(equalToConstant: DesignMetrics.inspectorWidth),

            inMapSearchBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -gap),
            inMapSearchBar.topAnchor.constraint(equalTo: trailingCapsule.bottomAnchor, constant: 8),

            toastView.centerXAnchor.constraint(equalTo: bottomToolbar.centerXAnchor),
            toastView.bottomAnchor.constraint(equalTo: bottomToolbar.topAnchor, constant: -10)
        ])

        updateWindowButtonPlacement()
        canvasView.updateOverlaySafeInsets(canvasOverlayInsets(), animated: false)
    }

    private func currentSidebarWidth() -> CGFloat {
        state.isSidebarVisible ? DesignMetrics.sidebarWidth : DesignMetrics.sidebarCollapsedWidth
    }

    private func leadingCapsuleLeftOffset() -> CGFloat {
        let gap = DesignMetrics.shellGap
        return gap + currentSidebarWidth() + gap
    }

    private func canvasOverlayInsets() -> NSEdgeInsets {
        let gap = DesignMetrics.shellGap
        let left = gap + currentSidebarWidth() + 12
        let right = isInspectorVisible ? (gap + DesignMetrics.inspectorWidth + 12) : 16
        return NSEdgeInsets(top: 56, left: left, bottom: 72, right: right)
    }

    private func updateWindowButtonPlacement() {
        window?.hideSystemButtons(!isInFullScreen)
        sidebarView.showsWindowButtons = !isInFullScreen
        sidebarWidthConstraint?.constant = currentSidebarWidth()
        leadingCapsuleLeftConstraint?.constant = leadingCapsuleLeftOffset()
    }

    private func setupLeadingCapsule() {
        mapTitleField.isBordered = false
        mapTitleField.isBezeled = false
        mapTitleField.drawsBackground = false
        mapTitleField.focusRingType = .none
        mapTitleField.textColor = MindmapTheme.textOnGlass
        mapTitleField.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        mapTitleField.lineBreakMode = .byTruncatingTail
        mapTitleField.usesSingleLineMode = true
        mapTitleField.cell?.allowsUndo = true
        mapTitleField.delegate = self
        mapTitleField.wantsLayer = true
        mapTitleField.layer?.masksToBounds = true
        mapTitleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mapTitleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        mapTitleField.translatesAutoresizingMaskIntoConstraints = false

        mapTitleClipView.wantsLayer = true
        mapTitleClipView.layer?.masksToBounds = true
        mapTitleClipView.translatesAutoresizingMaskIntoConstraints = false
        mapTitleClipView.addSubview(mapTitleField)

        saveStatusView.wantsLayer = true
        saveStatusView.onClick = { [weak self] in self?.presentDecision() }

        // An editable text field has no intrinsic width, so the title sets it (between 80 and 320 pt),
        // with low compression resistance so the trailing capsule never gets squeezed.
        let titleWidth = mapTitleField.widthAnchor.constraint(equalToConstant: 120)
        titleWidth.priority = .defaultLow
        titleWidth.isActive = true
        mapTitleWidthConstraint = titleWidth

        leadingCapsule.addSubview(mapTitleClipView)
        leadingCapsule.addSubview(saveStatusView)

        NSLayoutConstraint.activate([
            mapTitleClipView.leadingAnchor.constraint(equalTo: leadingCapsule.leadingAnchor, constant: 14),
            mapTitleClipView.topAnchor.constraint(equalTo: leadingCapsule.topAnchor),
            mapTitleClipView.bottomAnchor.constraint(equalTo: leadingCapsule.bottomAnchor),

            mapTitleField.leadingAnchor.constraint(equalTo: mapTitleClipView.leadingAnchor),
            mapTitleField.trailingAnchor.constraint(equalTo: mapTitleClipView.trailingAnchor),
            mapTitleField.centerYAnchor.constraint(equalTo: mapTitleClipView.centerYAnchor),
            mapTitleField.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            mapTitleField.widthAnchor.constraint(lessThanOrEqualToConstant: 320),

            saveStatusView.leadingAnchor.constraint(equalTo: mapTitleClipView.trailingAnchor, constant: 10),
            saveStatusView.trailingAnchor.constraint(equalTo: leadingCapsule.trailingAnchor, constant: -12),
            saveStatusView.topAnchor.constraint(equalTo: leadingCapsule.topAnchor),
            saveStatusView.bottomAnchor.constraint(equalTo: leadingCapsule.bottomAnchor)
        ])
    }

    /// Title and status share what the capsule on the right leaves over.
    private func updateStatusRoom() {
        let titleAndMargins: CGFloat = 100 + 14 + 10 + 12
        let room = trailingCapsule.frame.minX - 12 - leadingCapsuleLeftOffset() - titleAndMargins
        saveStatusView.showsText = room >= saveStatusView.textWidth
    }

    private func setupTrailingCapsule() {
        modeMindmapButton.horizontalPadding = 8
        modeMindmapButton.onClick = { [weak self] in self?.setDisplayMode(.mindmap) }
        modeOutlineButton.horizontalPadding = 8
        modeOutlineButton.onClick = { [weak self] in self?.setDisplayMode(.outline) }

        searchButton.onClick = { [weak self] in self?.openGlobalSearch() }
        historyButton.onClick = { [weak self] in self?.openHistorySheet() }
        undoButton.onClick = { [weak self] in
            // The buttons always mean the map. Text that is still open becomes the last step.
            self?.commitPendingEdits()
            self?.state.undo()
            self?.revealSelectedNodeIfNeeded()
        }
        redoButton.onClick = { [weak self] in
            self?.commitPendingEdits()
            self?.state.redo()
            self?.revealSelectedNodeIfNeeded()
        }
        themeButton.onClick = { [weak self] in self?.showThemeMenu() }
        helpButton.onClick = { [weak self] in self?.showShortcutsHelp() }
        inspectorToggleButton.onClick = { [weak self] in self?.toggleInspector() }

        for btn in [modeMindmapButton, modeOutlineButton] {
            btn.setContentCompressionResistancePriority(.required, for: .horizontal)
            btn.setContentHuggingPriority(.required, for: .horizontal)
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 26).isActive = true
        }
        trailingCapsule.setContentCompressionResistancePriority(.required, for: .horizontal)

        let iconButtons = [searchButton, historyButton, undoButton, redoButton, themeButton, helpButton, inspectorToggleButton]
        for btn in iconButtons {
            btn.fixedSize = NSSize(width: 26, height: 26)
            btn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                btn.widthAnchor.constraint(equalToConstant: 26),
                btn.heightAnchor.constraint(equalToConstant: 26)
            ])
        }

        let allItems: [NSView] = [modeMindmapButton, modeOutlineButton] + iconButtons
        let stack = NSStackView(views: allItems)
        stack.orientation = .horizontal
        stack.spacing = 3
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
            selector: #selector(handleSaveStatusDidChange),
            name: AppState.saveStatusNotification,
            object: state
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleToastNotification(_:)),
            name: AppState.toastNotification,
            object: state
        )
    }

    /// The server is asked when the user comes back to the app, after sleep and once a minute.
    private func watchForChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReturn),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleResign),
            name: NSApplication.willResignActiveNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleLeaving),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        if NSApp.isActive { startChecking() }
    }

    /// Once a minute, but only while the app is in front: in the background, a timer would only wake up the
    /// processor, and coming back asks the server anyway.
    private func startChecking() {
        guard checkTimer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            // The saver repeats failed attempts itself.
            self?.state.checkServer(resending: false)
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        checkTimer = timer
    }

    private func stopChecking() {
        checkTimer?.invalidate()
        checkTimer = nil
    }

    @objc private func handleReturn() {
        startChecking()
        state.checkServer()
    }

    @objc private func handleResign() {
        stopChecking()
        handleLeaving()
    }

    @objc private func handleLeaving() {
        openTextTimer.saveNow()
        state.leaveForeground()
    }

    private func scheduleOpenNodeDraft(nodeId: String, text: String) {
        openTextTimer.later(field: "node:\(nodeId)") { [weak self] in
            self?.state.stageOpenNodeText(nodeId: nodeId, text: text)
        }
    }

    private func scheduleOpenTitleDraft(_ text: String) {
        openTextTimer.later(field: "title") { [weak self] in
            self?.state.stageOpenMapTitle(text)
        }
    }

    private func clearOpenTextDraft() {
        openTextTimer.cancel()
        state.clearOpenTextDraft()
    }

    /// The network needs a moment after sleep.
    @objc private func handleWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.state.checkServer() }
    }

    /// The system asks all apps to give back what they can do without.
    private func watchMemory() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.releaseMemory() }
        source.activate()
        memoryPressure = source
    }

    func releaseMemory() {
        state.releaseMemory()
        canvasView.releaseMemory()
        MemoryRelief.shared.plan()
    }

    // MARK: - Window Delegate

    func windowDidResize(_ notification: Notification) {
        updateToolbarPlacement()
        updateTopbarBackdropCapsules()
    }

    private func updateToolbarPlacement() {
        guard let root = window?.contentView else { return }
        let toolbarW = max(470.0, Double(bottomToolbar.fittingSize.width))
        let occupied = Double(DesignMetrics.shellGap + currentSidebarWidth())
        bottomToolbarCenterXConstraint?.constant = CGFloat(
            CameraMath.toolbarCenterX(
                windowWidth: Double(root.bounds.width),
                toolbarWidth: toolbarW,
                sidebarOccupiedWidth: occupied
            )
        )
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        isInFullScreen = true
        updateWindowButtonPlacement()
        updateTopbarBackdropCapsules()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        isInFullScreen = false
        updateWindowButtonPlacement()
        updateTopbarBackdropCapsules()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        isInFullScreen = false
        updateWindowButtonPlacement()
        updateTopbarBackdropCapsules()
    }

    // MARK: - Syncing Views

    @objc private func handleStateDidChange() {
        syncAllViews()
        notifyActiveWorkChanged()
    }

    private func beginExportJob() -> () -> Void {
        activeExportCount += 1
        var finished = false
        return { [weak self] in
            guard !finished else { return }
            finished = true
            guard let self = self else { return }
            self.activeExportCount = max(0, self.activeExportCount - 1)
            self.notifyActiveWorkChanged()
        }
    }

    private func notifyActiveWorkChanged() {
        guard !activeWorkObservers.isEmpty else { return }
        let observers = activeWorkObservers
        for observer in observers { observer() }
    }

    /// Much more frequent than other changes, and nothing else on screen depends on it.
    @objc private func handleSaveStatusDidChange() {
        saveStatusView.update(status: state.saveStatus)
        updateNotice()
        announceSaveStatusIfMeaningful()
    }

    /// Announces only meaningful save-status changes to VoiceOver (never routine "Gespeichert", S7-04).
    private func announceSaveStatusIfMeaningful() {
        guard case .server(let current, _, _) = state.saveStatus else {
            lastAnnouncedSaveStatus = nil
            return
        }
        let previous = lastAnnouncedSaveStatus
        lastAnnouncedSaveStatus = current
        guard previous != current else { return }

        let announcement: String?
        switch current {
        case .offline:
            announcement = "Offline gespeichert"
        case .conflict:
            announcement = "Konflikt"
        case .saved where previous == .offline || previous == .retrying || previous == .disconnected:
            announcement = "Wieder verbunden"
        default:
            announcement = nil
        }

        if let text = announcement, let win = window {
            NSAccessibility.post(
                element: win,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue
                ]
            )
        }
    }

    private func syncAllViews() {
        let doc = state.currentDocument
        let selId = state.selectedNodeId
        let selNode = selId.flatMap { doc.nodes[$0] }

        // Another map is taken over at once, because it ends whatever was being done in the old one.
        if displayMode == .mindmap || canvasView.document.id != doc.id {
            updateCanvas()
        } else {
            isCanvasOutdated = true
        }
        updateOutlineIfVisible()
        updateSidebarIfVisible()
        updateInspectorIfVisible()
        let selLink = state.selectedLinkId.flatMap { id in doc.crossLinks.first(where: { $0.id == id }) }
        bottomToolbar.update(
            zoom: canvasView.zoomScale,
            selectedNode: selNode,
            isRoot: selId == doc.rootId,
            hasManualPositions: state.hasManualPositions,
            selectedLink: selLink
        )

        if window?.firstResponder !== mapTitleField.currentEditor(), mapTitleField.stringValue != doc.title {
            mapTitleField.stringValue = doc.title
        }
        saveStatusView.update(status: state.saveStatus)
        updateNotice()
        toastView.dropOutdated()

        modeMindmapButton.isActive = (displayMode == .mindmap)
        modeOutlineButton.isActive = (displayMode == .outline)
        let isMapOpen = state.isMapOpen
        let isAwaitingSwitch = state.openingMapId != nil
        canvasView.isAwaitingMapSwitch = isAwaitingSwitch
        outlineView.isAwaitingMapSwitch = isAwaitingSwitch
        if let targetId = pendingQuickNoteTargetId,
           state.openingMapId != targetId,
           state.currentDocument.id != targetId {
            pendingQuickNoteText = nil
            pendingQuickNoteTargetId = nil
        }
        canvasView.isHidden = displayMode != .mindmap || !isMapOpen
        outlineView.isHidden = displayMode != .outline || !isMapOpen
        bottomToolbar.isHidden = displayMode != .mindmap || !isMapOpen
        inspectorView.isHidden = !isInspectorVisible || !isMapOpen
        inspectorToggleButton.isActive = isInspectorVisible && isMapOpen
        saveStatusView.isHidden = !isMapOpen
        mapTitleField.isEditable = isMapOpen && !isAwaitingSwitch
        for button in [modeMindmapButton, modeOutlineButton, historyButton, inspectorToggleButton] {
            button.isEnabled = isMapOpen
        }
        updatePlaceholder()
        if isMapOpen, doc.id != fittedMapId { canvasView.applyInitialView(insets: visibleCanvasInsets()) }
        let openMapId = isMapOpen ? doc.id : nil
        if fittedMapId != nil, fittedMapId != openMapId { MemoryRelief.shared.plan() }
        fittedMapId = openMapId

        undoButton.isEnabled = state.history.canUndo
        redoButton.isEnabled = state.history.canRedo
        if let name = state.history.undoActionName {
            undoButton.toolTip = "Rückgängig: \(name) (⌘Z)"
        } else {
            undoButton.toolTip = "Rückgängig (⌘Z)"
        }
        if let name = state.history.redoActionName {
            redoButton.toolTip = "Wiederholen: \(name) (⇧⌘Z)"
        } else {
            redoButton.toolTip = "Wiederholen (⇧⌘Z)"
        }

        switch state.appearanceMode {
        case .system: themeButton.setIcon(.themeAuto)
        case .light: themeButton.setIcon(.sun)
        case .dark: themeButton.setIcon(.moon)
        }

        if window?.title != doc.title { window?.title = doc.title }
        if !inMapSearchBar.isHidden,
           inMapSearchMapId != doc.id || inMapSearchChangeCount != state.changeCount {
            updateInMapSearchResults(jump: false, preserveCurrentMatch: inMapSearchMapId == doc.id)
        }
        updateTopbarIfNeeded()
    }

    /// What decides about the widths in the bar at the top.
    private struct TopbarContent: Equatable {
        let title: String
        let isMapOpen: Bool
        let isSidebarVisible: Bool
        let statusWidth: CGFloat
        let windowWidth: CGFloat
    }

    /// Lays out the whole window twice, so it must not happen on every click and every arrow key.
    private func updateTopbarIfNeeded() {
        let content = TopbarContent(
            title: state.currentDocument.title,
            isMapOpen: state.isMapOpen,
            isSidebarVisible: state.isSidebarVisible,
            statusWidth: saveStatusView.textWidth,
            windowWidth: window?.contentView?.bounds.width ?? 0
        )
        guard content != topbarContent else { return }
        if content.title != topbarContent?.title, let font = mapTitleField.font {
            let width = (content.title as NSString).size(withAttributes: [.font: font]).width
            mapTitleWidthConstraint?.constant = ceil(width) + 8
        }
        topbarContent = content
        DispatchQueue.main.async { [weak self] in
            self?.updateTopbarBackdropCapsules()
        }
    }

    // Views that are hidden are not updated. Whoever shows one has to update it first.

    private func updateCanvas() {
        isCanvasOutdated = false
        if imageSource !== state.images {
            imageSource = state.images
            canvasView.forgetImages()
        }
        canvasView.update(
            document: state.currentDocument,
            selectedNodeId: state.selectedNodeId,
            selectedLinkId: state.selectedLinkId
        )
    }

    /// For everything that uses the canvas while the outline may be on screen.
    private var currentCanvas: MindmapCanvasView {
        if isCanvasOutdated { updateCanvas() }
        return canvasView
    }

    private func updateSidebarIfVisible() {
        sidebarView.update(
            maps: state.mapSummaries,
            openedMapIds: state.openedMapIds,
            mapsState: state.hasMapList ? .loaded : (state.listProblem == nil && state.hasValidAddress ? .loading : .failed),
            unavailableIds: state.unavailableMapIds,
            trash: state.trashItems,
            trashState: state.trashProblem == nil ? .loaded : .failed,
            selectedMapId: state.openingMapId ?? state.currentDocument.id,
            modeLabel: state.modeDisplayLabel
        )
    }

    private func updateInspectorIfVisible() {
        guard isInspectorVisible else { return }
        let selected = state.selectedNodeId
        let isUploading = selected.map { (state.uploadingNodeCounts[$0] ?? 0) > 0 } ?? false
        inspectorView.update(document: state.currentDocument, selectedNodeId: selected, isUploadingImage: isUploading)
    }

    private func updatePlaceholder() {
        switch state.placeholder {
        case nil:
            placeholderView.hide()
        case .loading?:
            placeholderView.showLoadingText()
        case .problem(let text)?:
            placeholderView.show(
                text: text,
                buttonTitle: state.hasValidAddress ? "Erneut versuchen" : "Einstellungen",
                action: { [weak self] in self?.state.retryLoading() }
            )
        case .gone?:
            placeholderView.show(
                text: "Diese Mindmap gibt es nicht mehr. Vielleicht liegt sie im Papierkorb.",
                buttonTitle: "Papierkorb öffnen",
                action: { [weak self] in self?.showTrash() }
            )
        }
    }

    private func showTrash() {
        sidebarView.showTrash()
        // Loads the trash as well, so it is only asked for once.
        if !state.isSidebarVisible { toggleSidebar() }
    }

    /// A hidden outline is only refreshed once it is shown.
    private func updateOutlineIfVisible() {
        guard displayMode == .outline else { return }
        outlineView.update(document: state.currentDocument, selectedNodeId: state.selectedNodeId, insets: visibleCanvasInsets())
    }

    private func updateTopbarBackdropCapsules() {
        guard let root = window?.contentView else { return }
        updateToolbarPlacement()
        root.layoutSubtreeIfNeeded()
        updateStatusRoom()
        root.layoutSubtreeIfNeeded()
        let leading = [topbarBackdrop.convert(leadingCapsule.bounds, from: leadingCapsule)]
        let trailing = [topbarBackdrop.convert(trailingCapsule.bounds, from: trailingCapsule)]
        topbarBackdrop.setCapsules(leading: leading, trailing: trailing)
    }

    private func visibleCanvasInsets() -> NSEdgeInsets {
        let gap = DesignMetrics.shellGap
        let left: CGFloat = currentSidebarWidth() + gap * 2 + 16
        let right: CGFloat = isInspectorVisible ? (DesignMetrics.inspectorWidth + gap * 2 + 16) : 32
        return NSEdgeInsets(top: 64, left: left, bottom: 76, right: right)
    }

    // MARK: - Commands

    /// Takes over text that is still being typed, wherever that is. Comes first in every command.
    private func commitPendingEdits() {
        window?.makeFirstResponder(displayMode == .mindmap ? canvasView : outlineView)
    }

    /// True while the keyboard is in a text of the open map, not in the search of the sidebar or ⌘F bar.
    private var isEditingMapText: Bool {
        guard let editor = window?.firstResponder as? NSTextView, editor.isEditable else { return false }
        return !editor.isDescendant(of: sidebarView) && !editor.isDescendant(of: inMapSearchBar)
    }

    // MARK: - Quitting

    /// Closing the only window means quitting. That way a question can still be asked in this window.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    /// Dismisses a non-blocking sheet (such as Settings after clicking "Jetzt suchen") before showing a quit prompt,
    /// so `applicationShouldTerminate` (.terminateLater) never queues invisibly behind it during a Sparkle relaunch.
    private func dismissNonBlockingSheetBeforeQuitPrompt() {
        guard activeConfirmSheet == nil, activeDecisionSheet == nil,
              let sheet = window?.attachedSheet as? CustomDialogPanel else { return }
        sheet.onCancel?()
    }

    /// Calls `completion` right away if there is nothing to wait for.
    func prepareToQuit(completion: @escaping (_ mayQuit: Bool) -> Void) {
        if let sketch = activeSketchSheet, sketch.hasChanges {
            sketch.askToClose()
            completion(false)
            return
        }
        commitPendingEdits()
        if !state.changedDemoMaps.isEmpty {
            dismissNonBlockingSheetBeforeQuitPrompt()
            offerDemoExport(when: "Beim Beenden") { [weak self] mayLeave in
                guard let self = self, mayLeave else { return completion(false) }
                self.finishAndQuit(completion: completion)
            }
            return
        }
        finishAndQuit(completion: completion)
    }

    private func finishAndQuit(completion: @escaping (_ mayQuit: Bool) -> Void) {
        if state.activeUploadCount > 0 || activeExportCount > 0 {
            waitBrieflyForActiveWork(completion: completion)
            return
        }
        if !isInFullScreen { window?.orderOut(nil) }
        // Wait at most 2 s for remaining background file jobs so macOS shutdown never hangs forever (F2-09, A-2).
        if fileJobs.wait(timeout: .now()) != .success {
            var done = false
            let proceed = { [weak self] in
                guard !done else { return }
                done = true
                self?.finishServerBeforeQuitting(completion: completion)
            }
            fileJobs.notify(queue: .main, execute: proceed)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: proceed)
            return
        }
        finishServerBeforeQuitting(completion: completion)
    }

    private func waitBrieflyForActiveWork(completion: @escaping (_ mayQuit: Bool) -> Void) {
        var decided = false
        let finishIfIdle = { [weak self] in
            guard !decided, let self = self else { return }
            if self.state.activeUploadCount == 0 && self.activeExportCount == 0 {
                decided = true
                self.activeWorkObservers.removeAll()
                self.finishAndQuit(completion: completion)
            }
        }
        activeWorkObservers.append(finishIfIdle)
        // Quick exports finish within a fraction of a second without bothering the user.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard !decided, let self = self else { return }
            decided = true
            self.activeWorkObservers.removeAll()
            let uploads = self.state.activeUploadCount
            let exports = self.activeExportCount
            guard uploads > 0 || exports > 0 else {
                self.finishAndQuit(completion: completion)
                return
            }
            self.window?.makeKeyAndOrderFront(nil)
            self.dismissNonBlockingSheetBeforeQuitPrompt()
            let message: String
            if uploads > 0 && exports > 0 {
                let u = uploads == 1 ? "1 Bild wird" : "\(uploads) Bilder werden"
                message = "\(u) noch hochgeladen und ein Export läuft noch. Wenn du jetzt beendest, werden sie abgebrochen."
            } else if uploads > 0 {
                let u = uploads == 1 ? "1 Bild wird" : "\(uploads) Bilder werden"
                message = "\(u) noch hochgeladen. Wenn du jetzt beendest, fehlen die noch nicht übertragenen Bilder."
            } else {
                let e = exports == 1 ? "Ein Export läuft" : "\(exports) Exporte laufen"
                message = "\(e) noch. Wenn du jetzt beendest, wird die Datei nicht vollständig geschrieben."
            }
            var dialogResolved = false
            // If all ongoing work finishes while the confirmation sheet is visible, close it and quit cleanly.
            self.activeWorkObservers.append { [weak self] in
                guard !dialogResolved, let self = self else { return }
                guard self.state.activeUploadCount == 0 && self.activeExportCount == 0 else { return }
                dialogResolved = true
                self.activeWorkObservers.removeAll()
                if let sheetWin = self.activeConfirmSheet?.window {
                    if let parent = sheetWin.sheetParent {
                        parent.endSheet(sheetWin)
                    } else {
                        sheetWin.close()
                    }
                }
                self.activeConfirmSheet = nil
                self.finishAndQuit(completion: completion)
            }
            self.confirm(
                title: "Trotzdem beenden?",
                message: message,
                confirmTitle: "Trotzdem beenden"
            ) { [weak self] quitAnyway in
                guard !dialogResolved, let self = self else { return }
                dialogResolved = true
                self.activeWorkObservers.removeAll()
                guard quitAnyway else { return completion(false) }
                self.finishServerBeforeQuitting(completion: completion)
            }
        }
    }

    private func finishServerBeforeQuitting(completion: @escaping (_ mayQuit: Bool) -> Void) {
        state.finishBeforeQuitting { [weak self] isSafe in
            guard let self = self, !isSafe else {
                completion(true)
                return
            }
            self.window?.makeKeyAndOrderFront(nil)
            self.dismissNonBlockingSheetBeforeQuitPrompt()
            self.confirm(
                title: "Trotzdem beenden?",
                message: "Deine letzten Änderungen sind nicht gesichert: Der Speicher ist voll und der Server nicht erreichbar.",
                confirmTitle: "Beenden",
                completion: completion
            )
        }
    }

    /// Demo maps are never stored. Calls back with false if the user wants to go on with them.
    private func offerDemoExport(when occasion: String, completion: @escaping (_ mayLeave: Bool) -> Void) {
        guard let win = window, activeDecisionSheet == nil else {
            completion(false)
            return
        }
        let count = state.changedDemoMaps.count
        let what = count == 1 ? "geht deine geänderte Mindmap" : "gehen deine \(count) geänderten Mindmaps"
        let sheet = DecisionSheetController(
            title: "Demo-Mindmaps exportieren?",
            message: "Im Demo-Modus wird nichts gespeichert. \(occasion) \(what) verloren.",
            laterTitle: "Abbrechen",
            choices: [
                DecisionSheetController.Choice(title: "Nicht exportieren") { [weak self] sheet in
                    sheet.close()
                    self?.state.forgetDemoChanges()
                    completion(true)
                },
                DecisionSheetController.Choice(title: "Exportieren…", style: .pillPrimary) { [weak self] sheet in
                    sheet.close()
                    self?.exportDemoMaps(completion: completion)
                }
            ],
            onLater: { completion(false) },
            onClose: { [weak self] in self?.activeDecisionSheet = nil }
        )
        activeDecisionSheet = sheet
        sheet.present(from: win)
    }

    /// One Freeplane file per map, in a folder of the user's choice.
    private func exportDemoMaps(completion: @escaping (_ done: Bool) -> Void) {
        guard let win = window else { return completion(false) }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exportieren"
        panel.message = "Ordner für die Freeplane-Dateien wählen"
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let folder = panel.url else { return completion(false) }
            let maps = self.state.changedDemoMaps
            self.inBackground({
                for map in maps {
                    let name = ImportExport.fileName(for: map.title, extension: "mm") {
                        FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
                    }
                    try ImportExport.exportToFreeplaneXml(map)
                        .write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
                }
            }, then: { [weak self] (result: Result<Void, Error>) in
                guard let self = self else { return completion(false) }
                guard case .success = result else {
                    self.toastView.show(message: "Der Export hat nicht geklappt. Bitte wähle einen anderen Ordner.")
                    return completion(false)
                }
                guard self.state.changedDemoMaps == maps else {
                    self.toastView.show(message: "Inzwischen hat sich etwas geändert. Bitte exportiere noch einmal.")
                    return completion(false)
                }
                self.state.forgetDemoChanges()
                completion(true)
            })
        }
    }

    private func confirm(title: String, message: String, confirmTitle: String, completion: @escaping (Bool) -> Void) {
        guard let win = window, activeConfirmSheet == nil else {
            completion(false)
            return
        }
        let dialog = ConfirmDialogController(title: title, message: message, confirmTitle: confirmTitle) { [weak self] confirmed in
            self?.activeConfirmSheet = nil
            completion(confirmed)
        }
        activeConfirmSheet = dialog
        dialog.present(from: win)
    }

    func setDisplayMode(_ mode: DisplayMode) {
        guard mode != displayMode else { return }
        commitPendingEdits()
        if mode == .outline && canvasView.isInCrossLinkMode {
            canvasView.cancelCrossLinkMode()
        }
        displayMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: WindowKeys.displayMode)
        syncAllViews()
        // Otherwise the hidden canvas could keep the keyboard and delete nodes with Backspace.
        window?.makeFirstResponder(mode == .mindmap ? canvasView : outlineView)
        revealSelectedNodeIfNeeded()
    }

    @objc func toggleDisplayMode() {
        setDisplayMode(displayMode == .mindmap ? .outline : .mindmap)
    }

    @objc func createNewMap() {
        commitPendingEdits()
        state.createNewMap(title: "Neue Mindmap") { [weak self] doc in
            self?.setDisplayMode(.mindmap)
            self?.fitCanvasToVisibleArea()
            self?.canvasView.beginInlineEditing(nodeId: doc.rootId)
        }
    }

    @objc func createQuickNote() {
        commitPendingEdits()
        pendingQuickNoteText = ""
        pendingQuickNoteTargetId = nil
        state.createQuickNote { [weak self] newId in
            guard let self = self else { return }
            let buffered = self.pendingQuickNoteText
            self.pendingQuickNoteText = nil
            self.pendingQuickNoteTargetId = nil
            self.setDisplayMode(.mindmap)
            self.canvasView.reveal(nodeId: newId, insets: self.visibleCanvasInsets())
            self.canvasView.beginInlineEditing(nodeId: newId, initialText: buffered)
            self.canvasView.reveal(nodeId: newId, insets: self.visibleCanvasInsets())
            if let buffered = buffered, !buffered.isEmpty {
                self.scheduleOpenNodeDraft(nodeId: newId, text: buffered)
            }
        }
        if let opening = state.openingMapId {
            pendingQuickNoteTargetId = opening
        } else {
            pendingQuickNoteText = nil
        }
    }

    private func handlePendingSwitchKey(_ event: NSEvent) -> Bool {
        guard pendingQuickNoteText != nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.contains(.command), !flags.contains(.control) else { return false }
        if event.keyCode == 51 {
            if pendingQuickNoteText?.isEmpty == false { pendingQuickNoteText?.removeLast() }
            return true
        }
        guard let chars = event.characters, !chars.isEmpty else { return false }
        for scalar in chars.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF { return false }
        }
        pendingQuickNoteText?.append(chars)
        return true
    }

    /// While text is being typed, undo means the text, even if there is nothing left to undo in it.
    private func inEditedText(_ step: (UndoManager) -> Void) -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return false }
        if let undoManager = editor.undoManager { step(undoManager) }
        return true
    }

    var hasOpenSheet: Bool { window?.attachedSheet != nil }
    var isInspectorShown: Bool { isInspectorVisible }
    var isCanvasShown: Bool { displayMode == .mindmap }
    var isSketchOpen: Bool { activeSketchSheet != nil }
    var canUndoActiveContext: Bool {
        if let sketch = activeSketchSheet { return sketch.canUndo }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            return editor.undoManager?.canUndo ?? false
        }
        return window?.attachedSheet == nil && state.history.canUndo
    }
    var canRedoActiveContext: Bool {
        if let sketch = activeSketchSheet { return sketch.canRedo }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            return editor.undoManager?.canRedo ?? false
        }
        return window?.attachedSheet == nil && state.history.canRedo
    }
    var activeUndoActionName: String? {
        if activeSketchSheet != nil { return nil }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            return editor.undoManager?.undoActionName.isEmpty == false ? editor.undoManager?.undoActionName : nil
        }
        return state.history.undoActionName
    }
    var activeRedoActionName: String? {
        if activeSketchSheet != nil { return nil }
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable {
            return editor.undoManager?.redoActionName.isEmpty == false ? editor.undoManager?.redoActionName : nil
        }
        return state.history.redoActionName
    }

    private static let subtreePasteboardType = NSPasteboard.PasteboardType("de.cvl.mindmap.subtree")

    @objc func copySelectedNode() {
        guard state.isMapOpen, let sel = state.selectedNodeId,
              let clip = MindmapOperations.copySubtree(in: state.currentDocument, nodeId: sel) else { return }
        let plain = MindmapOperations.serializeSubtreeAsText(in: state.currentDocument, nodeId: sel)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plain, forType: .string)
        if let data = try? JSONEncoder().encode(clip) {
            pb.setData(data, forType: Self.subtreePasteboardType)
        }
    }

    @objc func cutSelectedNode() {
        guard state.isMapOpen, let sel = state.selectedNodeId, sel != state.currentDocument.rootId else { return }
        copySelectedNode()
        state.deleteNode(sel)
    }

    @objc func pasteIntoSelectedNode() {
        guard state.isMapOpen else { return }
        commitPendingEdits()
        let target = state.selectedNodeId ?? state.currentDocument.rootId
        let pb = NSPasteboard.general

        // 1. Native mindmap subtree clipboard
        if let data = pb.data(forType: Self.subtreePasteboardType),
           let clip = try? JSONDecoder().decode(MindmapOperations.SubtreeClipboard.self, from: data),
           let newId = state.pasteSubtree(into: target, clipboard: clip) {
            if displayMode == .mindmap { canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets()) }
            return
        }

        // 2. Image files copied in Finder (F6-09)
        let imageFiles = ImageImport.imageFileURLs(from: pb)
        if !imageFiles.isEmpty {
            attachImages(imageFiles, to: target)
            return
        }

        // 3. Text wins over preview images (e.g. Word/Excel), unless HTML is only an <img> (F6-09)
        let text = pb.string(forType: .string)
        let hasText = text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let clipImage = ImageImport.Clipboard(pb)
        if let clipImage = clipImage, !hasText || ImageImport.prefersImageOverText(pb) {
            attachImage(clipImage, to: target)
            return
        }

        // 4. Plain text -> indented child nodes (max 500 lines, one undo step)
        if let text = text, hasText {
            let inserted = state.pastePlainText(into: target, text: text)
            if inserted > 0 {
                revealSelectedNodeIfNeeded()
                let label = inserted == 1 ? "1 Knoten eingefügt" : "\(inserted) Knoten eingefügt"
                toastView.show(message: label)
            }
        }
    }

    @objc func duplicateSelectedNode() {
        commitPendingEdits()
        guard state.isMapOpen, let sel = state.selectedNodeId, sel != state.currentDocument.rootId else { return }
        if let newId = state.duplicateNode(sel) {
            if displayMode == .mindmap {
                canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            } else {
                outlineView.scrollToSelectedRow()
            }
        }
    }

    @objc func expandAllNodes() {
        commitPendingEdits()
        state.expandAllNodes()
    }

    @objc func performUndo() {
        if let sketch = activeSketchSheet { return sketch.undo() }
        if inEditedText({ if $0.canUndo { $0.undo() } }) { return }
        // Never change the map behind a dialog.
        if window?.attachedSheet == nil {
            state.undo()
            revealSelectedNodeIfNeeded()
        }
    }

    @objc func performRedo() {
        if let sketch = activeSketchSheet { return sketch.redo() }
        if inEditedText({ if $0.canRedo { $0.redo() } }) { return }
        if window?.attachedSheet == nil {
            state.redo()
            revealSelectedNodeIfNeeded()
        }
    }

    @objc func addChildToSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        if let newId = state.addChild(to: target) {
            if displayMode == .mindmap {
                canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
                canvasView.beginInlineEditing(nodeId: newId)
                canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            } else {
                outlineView.beginEditing(nodeId: newId)
            }
        }
    }

    @objc func addSiblingToSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId else { return }
        if let newId = state.addSibling(of: target) {
            if displayMode == .mindmap {
                canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
                canvasView.beginInlineEditing(nodeId: newId)
                canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            } else {
                outlineView.beginEditing(nodeId: newId)
            }
        }
    }

    @objc func deleteSelectedNode() {
        commitPendingEdits()
        if let linkId = state.selectedLinkId, state.selectedNodeId == nil {
            state.removeCrossLink(id: linkId)
            return
        }
        guard let target = state.selectedNodeId else { return }
        state.deleteNode(target)
    }

    @objc func editSelectedNode() {
        if let linkId = state.selectedLinkId, state.selectedNodeId == nil, displayMode == .mindmap {
            canvasView.beginInlineLinkEditing(linkId: linkId)
            return
        }
        guard let target = state.selectedNodeId else { return }
        if displayMode == .mindmap {
            canvasView.reveal(nodeId: target, insets: visibleCanvasInsets())
            canvasView.beginInlineEditing(nodeId: target)
        } else {
            outlineView.beginEditing(nodeId: target)
        }
    }

    // MARK: - Reveal & In-Map Search (⌘F, S5-09)

    func revealSelectedNodeIfNeeded(minZoom: CGFloat = 0) {
        guard let sel = state.selectedNodeId else { return }
        if displayMode == .mindmap {
            canvasView.reveal(nodeId: sel, insets: visibleCanvasInsets(), minZoom: minZoom)
        } else {
            outlineView.scrollToSelectedRow()
        }
    }

    func jumpToNode(_ nodeId: String, minZoom: CGFloat = CGFloat(CameraMath.jumpMinZoom)) {
        let inSearchBar = (window?.firstResponder as? NSTextView)?.isDescendant(of: inMapSearchBar) == true
        if !inSearchBar { commitPendingEdits() }
        guard state.revealAndSelectNode(nodeId) else { return }
        if displayMode == .mindmap {
            canvasView.reveal(nodeId: nodeId, insets: visibleCanvasInsets(), minZoom: minZoom)
        } else {
            outlineView.scrollToSelectedRow()
        }
    }

    @objc func openInMapSearch() {
        guard state.isMapOpen else { return }
        commitPendingEdits()
        inMapSearchBar.isHidden = false
        updateInMapSearchResults(jump: false)
        inMapSearchBar.focusField()
    }

    @objc func closeInMapSearch() {
        inMapSearchDebounce?.cancel()
        inMapSearchBar.isHidden = true
        window?.makeFirstResponder(displayMode == .mindmap ? canvasView : outlineView)
    }

    private func handleInMapSearchQueryChanged(_ query: String) {
        // Large maps wait for a short pause in typing. An empty field clears the result at once.
        let isEmpty = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !isEmpty, state.currentDocument.nodes.count > 300 else {
            updateInMapSearchResults(jump: false)
            jumpToMatchSoon(after: 0.25)
            return
        }
        isInMapSearchOutdated = true
        planInMapSearch(after: 0.1) { [weak self] in
            self?.updateInMapSearchResults(jump: false)
            self?.jumpToMatchSoon(after: 0.15)
        }
    }

    private func jumpToMatchSoon(after delay: TimeInterval) {
        planInMapSearch(after: delay) { [weak self] in
            guard let self = self, !self.inMapSearchMatches.isEmpty else { return }
            self.hasShownCurrentSearchMatch = true
            self.jumpToNode(self.inMapSearchMatches[self.inMapSearchIndex])
        }
    }

    private func planInMapSearch(after delay: TimeInterval, _ step: @escaping () -> Void) {
        inMapSearchDebounce?.cancel()
        let work = DispatchWorkItem(block: step)
        inMapSearchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func updateInMapSearchResults(jump: Bool, preserveCurrentMatch: Bool = false) {
        isInMapSearchOutdated = false
        let previousMatchId = (preserveCurrentMatch && inMapSearchIndex < inMapSearchMatches.count)
            ? inMapSearchMatches[inMapSearchIndex]
            : nil
        let q = inMapSearchBar.searchBox.stringValue
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        inMapSearchMapId = state.currentDocument.id
        inMapSearchChangeCount = state.changeCount
        inMapSearchMatches = MindmapOperations.searchNodes(in: state.currentDocument, query: trimmed)
        if let prevId = previousMatchId, let keptIdx = inMapSearchMatches.firstIndex(of: prevId) {
            inMapSearchIndex = keptIdx
        } else {
            inMapSearchIndex = 0
            hasShownCurrentSearchMatch = false
        }
        inMapSearchBar.updateCount(currentIndex: inMapSearchIndex, total: inMapSearchMatches.count, hasQuery: !trimmed.isEmpty)
        if jump, let first = inMapSearchMatches.first {
            hasShownCurrentSearchMatch = true
            jumpToNode(first)
        }
    }

    @objc func findNextInMap() {
        inMapSearchDebounce?.cancel()
        if inMapSearchBar.isHidden { openInMapSearch(); return }
        if isInMapSearchOutdated || inMapSearchMapId != state.currentDocument.id || inMapSearchChangeCount != state.changeCount {
            updateInMapSearchResults(jump: false)
        }
        guard !inMapSearchMatches.isEmpty else { return }
        if !hasShownCurrentSearchMatch {
            hasShownCurrentSearchMatch = true
            inMapSearchBar.updateCount(currentIndex: inMapSearchIndex, total: inMapSearchMatches.count, hasQuery: true)
            jumpToNode(inMapSearchMatches[inMapSearchIndex])
            return
        }
        inMapSearchIndex = (inMapSearchIndex + 1) % inMapSearchMatches.count
        inMapSearchBar.updateCount(currentIndex: inMapSearchIndex, total: inMapSearchMatches.count, hasQuery: true)
        jumpToNode(inMapSearchMatches[inMapSearchIndex])
    }

    @objc func findPreviousInMap() {
        inMapSearchDebounce?.cancel()
        if inMapSearchBar.isHidden { openInMapSearch(); return }
        if isInMapSearchOutdated || inMapSearchMapId != state.currentDocument.id || inMapSearchChangeCount != state.changeCount {
            updateInMapSearchResults(jump: false)
        }
        guard !inMapSearchMatches.isEmpty else { return }
        if !hasShownCurrentSearchMatch {
            hasShownCurrentSearchMatch = true
            inMapSearchBar.updateCount(currentIndex: inMapSearchIndex, total: inMapSearchMatches.count, hasQuery: true)
            jumpToNode(inMapSearchMatches[inMapSearchIndex])
            return
        }
        inMapSearchIndex = (inMapSearchIndex - 1 + inMapSearchMatches.count) % inMapSearchMatches.count
        inMapSearchBar.updateCount(currentIndex: inMapSearchIndex, total: inMapSearchMatches.count, hasQuery: true)
        jumpToNode(inMapSearchMatches[inMapSearchIndex])
    }

    @objc func toggleSelectedTaskChecked() {
        commitPendingEdits()
        guard let target = state.selectedNodeId else { return }
        state.toggleTaskChecked(target)
    }

    @objc func toggleSelectedCollapse() {
        commitPendingEdits()
        guard let target = state.selectedNodeId else { return }
        state.toggleCollapse(target)
    }

    @objc func startCrossLinkFromSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId else { return }
        canvasDidRequestStartCrossLink(from: target)
    }

    @objc func toggleSidebar() {
        let oldSidebarWidth = currentSidebarWidth()
        let oldLeadingFrame = leadingCapsule.frame
        let oldLeadingBackdropRect = topbarBackdrop.convert(leadingCapsule.bounds, from: leadingCapsule)
        let oldTitleWidth = mapTitleField.frame.width
        let oldStatusMinX = saveStatusView.frame.minX
        let oldToolbarMinX = bottomToolbar.frame.minX
        let oldToastMinX = toastView.frame.minX
        let oldOutlineRowX = outlineView.currentRowX
        let shouldAnimate = window?.isVisible == true && !Motion.isReduced

        state.isSidebarVisible.toggle()
        // The check once a minute leaves out the trash.
        if state.isSidebarVisible, !state.isDemoMode { state.refreshTrash() }
        updateWindowButtonPlacement()
        sidebarView.setCollapsed(!state.isSidebarVisible, animated: shouldAnimate)
        canvasView.updateOverlaySafeInsets(canvasOverlayInsets(), animated: shouldAnimate)
        updateSidebarIfVisible()
        updateOutlineIfVisible()
        updateTopbarBackdropCapsules()

        if shouldAnimate {
            sidebarView.animateWidth(from: oldSidebarWidth)
            let newLeadingFrame = leadingCapsule.frame
            if oldLeadingFrame != newLeadingFrame {
                leadingCapsule.animateFrame(from: oldLeadingFrame, with: .shell)
                let newLeadingBackdropRect = topbarBackdrop.convert(leadingCapsule.bounds, from: leadingCapsule)
                topbarBackdrop.glideLeading(from: oldLeadingBackdropRect, to: newLeadingBackdropRect, with: .shell)
                let statusShift = oldStatusMinX - saveStatusView.frame.minX
                if abs(statusShift) > 0.5 {
                    Motion.glide(saveStatusView, fromX: statusShift, with: .shell)
                }
                if abs(oldTitleWidth - mapTitleClipView.frame.width) > 0.5, let clipLayer = mapTitleClipView.layer {
                    Motion.spring(clipLayer, "bounds.size.width", from: oldTitleWidth, to: mapTitleClipView.frame.width, with: .shell)
                }
            }
            let toolbarShift = oldToolbarMinX - bottomToolbar.frame.minX
            if abs(toolbarShift) > 0.5 {
                Motion.glide(bottomToolbar, fromX: toolbarShift, with: .shell)
                if !toastView.isHidden {
                    Motion.glide(toastView, fromX: oldToastMinX - toastView.frame.minX, with: .shell)
                }
            }
            if displayMode == .outline {
                outlineView.glideHorizontalShift(from: oldOutlineRowX, with: .shell)
            }
        }
    }

    @objc func toggleInspector() {
        isInspectorVisible.toggle()
        UserDefaults.standard.set(isInspectorVisible, forKey: WindowKeys.inspectorVisible)
        updateInspectorIfVisible()
        inspectorView.isHidden = !isInspectorVisible
        inspectorToggleButton.isActive = isInspectorVisible
        canvasView.updateOverlaySafeInsets(canvasOverlayInsets(), animated: false)
        updateOutlineIfVisible()
        window?.contentView?.layoutSubtreeIfNeeded()
        if isInspectorVisible { revealSelectedNodeIfNeeded() }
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
        currentCanvas.fitToBounds(insets: visibleCanvasInsets())
    }

    @objc func resetLayoutToAuto() {
        commitPendingEdits()
        state.resetLayout()
    }

    @objc func resetSelectedNodePosition() {
        commitPendingEdits()
        guard let target = state.selectedNodeId else { return }
        state.resetNodePosition(target)
    }

    // MARK: - Etappe 3: Image & Sketch Attachments

    @objc func attachImageToSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        attachImage(to: target)
    }

    func attachImage(to nodeId: String) {
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.message = "Bild hinzufügen"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedFileTypes = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "svg"]
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK else { return }
            self.attachImages(panel.urls, to: nodeId)
        }
    }

    func attachImages(_ urls: [URL], to nodeId: String) {
        attachImages(to: nodeId, count: urls.count) { ImageImport.read(urls[$0]) }
    }

    func attachImage(_ clipboard: ImageImport.Clipboard, to nodeId: String) {
        attachImages(to: nodeId, count: 1) { _ in ImageImport.read(clipboard) }
    }

    /// Reads and converts one image after the other in the background. `read` runs there. Only waits for the uploads if
    /// there are many large images.
    private func attachImages(to nodeId: String, count: Int, read: @escaping (Int) -> ImageImport.Prepared?) {
        guard count > 0 else { return }
        let isStillOpen = state.openMapCheck()
        let round = state.uploadRound
        var unreadableCount = 0
        state.beginImageUpload(nodeId: nodeId)
        func attach(_ index: Int) {
            ImageImport.queue.async {
                let image = read(index)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if image == nil { unreadableCount += 1 }
                    // Otherwise there is no connection, and the rest need not be read.
                    let canUpload = self.state.uploadRound == round
                    if let image = image, isStillOpen(), canUpload { self.state.attachImage(to: nodeId, image) }
                    guard index == count - 1 || !canUpload else { return self.state.whenUploadHasRoom { attach(index + 1) } }
                    if isStillOpen(), !canUpload { self.state.giveUpImages(count - index - (image == nil ? 1 : 0)) }
                    // Comes last: it reports the images without connection.
                    defer { self.state.finishImageUpload(nodeId: nodeId) }
                    if !isStillOpen() {
                        self.toastView.show(message: "Nicht angehängt: Die Mindmap wurde gewechselt.")
                    } else if unreadableCount > 0 {
                        self.toastView.show(message: unreadableCount == 1
                            ? "Bild konnte nicht gelesen werden."
                            : "\(unreadableCount) Bilder konnten nicht gelesen werden.")
                    }
                }
            }
        }
        attach(0)
    }

    @objc func drawSketchForSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        openSketchEditor(for: target, existing: nil)
    }

    @objc func pasteImageFromClipboard() {
        commitPendingEdits()
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        let pb = NSPasteboard.general
        let files = ImageImport.imageFileURLs(from: pb)
        if !files.isEmpty {
            attachImages(files, to: target)
            return
        }
        if let image = ImageImport.Clipboard(pb) {
            attachImage(image, to: target)
            return
        }
        toastView.show(message: "Kein Bild in der Zwischenablage gefunden.")
    }

    private func openSketchEditor(for nodeId: String, existing: NodeAttachment?) {
        guard let win = window, activeSketchSheet == nil else { return }
        let mapId = state.currentDocument.id
        let isStillOpen = state.openMapCheck()
        func showSheet(initialSVG: String?) {
            guard isStillOpen() else { return }
            let sheet = SketchSheetController(
                initialSVG: initialSVG,
                onSave: { [weak self] svg, completion in
                    guard let self = self else { return }
                    self.state.saveSketch(
                        to: nodeId,
                        svg: svg,
                        replacing: existing,
                        expectedMapId: mapId,
                        isStillOpen: isStillOpen,
                        completion: completion
                    )
                },
                onClose: { [weak self] in self?.activeSketchSheet = nil }
            )
            self.activeSketchSheet = sheet
            sheet.present(from: win)
        }

        if let existing = existing {
            state.images.loadSketch(mapId: mapId, attachment: existing) { [weak self] svg in
                guard isStillOpen() else { return }
                // An empty editor would overwrite the stored sketch on save.
                guard let svg = svg else {
                    self?.toastView.show(message: "Skizze konnte nicht geladen werden.")
                    return
                }
                showSheet(initialSVG: svg)
            }
        } else {
            showSheet(initialSVG: nil)
        }
    }

    private func openAttachmentLightbox(nodeId: String, attachment: NodeAttachment) {
        guard let win = window, activeLightboxSheet == nil else { return }
        let mapId = state.currentDocument.id
        let nodeAttachments = state.currentDocument.nodes[nodeId]?.attachments ?? [attachment]
        let list = nodeAttachments.isEmpty ? [attachment] : nodeAttachments
        let startIdx = list.firstIndex(where: { $0.id == attachment.id }) ?? 0
        let images = state.images

        let sheet = AttachmentLightboxSheetController(
            attachments: list,
            initialIndex: startIdx,
            hostSize: win.frame.size,
            imageProvider: { images.largeImage(mapId: mapId, attachment: $0) },
            isFailedProvider: { images.isUnreadable(mapId: mapId, attachment: $0) },
            browserURLProvider: { [weak self] att in
                self?.state.assetBrowserURL(mapId: mapId, attachment: att)
            }
        ) { [weak self] action in
            self?.activeLightboxSheet = nil
            images.releaseLarge()
            MemoryRelief.shared.plan()
            switch action {
            case .close:
                break
            case .editSketch(let att):
                self?.openSketchEditor(for: nodeId, existing: att)
            case .remove(let att):
                self?.state.removeAttachment(from: nodeId, attachment: att)
            }
        }
        activeLightboxSheet = sheet
        sheet.present(from: win)
    }

    // MARK: - Etappe 4: Paperless-ngx

    @objc func openPaperlessSearchForSelected() {
        commitPendingEdits()
        guard let target = state.selectedNodeId ?? Optional(state.currentDocument.rootId) else { return }
        openPaperlessSearch(for: target)
    }

    private func openPaperlessSearch(for nodeId: String) {
        guard let win = window, activePaperlessSheet == nil else { return }
        let isStillOpen = state.openMapCheck()
        let sheet = PaperlessSearchSheetController(state: state) { [weak self] link in
            self?.activePaperlessSheet = nil
            guard let self = self, let link = link else { return }
            guard isStillOpen() else {
                self.toastView.show(message: "Nicht verknüpft: Die Mindmap wurde gewechselt.")
                return
            }
            self.state.addPaperlessLink(to: nodeId, link: link)
            self.toastView.show(message: "Dokument verknüpft")
        }
        activePaperlessSheet = sheet
        sheet.present(from: win)
    }

    private func openPaperlessLink(_ link: PaperlessLink) {
        if let url = state.paperlessDetailsURL(for: link.documentId) {
            NSWorkspace.shared.open(url)
            return
        }
        state.refreshPaperlessAddress { [weak self] _ in
            guard let self = self else { return }
            if let url = self.state.paperlessDetailsURL(for: link.documentId) {
                NSWorkspace.shared.open(url)
            } else {
                self.toastView.show(message: "Paperless-Adresse konnte vom Server nicht geladen werden.")
            }
        }
    }

    // MARK: - Etappe 5: Global Search, History, Import & Export

    @objc func openGlobalSearch() {
        commitPendingEdits()
        guard let win = window, activeGlobalSearchSheet == nil else { return }
        state.refreshMapSummaries()
        let sheet = GlobalSearchSheetController(state: state) { [weak self] hit in
            self?.activeGlobalSearchSheet = nil
            guard let self = self, let hit = hit else { return }
            let sameMap = self.state.isMapOpen && self.state.currentDocument.id == hit.mapId
            self.state.openMap(id: hit.mapId, selecting: hit.nodeId) { [weak self] in
                guard let self = self else { return }
                if sameMap {
                    self.jumpToNode(hit.nodeId, minZoom: CGFloat(CameraMath.jumpMinZoom))
                } else {
                    self.jumpToNode(hit.nodeId, minZoom: CGFloat(CameraMath.jumpMinZoom))
                }
            }
        }
        activeGlobalSearchSheet = sheet
        sheet.present(from: win)
    }

    @objc func openHistorySheet() {
        commitPendingEdits()
        guard let win = window, activeHistorySheet == nil else { return }
        let sheet = HistorySheetController(state: state) { [weak self] in
            self?.activeHistorySheet = nil
        }
        activeHistorySheet = sheet
        sheet.present(from: win)
    }

    @objc func importMarkdownFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.message = "Markdown- oder Textdatei importieren"
        panel.allowedFileTypes = ["md", "markdown", "txt"]
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.importMarkdown(from: url)
        }
    }

    func importMarkdown(from url: URL) {
        importFile(url) { (ImportExport.parseMarkdownToMindmap($0, title: $1), 0) }
    }

    @objc func importFreeplaneFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.message = "Freeplane-Mindmap (.mm) importieren"
        panel.allowedFileTypes = ["mm", "xml"]
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.importFreeplane(from: url)
        }
    }

    func importFreeplane(from url: URL) {
        importFile(url) {
            let result = try ImportExport.importFromFreeplaneXmlWithReport($0, title: $1)
            return (result.document, result.skippedLinks)
        }
    }

    /// `parse` gets the text and the name of the file and runs in the background.
    private func importFile(
        _ url: URL,
        parse: @escaping (_ text: String, _ title: String?) throws -> (document: MindmapDocument, skippedCount: Int)
    ) {
        let isSameSession = state.sessionCheck()
        inBackground({ () -> (document: MindmapDocument, skippedCount: Int) in
            guard let data = try? Data(contentsOf: url), let text = ImportExport.decodeTextData(data) else {
                throw ImportExport.ImportError.unreadableText
            }
            let name = url.deletingPathExtension().lastPathComponent
            return try parse(text, name.isEmpty ? nil : name)
        }, then: { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                self.toastView.show(message: error.localizedDescription)
            case .success(let imported):
                guard isSameSession() else {
                    self.toastView.show(message: "Nicht importiert: Die Verbindung wurde gewechselt.")
                    return
                }
                self.commitPendingEdits()
                self.state.importDocument(imported.document, skippedCount: imported.skippedCount) { [weak self] _ in
                    self?.canvasView.applyInitialView(insets: self?.visibleCanvasInsets() ?? NSEdgeInsets())
                }
            }
        })
    }

    /// For reading, writing and converting files. `then` runs on the main queue.
    private func inBackground<T>(_ work: @escaping () throws -> T, then: @escaping (Result<T, Error>) -> Void) {
        fileJobs.enter()
        Self.fileWorker.async { [fileJobs] in
            let result = autoreleasepool { Result(catching: work) }
            DispatchQueue.main.async {
                then(result)
                fileJobs.leave()
            }
        }
    }

    /// `write` runs in the background.
    private func export(
        _ doneText: String,
        to url: URL,
        missingImages: Int = 0,
        endJob: (() -> Void)? = nil,
        write: @escaping (URL) throws -> Void
    ) {
        let finishJob = endJob ?? beginExportJob()
        inBackground({ try write(url) }, then: { [weak self] (result: Result<Void, Error>) in
            defer { finishJob() }
            MemoryRelief.shared.plan()
            switch result {
            case .success:
                self?.showExportToast(doneText, url: url, missingImages: missingImages)
            case .failure(let error):
                self?.toastView.show(message: "Export fehlgeschlagen: \(error.localizedDescription)")
            }
        })
    }

    @objc func saveNow() {
        commitPendingEdits()
        state.saveNow()
    }

    @objc func printCurrentMap() {
        commitPendingEdits()
        guard window != nil, state.isMapOpen else { return }
        let doc = state.currentDocument
        state.images.loadAll(of: doc) { [weak self] images, missing in
            guard let self = self, let win = self.window else { return }
            if missing > 0 {
                let suffix = missing == 1 ? "1 Bild fehlt" : "\(missing) Bilder fehlen"
                self.toastView.show(message: "Druckvorschau vorbereitet (\(suffix))")
            }
            let exportView = self.canvasView.makeExportCanvasView(of: doc, images: images)
            let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
            printInfo.orientation = .landscape
            printInfo.horizontalPagination = .fit
            printInfo.verticalPagination = .fit
            printInfo.isHorizontallyCentered = true
            printInfo.isVerticallyCentered = true
            printInfo.topMargin = 24
            printInfo.bottomMargin = 24
            printInfo.leftMargin = 24
            printInfo.rightMargin = 24

            let op = NSPrintOperation(view: exportView, printInfo: printInfo)
            op.showsPrintPanel = true
            op.showsProgressPanel = true
            op.runModal(for: win, delegate: nil, didRun: nil, contextInfo: nil)
        }
    }

    private func showExportToast(_ base: String, url: URL, missingImages: Int = 0) {
        let msg: String
        if missingImages > 0 {
            let suffix = missingImages == 1 ? "1 Bild fehlt" : "\(missingImages) Bilder fehlen"
            msg = "\(base) (\(suffix))"
        } else {
            msg = base
        }
        toastView.show(message: msg, actionTitle: "Im Finder zeigen") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    @objc func exportMarkdownFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let panel = NSSavePanel()
        panel.message = "Als Markdown exportieren"
        panel.allowedFileTypes = ["md"]
        panel.nameFieldStringValue = ImportExport.fileName(for: state.currentDocument.title, extension: "md")
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.exportMarkdown(self.state.currentDocument, to: url)
        }
    }

    func exportMarkdown(_ doc: MindmapDocument, to url: URL) {
        exportMarkdown(doc, to: url, isLastKnownCopy: false)
    }

    func exportMarkdown(_ doc: MindmapDocument, to url: URL, isLastKnownCopy: Bool) {
        let done = isLastKnownCopy ? "Markdown exportiert (letzter bekannter Stand)" : "Markdown exportiert"
        export(done, to: url) {
            try MindmapOperations.generateMarkdown(doc).write(to: $0, atomically: true, encoding: .utf8)
        }
    }

    @objc func exportFreeplaneFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let panel = NSSavePanel()
        panel.message = "Als Freeplane (.mm) exportieren"
        panel.allowedFileTypes = ["mm"]
        panel.nameFieldStringValue = ImportExport.fileName(for: state.currentDocument.title, extension: "mm")
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.exportFreeplane(self.state.currentDocument, to: url)
        }
    }

    func exportFreeplane(_ doc: MindmapDocument, to url: URL) {
        exportFreeplane(doc, to: url, isLastKnownCopy: false)
    }

    func exportFreeplane(_ doc: MindmapDocument, to url: URL, isLastKnownCopy: Bool) {
        let done = isLastKnownCopy ? "Freeplane-Datei exportiert (letzter bekannter Stand)" : "Freeplane-Datei exportiert"
        export(done, to: url) {
            try ImportExport.exportToFreeplaneXml(doc).write(to: $0, atomically: true, encoding: .utf8)
        }
    }

    @objc func exportPNGFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let doc = state.currentDocument
        let panel = NSSavePanel()
        panel.message = "Als Bild (PNG) exportieren"
        panel.allowedFileTypes = ["png"]
        panel.nameFieldStringValue = ImportExport.fileName(for: doc.title, extension: "png")
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.exportPNG(of: doc, to: url)
        }
    }

    func exportPNG(of doc: MindmapDocument, to url: URL, atMost limit: Double = PixelSize.exportLimit) {
        let endJob = beginExportJob()
        state.images.loadAll(of: doc, size: .picture) { [weak self] images, missing in
            guard let self = self else { return endJob() }
            let view = self.canvasView.makeExportCanvasView(of: doc, images: images, forStrips: true)
            guard let picture = ExportPicture(drawing: view, atMost: limit) else {
                endJob()
                self.toastView.show(message: "PNG-Export fehlgeschlagen")
                return
            }
            let doneText = picture.isReduced
                ? "PNG-Bild verkleinert exportiert: Die Mindmap ist sehr groß, nur ein PDF bleibt ganz scharf"
                : "PNG-Bild exportiert"
            self.export(doneText, to: url, missingImages: missing, endJob: endJob) { try picture.writePNG(to: $0) }
        }
    }

    @objc func exportPDFFile() {
        commitPendingEdits()
        guard let win = window else { return }
        let doc = state.currentDocument
        let panel = NSSavePanel()
        panel.message = "Als PDF exportieren"
        panel.allowedFileTypes = ["pdf"]
        panel.nameFieldStringValue = ImportExport.fileName(for: doc.title, extension: "pdf")
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.exportPDF(of: doc, to: url)
        }
    }

    func exportPDF(of doc: MindmapDocument, to url: URL) {
        let endJob = beginExportJob()
        state.images.loadAll(of: doc) { [weak self] images, missing in
            guard let self = self else { return endJob() }
            let pdf = self.canvasView.renderExportPDFData(of: doc, images: images)
            self.export("PDF exportiert", to: url, missingImages: missing, endJob: endJob) { try pdf.write(to: $0, options: .atomic) }
        }
    }

    @objc func exportAllMapsZip() {
        commitPendingEdits()
        guard !state.isDemoMode else {
            toastView.show(message: "Die ZIP-Sicherung ist nur im Server-Modus verfügbar.")
            return
        }
        guard let win = window else { return }
        let panel = NSSavePanel()
        panel.message = "Sicherung aller Mindmaps"
        panel.allowedFileTypes = ["zip"]
        panel.nameFieldStringValue = ImportExport.backupZipFileName()
        panel.beginSheetModal(for: win) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            self.exportZip(to: url)
        }
    }

    func exportZip(to url: URL) {
        let endJob = beginExportJob()
        state.downloadAllMapsZip { [weak self] result in
            guard let self = self else { return endJob() }
            switch result {
            case .success(let file):
                self.export("Sicherung gespeichert", to: url, endJob: endJob) { try LocalStorage.place(file, at: $0) }
            case .failure(let err):
                endJob()
                self.toastView.show(message: err.userText("Sicherung hat nicht geklappt."))
            }
        }
    }

    // MARK: - Settings, Shortcuts, Theme & Conflict

    @objc func openServerSettings() {
        commitPendingEdits()
        guard let win = window, activeSettingsSheet == nil else { return }
        let sheet = ServerSettingsSheetController(
            state: state,
            onSave: { [weak self] address, demoMode in self?.changeConnection(address: address, demoMode: demoMode) },
            onDismiss: { [weak self] in self?.activeSettingsSheet = nil }
        )
        activeSettingsSheet = sheet
        sheet.present(from: win)
    }

    private func changeConnection(address: String, demoMode: Bool) {
        let apply = { [weak self] in
            guard let self = self else { return }
            self.state.updateConnectionSettings(serverURL: address, demoMode: demoMode)
        }
        guard state.isDemoMode, !demoMode, !state.changedDemoMaps.isEmpty else { return apply() }
        offerDemoExport(when: "Beim Wechsel zum Server") { mayLeave in
            if mayLeave { apply() }
        }
    }

    @objc func showShortcutsHelp() {
        guard let win = window, activeShortcutsSheet == nil else { return }
        let sheet = ShortcutsHelpSheetController { [weak self] in
            self?.activeShortcutsSheet = nil
        }
        activeShortcutsSheet = sheet
        sheet.present(from: win)
    }

    private func showThemeMenu() {
        let menu = NSMenu(title: "Erscheinungsbild")
        for mode in AppearanceMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectThemeItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (state.appearanceMode == mode) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: themeButton)
    }

    @objc private func selectThemeItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) {
            state.setAppearanceMode(mode)
        }
    }

    // MARK: - Decisions (DESIGN.md §8.1, §8.2)

    /// The open map and its state, for which the user has already seen the way out.
    private struct SeenProblem: Equatable {
        let mapId: String
        let status: MapSaveStatus
    }

    private var openProblem: SeenProblem? {
        guard case .server(let status, _, _) = state.saveStatus, status.needsDecision else { return nil }
        return SeenProblem(mapId: state.currentDocument.id, status: status)
    }

    /// A hint that stays until it is answered. After that only the status leads to the dialog.
    private func updateNotice() {
        if canvasView.isInCrossLinkMode {
            toastView.setNotice(ToastView.Message(
                text: "Klicke auf den Zielknoten für die Querverbindung",
                actionTitle: "Abbrechen",
                action: { [weak self] in self?.canvasView.cancelCrossLinkMode() }
            ))
            return
        }
        guard let problem = openProblem else {
            seenProblem = nil
            toastView.setNotice(nil)
            return
        }
        guard problem != seenProblem else {
            toastView.setNotice(nil)
            return
        }
        toastView.setNotice(ToastView.Message(
            text: problem.status.hint(savedAt: nil),
            actionTitle: "Ansehen",
            action: { [weak self] in self?.presentDecision() }
        ))
    }

    private func presentDecision() {
        guard let problem = openProblem else { return }
        seenProblem = problem
        updateNotice()
        switch problem.status {
        case .conflict: presentConflictSheet()
        case .deleted: presentDeletedDialog()
        default: presentNotSavedDialog(problem.status)
        }
    }

    private func presentDeletedDialog() {
        present(DecisionSheetController(
            title: "Mindmap gelöscht",
            message: "Diese Mindmap wurde gelöscht. Deine letzten Änderungen sind noch hier.",
            choices: [
                DecisionSheetController.Choice(title: "Verwerfen") { [weak self] sheet in
                    sheet.close()
                    self?.state.discardOpenMap()
                },
                DecisionSheetController.Choice(title: "Als neue Mindmap speichern", style: .pillPrimary) { [weak self] sheet in
                    sheet.setBusy(true)
                    self?.state.saveOpenMapAsNew { problem in
                        sheet.setBusy(false, problem: problem)
                        if problem == nil { sheet.close() }
                    }
                }
            ],
            onClose: { [weak self] in self?.activeDecisionSheet = nil }
        ))
    }

    private func presentNotSavedDialog(_ status: MapSaveStatus) {
        let message: String
        if status == .unsecured {
            message = "Der Speicher dieses Macs ist voll und der Server gerade nicht erreichbar. Lass die App offen, bis die Verbindung zurück ist, oder sichere die Mindmap als Datei."
        } else if case .server(_, _, .rejected(_, let code, _)?) = state.saveStatus,
                  let reason = MindmapAPIError.message(forCode: code) {
            message = "\(reason) Verkleinere die Mindmap oder sichere sie als Datei."
        } else if case .server(_, _, .server(413, _)?) = state.saveStatus {
            message = "Die Mindmap ist zu groß für den Server. Verkleinere sie oder sichere sie als Datei."
        } else {
            message = "Der Server nimmt diese Fassung nicht an. Mach die letzte Änderung rückgängig oder sichere die Mindmap als Datei."
        }
        present(DecisionSheetController(
            title: status == .unsecured ? "Nicht gesichert" : "Nicht gespeichert",
            message: message,
            choices: [
                DecisionSheetController.Choice(title: "Erneut versuchen") { [weak self] sheet in
                    sheet.setBusy(true)
                    self?.state.retrySaving { problem in
                        sheet.setBusy(false, problem: problem)
                        if problem == nil { sheet.close() }
                    }
                },
                DecisionSheetController.Choice(title: "Als Datei sichern…", style: .pillPrimary) { [weak self] sheet in
                    sheet.close()
                    self?.exportFreeplaneFile()
                }
            ],
            onClose: { [weak self] in self?.activeDecisionSheet = nil }
        ))
    }

    private func present(_ sheet: DecisionSheetController) {
        commitPendingEdits()
        guard let win = window, activeDecisionSheet == nil else { return }
        activeDecisionSheet = sheet
        sheet.present(from: win)
    }

    private func presentConflictSheet() {
        commitPendingEdits()
        guard let win = window, activeConflictSheet == nil, let conflict = state.currentConflict else { return }
        let sheet = ConflictSheetController(state: state, conflict: conflict) { [weak self] in
            self?.activeConflictSheet = nil
        }
        activeConflictSheet = sheet
        sheet.present(from: win)
    }

    @objc private func handleToastNotification(_ note: Notification) {
        guard let message = note.userInfo?["message"] as? String else { return }
        let actionTitle = note.userInfo?["actionTitle"] as? String
        guard let action = note.userInfo?["action"] as? ToastAction else {
            toastView.show(message: message)
            return
        }
        toastView.show(message: message, actionTitle: actionTitle, action: action.run, isValid: action.isValid)
    }

    // MARK: - NSTextFieldDelegate (Map Title)

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === mapTitleField, !textView.hasMarkedText() else { return false }
        // Esc commits the map title just like node text; ⌘Z undoes it (S7-10).
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(displayMode == .mindmap ? canvasView : outlineView)
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === mapTitleField else { return }
        scheduleOpenTitleDraft(field.stringValue)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === mapTitleField else { return }
        clearOpenTextDraft()
        window?.undoManager?.removeAllActions()
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            state.renameCurrentMap(title: trimmed)
        } else {
            field.stringValue = state.currentDocument.title
        }
        if obj.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue {
            window?.makeFirstResponder(displayMode == .mindmap ? canvasView : outlineView)
        }
    }

    // MARK: - MindmapCanvasDelegate

    func canvasDidSelectNode(_ nodeId: String?) { state.selectNode(nodeId) }
    func canvasDidSelectNodeByKeyboard(_ nodeId: String) {
        state.selectNode(nodeId)
        canvasView.reveal(nodeId: nodeId, insets: visibleCanvasInsets())
    }
    func canvasDidChangeZoom(_ zoom: CGFloat) { bottomToolbar.updateZoom(zoom) }
    func canvasDidAddChild(parentId: String) {
        if let newId = state.addChild(to: parentId) {
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            canvasView.beginInlineEditing(nodeId: newId)
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
        }
    }
    func canvasDidAddSibling(siblingId: String, before: Bool) {
        if let newId = state.addSibling(of: siblingId, before: before) {
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            canvasView.beginInlineEditing(nodeId: newId)
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
        }
    }
    func canvasDidRenameNode(_ nodeId: String, text: String) { state.renameNode(nodeId, text: text) }
    func canvasDidChangeOpenNodeText(_ nodeId: String, text: String) { scheduleOpenNodeDraft(nodeId: nodeId, text: text) }
    func canvasDidEndOpenNodeText() { clearOpenTextDraft() }
    func canvasDidDiscardEmptyFreshNode(_ nodeId: String) { state.discardFreshEmptyNode(nodeId) }
    func canvasIsFreshEmptyNode(_ nodeId: String) -> Bool { state.isFreshEmptyNode(nodeId) }
    func canvasDidRejectEmptyRename() { toastView.show(message: "Leerer Text nicht übernommen") }
    func canvasLastSelectedNodeId() -> String? { state.lastSelectedNodeId }
    func canvasDidDeleteNode(_ nodeId: String) { state.deleteNode(nodeId) }
    func canvasDidMoveNode(_ nodeId: String, toParentId: String, index: Int?, side: NodeSide?) {
        _ = state.moveNode(nodeId, toParentId: toParentId, index: index, side: side)
    }
    func canvasDidSetNodePosition(_ nodeId: String, position: CanvasPoint, moveSubtree: Bool) {
        state.setNodePosition(nodeId, position: position, moveSubtree: moveSubtree)
    }
    func canvasDidResetNodePosition(_ nodeId: String) { state.resetNodePosition(nodeId) }
    func canvasDidResetLayout() { state.resetLayout() }
    func canvasDidReorderSibling(_ nodeId: String, moveUp: Bool) { state.reorderSibling(nodeId, moveUp: moveUp) }
    func canvasDidToggleCollapse(_ nodeId: String) { state.toggleCollapse(nodeId) }
    func canvasDidSetCollapsed(_ nodeId: String, collapsed: Bool) { state.setCollapsed(nodeId, collapsed: collapsed) }
    func canvasDidToggleTaskChecked(_ nodeId: String) { state.toggleTaskChecked(nodeId) }
    func canvasDidToggleNodeTask(_ nodeId: String) { state.toggleNodeTask(nodeId) }
    func canvasDidSetColor(_ nodeId: String, color: NodeColorId?) { state.setNodeColor(nodeId, color: color) }
    func canvasDidCreateCrossLink(from fromId: String, to toId: String) {
        let created = state.addCrossLink(from: fromId, to: toId)
        toastView.setNotice(nil)
        updateNotice()
        toastView.show(message: created ? "Querverbindung erstellt" : "Querverbindung existiert bereits")
    }
    func canvasDidRequestStartCrossLink(from nodeId: String) {
        setDisplayMode(.mindmap)
        canvasView.startCrossLinkMode(from: nodeId)
        window?.makeFirstResponder(canvasView)
        updateNotice()
    }
    func canvasDidCancelCrossLink() {
        toastView.setNotice(nil)
        updateNotice()
    }
    func canvasDidSelectCrossLink(_ linkId: String?) {
        state.selectCrossLink(linkId)
    }
    func canvasDidUpdateCrossLinkLabel(_ linkId: String, label: String) {
        state.updateCrossLink(id: linkId, label: label)
    }
    func canvasDidReconnectCrossLink(_ linkId: String, end: CrossLinkEnd, toNodeId: String) {
        let res = state.reconnectCrossLink(id: linkId, end: end, toNodeId: toNodeId)
        if !res.ok {
            toastView.show(message: res.message ?? "Ungültiges Ziel für diese Querverbindung.")
        }
    }
    func canvasDidDeleteCrossLink(_ linkId: String) {
        state.removeCrossLink(id: linkId)
    }

    override func cancelOperation(_ sender: Any?) {
        if canvasView.isInCrossLinkMode {
            canvasView.cancelCrossLinkMode()
            return
        }
        if !inMapSearchBar.isHidden {
            closeInMapSearch()
        }
    }
    func canvasDidRequestFit() { fitCanvasToVisibleArea() }
    func canvasDidRequestShortcutsHelp() { showShortcutsHelp() }
    func canvasDidClickAttachment(nodeId: String, attachment: NodeAttachment) {
        openAttachmentLightbox(nodeId: nodeId, attachment: attachment)
    }
    func canvasDidClickPaperlessLink(_ link: PaperlessLink) {
        openPaperlessLink(link)
    }
    func canvasDidPasteImage(nodeId: String, data: Data) { attachImage(.png(data), to: nodeId) }
    func canvasDidRequestCopy() { copySelectedNode() }
    func canvasDidRequestCut() { cutSelectedNode() }
    func canvasDidRequestPaste() { pasteIntoSelectedNode() }
    func canvasDidRequestDuplicate() { duplicateSelectedNode() }
    func canvasDidRequestExpandAll() { expandAllNodes() }
    func canvasDidRequestAddMainBranch() { toolbarDidAddMainBranch() }

    // MARK: - OutlineViewDelegate

    func outlineDidSelectNode(_ nodeId: String?) { state.selectNode(nodeId) }
    func outlineDidRenameNode(_ nodeId: String, text: String) { state.renameNode(nodeId, text: text) }
    func outlineDidChangeOpenNodeText(_ nodeId: String, text: String) { scheduleOpenNodeDraft(nodeId: nodeId, text: text) }
    func outlineDidEndOpenNodeText() { clearOpenTextDraft() }
    func outlineDidDiscardEmptyFreshNode(_ nodeId: String) { state.discardFreshEmptyNode(nodeId) }
    func outlineIsFreshEmptyNode(_ nodeId: String) -> Bool { state.isFreshEmptyNode(nodeId) }
    func outlineDidRejectEmptyRename() { toastView.show(message: "Leerer Text nicht übernommen") }
    func outlineLastSelectedNodeId() -> String? { state.lastSelectedNodeId }
    func outlineDidToggleTaskChecked(_ nodeId: String) { state.toggleTaskChecked(nodeId) }
    func outlineDidToggleCollapse(_ nodeId: String) { state.toggleCollapse(nodeId) }
    func outlineDidSetCollapsed(_ nodeId: String, collapsed: Bool) { state.setCollapsed(nodeId, collapsed: collapsed) }
    func outlineDidSetColor(_ nodeId: String, color: NodeColorId?) { state.setNodeColor(nodeId, color: color) }
    func outlineDidAddChild(parentId: String) -> String? { state.addChild(to: parentId) }
    func outlineDidAddSibling(siblingId: String, before: Bool) -> String? { state.addSibling(of: siblingId, before: before) }
    func outlineDidIndentNode(_ nodeId: String) -> Bool { state.indentNode(nodeId) }
    func outlineDidOutdentNode(_ nodeId: String) -> Bool { state.outdentNode(nodeId) }
    func outlineDidReorderSibling(_ nodeId: String, moveUp: Bool) { state.reorderSibling(nodeId, moveUp: moveUp) }
    func outlineDidDeleteNode(_ nodeId: String) { state.deleteNode(nodeId) }
    func outlineDidRequestShortcutsHelp() { showShortcutsHelp() }
    func outlineDidRequestCopy() { copySelectedNode() }
    func outlineDidRequestCut() { cutSelectedNode() }
    func outlineDidRequestPaste() { pasteIntoSelectedNode() }

    // MARK: - SidebarViewDelegate

    func sidebarDidRequestToggleCollapse() { toggleSidebar() }

    func sidebarDidSelectMap(id: String) {
        commitPendingEdits()
        let wasSame = state.isMapOpen && state.currentDocument.id == id
        state.openMap(id: id)
        if wasSame {
            window?.makeFirstResponder(displayMode == .mindmap ? canvasView : outlineView)
        }
    }
    func sidebarDidRequestNewMap() { createNewMap() }
    func sidebarDidTogglePin(id: String, pinned: Bool) {
        state.setPinned(mapId: id, pinned: pinned)
    }
    func sidebarDidRequestRenameMap(summary: MapSummary) {
        commitPendingEdits()
        guard let win = window else { return }
        let sheet = RenameMapSheetController(
            currentTitle: summary.title,
            onSave: { [weak self] newTitle in
                self?.state.renameMap(id: summary.id, title: newTitle)
            },
            onDismiss: { [weak self] in
                self?.activeSheetController = nil
            }
        )
        activeSheetController = sheet
        sheet.present(from: win)
    }
    func sidebarDidRequestDuplicateMap(id: String) {
        commitPendingEdits()
        state.duplicateMap(id: id)
    }
    func sidebarDidRequestExportMap(summary: MapSummary) {
        commitPendingEdits()
        guard let win = window else { return }
        let sheet = DecisionSheetController(
            title: "„\(summary.title)“ exportieren",
            message: "Wähle das gewünschte Dateiformat für den Export.",
            laterTitle: "Abbrechen",
            choices: [
                DecisionSheetController.Choice(title: "Freeplane (.mm)", style: .pillNeutral) { [weak self] dialog in
                    dialog.close()
                    self?.exportSpecificMap(id: summary.id, format: "mm")
                },
                DecisionSheetController.Choice(title: "Markdown (.md)", style: .pillPrimary) { [weak self] dialog in
                    dialog.close()
                    self?.exportSpecificMap(id: summary.id, format: "md")
                }
            ],
            onClose: { [weak self] in self?.activeSheetController = nil }
        )
        activeSheetController = sheet
        sheet.present(from: win)
    }
    private func exportSpecificMap(id: String, format: String) {
        state.loadMapForExport(id: id) { [weak self] result in
            guard let self = self, let win = self.window else { return }
            switch result {
            case .failure(let err):
                self.toastView.show(message: err.userText("Mindmap konnte nicht geladen werden."))
            case .success(let loaded):
                let doc = loaded.document
                let panel = NSSavePanel()
                let isMarkdown = (format == "md")
                let base = isMarkdown ? "Als Markdown exportieren" : "Als Freeplane (.mm) exportieren"
                panel.allowedFileTypes = [format]
                panel.nameFieldStringValue = ImportExport.fileName(for: doc.title, extension: format)
                panel.message = loaded.isLastKnownCopy ? "\(base) (letzter bekannter Stand)" : base
                panel.beginSheetModal(for: win) { response in
                    guard response == .OK, let url = panel.url else { return }
                    if isMarkdown {
                        self.exportMarkdown(doc, to: url, isLastKnownCopy: loaded.isLastKnownCopy)
                    } else {
                        self.exportFreeplane(doc, to: url, isLastKnownCopy: loaded.isLastKnownCopy)
                    }
                }
            }
        }
    }
    func sidebarDidRequestDeleteMap(id: String) {
        commitPendingEdits()
        state.moveMapToTrash(id: id)
    }
    func sidebarDidSelectTrashItem(_ item: TrashItem) {
        commitPendingEdits()
        guard let win = window else { return }
        let sheet = TrashPreviewSheetController(
            item: item,
            loadDocument: { [weak self] completion in
                self?.state.loadTrashedMap(id: item.id, completion: completion)
            },
            onRestore: { [weak self] in
                self?.state.restoreTrashItem(id: item.id)
            },
            onDelete: { [weak self] in
                self?.sidebarDidRequestPermanentDeleteTrash(item: item)
            },
            onDismiss: { [weak self] in
                self?.activeSheetController = nil
            }
        )
        activeSheetController = sheet
        sheet.present(from: win)
    }
    func sidebarDidRequestRestoreTrash(id: String) {
        commitPendingEdits()
        state.restoreTrashItem(id: id)
    }

    func sidebarDidRequestPermanentDeleteTrash(item: TrashItem) {
        let message = item.nodeCount <= 1
            ? "„\(item.title)“ wird endgültig entfernt. Das lässt sich nicht rückgängig machen."
            : "„\(item.title)“ und alle \(item.nodeCount) Knoten werden entfernt. Das lässt sich nicht rückgängig machen."
        confirm(
            title: "Endgültig löschen?",
            message: message,
            confirmTitle: "Löschen"
        ) { [weak self] confirmed in
            if confirmed { self?.state.deleteTrashPermanently(id: item.id) }
        }
    }

    func sidebarDidRequestEmptyTrash() {
        let count = state.trashItems.count
        guard count > 0 else { return }
        let noun = count == 1 ? "1 Mindmap wird" : "\(count) Mindmaps werden"
        confirm(
            title: "Papierkorb leeren?",
            message: "\(noun) endgültig gelöscht. Das lässt sich nicht rückgängig machen.",
            confirmTitle: "Papierkorb leeren"
        ) { [weak self] confirmed in
            if confirmed { self?.state.emptyTrash() }
        }
    }

    /// The check once a minute leaves out the trash, so it may be older than the map that has just disappeared.
    func sidebarDidOpenTrash() {
        if state.isSidebarVisible, !state.isDemoMode { state.refreshTrash() }
    }

    func sidebarDidRequestSettings() { openServerSettings() }
    func sidebarDidRequestRetry() { state.retryLoading() }

    // MARK: - InspectorViewDelegate

    func inspectorDidRenameNode(_ nodeId: String, text: String) { state.renameNode(nodeId, text: text) }
    func inspectorDidChangeOpenNodeText(_ nodeId: String, text: String) { scheduleOpenNodeDraft(nodeId: nodeId, text: text) }
    func inspectorDidEndOpenNodeText() { clearOpenTextDraft() }
    func inspectorDidRejectEmptyRename() { toastView.show(message: "Leerer Text nicht übernommen") }
    func inspectorDidSetColor(_ nodeId: String, color: NodeColorId?) { state.setNodeColor(nodeId, color: color) }
    func inspectorDidToggleTask(_ nodeId: String) { state.toggleNodeTask(nodeId) }
    func inspectorDidToggleTaskChecked(_ nodeId: String) { state.toggleTaskChecked(nodeId) }
    func inspectorDidToggleCollapse(_ nodeId: String) { state.toggleCollapse(nodeId) }
    func inspectorDidUpdateNote(_ nodeId: String, note: String) { state.setNodeNote(nodeId, note: note) }
    func inspectorDidEndNote() { state.endNoteStep() }
    func inspectorDidRequestAddCrossLink(from nodeId: String) { canvasDidRequestStartCrossLink(from: nodeId) }
    func inspectorDidSelectCrossLinkTarget(nodeId: String) { jumpToNode(nodeId) }
    func inspectorDidUpdateCrossLink(id linkId: String, label: String, color: NodeColorId?) {
        state.updateCrossLink(id: linkId, label: label, color: color)
    }
    func inspectorDidRemoveCrossLink(id linkId: String) { state.removeCrossLink(id: linkId) }
    func inspectorDidRequestAttachImage(to nodeId: String) { attachImage(to: nodeId) }
    func inspectorDidRequestDrawSketch(to nodeId: String) { openSketchEditor(for: nodeId, existing: nil) }
    func inspectorDidClickAttachment(nodeId: String, attachment: NodeAttachment) {
        openAttachmentLightbox(nodeId: nodeId, attachment: attachment)
    }
    func inspectorDidRemoveAttachment(nodeId: String, attachment: NodeAttachment) {
        state.removeAttachment(from: nodeId, attachment: attachment)
    }
    func inspectorDidRequestLinkPaperless(to nodeId: String) { openPaperlessSearch(for: nodeId) }
    func inspectorDidOpenPaperlessLink(_ link: PaperlessLink) { openPaperlessLink(link) }
    func inspectorDidRemovePaperlessLink(nodeId: String, documentId: Int) {
        state.removePaperlessLink(from: nodeId, documentId: documentId)
    }
    func inspectorDidClose() { toggleInspector() }

    // MARK: - FloatingToolbarDelegate

    func toolbarDidZoomOut() { zoomOutCanvas() }
    func toolbarDidResetZoom() { resetZoomCanvas() }
    func toolbarDidSetZoom(_ zoom: CGFloat) { canvasView.setZoom(zoom) }
    func toolbarDidZoomIn() { zoomInCanvas() }
    func toolbarDidFit() { fitCanvasToVisibleArea() }
    func toolbarDidResetLayout() { resetLayoutToAuto() }
    func toolbarDidAddMainBranch() {
        commitPendingEdits()
        if let newId = state.addChild(to: state.currentDocument.rootId) {
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
            canvasView.beginInlineEditing(nodeId: newId)
            canvasView.reveal(nodeId: newId, insets: visibleCanvasInsets())
        }
    }
    func toolbarDidAddChild() { addChildToSelected() }
    func toolbarDidAddSibling() { addSiblingToSelected() }
    func toolbarDidEditNode() { editSelectedNode() }
    func toolbarDidToggleTaskChecked() { toggleSelectedTaskChecked() }
    func toolbarDidSelectColor(_ color: NodeColorId?) {
        commitPendingEdits()
        guard let sel = state.selectedNodeId else { return }
        state.setNodeColor(sel, color: color)
    }
    func toolbarDidToggleCollapse() { toggleSelectedCollapse() }
    func toolbarDidStartCrossLink() { startCrossLinkFromSelected() }
    func toolbarDidDeleteNode() { deleteSelectedNode() }

    // MARK: - Benchmark Accessors (used only by `--run-benchmarks`)

    var benchmarkCanvasView: MindmapCanvasView { canvasView }
    var benchmarkOutlineView: OutlineView { outlineView }
    var benchmarkInspectorView: InspectorView { inspectorView }

    /// What the user is being told at the bottom of the window.
    var benchmarkToast: String { toastView.shownText ?? "" }

    #if DEBUG
    /// For `ImageSelfCheck` and `PanelSelfCheck`.
    var checkSidebarView: SidebarView { sidebarView }
    var checkLeadingCapsule: NSView { leadingCapsule }
    var checkTrailingCapsule: NSView { trailingCapsule }
    var checkBottomToolbar: NSView { bottomToolbar }
    func checkShowTrash() { showTrash() }
    func checkSetFullScreenChrome(_ fullScreen: Bool) {
        isInFullScreen = fullScreen
        updateWindowButtonPlacement()
        updateTopbarBackdropCapsules()
    }
    #endif

    /// True while files are being read or written.
    var benchmarkHasFileJobs: Bool { fileJobs.wait(timeout: .now()) != .success }

    func benchmarkInMapSearch(query: String, jump: Bool) -> Int {
        inMapSearchDebounce?.cancel()
        inMapSearchBar.isHidden = false
        inMapSearchBar.searchBox.stringValue = query
        updateInMapSearchResults(jump: jump)
        return inMapSearchMatches.count
    }

    /// True while the server is asked once a minute.
    var benchmarkIsChecking: Bool { checkTimer != nil }

    func benchmarkTeardown() {
        stopChecking()
        memoryPressure?.cancel()
        memoryPressure = nil
        inMapSearchDebounce?.cancel()
        inMapSearchDebounce = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        window?.orderOut(nil)
        window?.close()
    }

    /// Quick startup smoke test for the packaged x86_64 Release binary (F6-13).
    func runSmokeTest(completion: @escaping (Bool) -> Void) {
        guard let win = window, let content = win.contentView else {
            fputs("ERROR: [smoke-test] missing main window\n", stderr)
            completion(false)
            return
        }
        state.activateDemoModeForScreenshots()
        win.appearance = NSAppearance(named: .aqua)
        win.setContentSize(NSSize(width: 1280, height: 800))
        win.orderFrontRegardless()
        syncAllViews()
        content.layoutSubtreeIfNeeded()
        fitCanvasToVisibleArea()
        content.displayIfNeeded()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let hasNodes = !self.state.currentDocument.nodes.isEmpty
            let rendered = content.bitmapImageRepForCachingDisplay(in: content.bounds) != nil
            self.setDisplayMode(.outline)
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            self.setDisplayMode(.mindmap)
            let ok = hasNodes && rendered
            fputs("[smoke-test] nodes=\(self.state.currentDocument.nodes.count) rendered=\(rendered) ok=\(ok)\n", stderr)
            completion(ok)
        }
    }

    /// Runs the full AppKit self-check suite independently of optional screenshot rendering (F6-13).
    func runSelfChecks(savingTo outputDirectory: URL, completion: @escaping (Bool) -> Void) {
        guard let win = window, let content = win.contentView else {
            completion(false)
            return
        }
        do {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        } catch {
            fputs("ERROR: Could not create self-check directory: \(error)\n", stderr)
            completion(false)
            return
        }
        state.activateDemoModeForScreenshots()
        win.setContentSize(NSSize(width: 1280, height: 800))
        win.orderFrontRegardless()
        syncAllViews()
        content.layoutSubtreeIfNeeded()
        fitCanvasToVisibleArea()
        content.displayIfNeeded()

        #if DEBUG
        var allOk = CanvasSelfCheck.run(savingTo: outputDirectory)
        Timer.scheduledTimer(withTimeInterval: 0.01, repeats: false) { _ in
            allOk = OutlineSelfCheck.leavingNoTraces {
                [
                    SelfCheckWatchdog.watch("image-check", seconds: 150) { ImageSelfCheck.run(savingTo: outputDirectory) },
                    SelfCheckWatchdog.watch("panel-check", seconds: 90) { PanelSelfCheck.run(savingTo: outputDirectory) },
                    SelfCheckWatchdog.watch("sidebar-window-check", seconds: 30) { PanelSelfCheck.runSidebarWindowCheck(of: self) },
                    SelfCheckWatchdog.watch("outline-check", seconds: 150) { OutlineSelfCheck.run(savingTo: outputDirectory) },
                    SelfCheckWatchdog.watch("menu-check", seconds: 30) { PanelSelfCheck.runMenu(of: self) }
                ].allSatisfy { $0 }
            } && allOk
            completion(allOk)
        }
        #else
        completion(true)
        #endif
    }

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
        win.setContentSize(NSSize(width: 1280, height: 800))
        win.orderFrontRegardless()

        var allOk = true

        func renderShot(
            name: String,
            appearance: NSAppearance.Name,
            showInspector: Bool,
            selectedNodeId: String?,
            selectedLinkId: String? = nil,
            mode: DisplayMode = .mindmap,
            sidebarCollapsed: Bool = false,
            next: @escaping () -> Void
        ) {
            NSApp.appearance = NSAppearance(named: appearance)
            win.appearance = NSAppearance(named: appearance)

            displayMode = mode
            state.isSidebarVisible = !sidebarCollapsed
            sidebarView.setCollapsed(sidebarCollapsed, animated: false)
            isInspectorVisible = showInspector
            inspectorView.isHidden = !showInspector
            if let linkId = selectedLinkId {
                state.selectCrossLink(linkId)
            } else {
                state.selectNode(selectedNodeId)
            }
            updateWindowButtonPlacement()

            syncAllViews()
            content.layoutSubtreeIfNeeded()
            fitCanvasToVisibleArea()
            updateTopbarBackdropCapsules()
            content.displayIfNeeded()

            let materialCount = GlassBudgetCheck.countVisibleMaterials(in: content)
            if materialCount > 5 {
                fputs("ERROR: Too many NSVisualEffectViews visible in \(name): \(materialCount) > 5\n", stderr)
                allOk = false
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                content.layoutSubtreeIfNeeded()
                self.updateTopbarBackdropCapsules()
                content.displayIfNeeded()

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

        /// Captures a live mid-animation frame while the sidebar springs from wide to narrow.
        /// Tries composited `screencapture` first, falling back to rendering the Core Animation presentation tree.
        func renderMidAnimationShot(name: String, next: @escaping () -> Void) {
            NSApp.appearance = NSAppearance(named: .aqua)
            win.appearance = NSAppearance(named: .aqua)
            displayMode = .mindmap
            state.isSidebarVisible = true
            sidebarView.setCollapsed(false, animated: false)
            isInspectorVisible = false
            inspectorView.isHidden = true
            state.selectNode(nil)
            updateWindowButtonPlacement()
            syncAllViews()
            content.layoutSubtreeIfNeeded()
            fitCanvasToVisibleArea()
            updateTopbarBackdropCapsules()
            content.displayIfNeeded()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                #if DEBUG
                let previousForced = Motion.forcedReduced
                Motion.forcedReduced = false
                #endif
                self.toggleSidebar()
                CATransaction.flush()

                // Freeze the Core Animation clock at ~110 ms into Spring.shell (~50% glide) so the
                // composited WindowServer capture shows the true mid-animation frame deterministically.
                let hostLayer = content.layer
                let frozenTime = hostLayer.map { $0.convertTime(CACurrentMediaTime(), from: nil) + 0.11 }
                if let layer = hostLayer, let time = frozenTime {
                    layer.speed = 0
                    layer.timeOffset = time
                    CATransaction.flush()
                }

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    let target = outputDirectory.appendingPathComponent(name)
                    var captured = false

                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    task.arguments = ["-x", "-o", "-l", String(win.windowNumber), target.path]
                    if (try? task.run()) != nil {
                        task.waitUntilExit()
                        if task.terminationStatus == 0,
                           let attrs = try? FileManager.default.attributesOfItem(atPath: target.path),
                           let size = attrs[.size] as? NSNumber,
                           size.intValue > 1000 {
                            captured = true
                        }
                    }

                    if !captured, let layer = hostLayer?.presentation() ?? hostLayer {
                        let scale = win.backingScaleFactor
                        let pxW = max(1, Int((content.bounds.width * scale).rounded()))
                        let pxH = max(1, Int((content.bounds.height * scale).rounded()))
                        if let rep = NSBitmapImageRep(
                            bitmapDataPlanes: nil,
                            pixelsWide: pxW,
                            pixelsHigh: pxH,
                            bitsPerSample: 8,
                            samplesPerPixel: 4,
                            hasAlpha: true,
                            isPlanar: false,
                            colorSpaceName: .deviceRGB,
                            bytesPerRow: 0,
                            bitsPerPixel: 0
                        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                            ctx.cgContext.scaleBy(x: scale, y: scale)
                            layer.render(in: ctx.cgContext)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                do {
                                    try png.write(to: target, options: .atomic)
                                    captured = true
                                } catch {
                                    fputs("ERROR: Failed writing \(name): \(error)\n", stderr)
                                }
                            }
                        }
                    }

                    if let layer = hostLayer {
                        layer.speed = 1
                        layer.timeOffset = 0
                        layer.beginTime = 0
                        CATransaction.flush()
                    }

                    if !captured {
                        fputs("ERROR: Could not capture mid-animation frame \(name)\n", stderr)
                        allOk = false
                    }

                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                        #if DEBUG
                        Motion.forcedReduced = previousForced
                        #endif
                        next()
                    }
                }
            }
        }

        func renderDialogShot(
            name: String,
            controller: NSWindowController,
            next: @escaping () -> Void
        ) {
            guard let panel = controller.window, let view = panel.contentView else {
                allOk = false
                next()
                return
            }
            NSApp.appearance = NSAppearance(named: .aqua)
            panel.appearance = NSAppearance(named: .aqua)
            panel.orderFrontRegardless()
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let bounds = view.bounds
                if let rep = view.bitmapImageRepForCachingDisplay(in: bounds) {
                    view.cacheDisplay(in: bounds, to: rep)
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
                } else {
                    allOk = false
                }
                panel.orderOut(nil)
                next()
            }
        }

        func finish() {
            completion(allOk)
        }

        renderShot(name: "macos-light-main.png", appearance: .aqua, showInspector: false, selectedNodeId: nil) {
            renderShot(name: "macos-dark-main.png", appearance: .darkAqua, showInspector: false, selectedNodeId: nil) {
                renderShot(name: "macos-light-sidebar-collapsed.png", appearance: .aqua, showInspector: false, selectedNodeId: nil, sidebarCollapsed: true) {
                    renderShot(name: "macos-dark-sidebar-collapsed.png", appearance: .darkAqua, showInspector: false, selectedNodeId: nil, sidebarCollapsed: true) {
                        renderMidAnimationShot(name: "macos-light-sidebar-animating.png") {
                            renderShot(name: "macos-light-inspector.png", appearance: .aqua, showInspector: true, selectedNodeId: "d_n2") {
                                renderShot(name: "macos-light-outline.png", appearance: .aqua, showInspector: false, selectedNodeId: "d_n2", mode: .outline) {
                                    let settings = ServerSettingsSheetController(state: self.state, onSave: { _, _ in }, onDismiss: {})
                                    renderDialogShot(name: "macos-dialog-settings.png", controller: settings) {
                                        let search = GlobalSearchSheetController(state: self.state) { _ in }
                                        renderDialogShot(name: "macos-dialog-search.png", controller: search) {
                                            let history = HistorySheetController(state: self.state) {}
                                            renderDialogShot(name: "macos-dialog-history.png", controller: history) {
                                                let shortcuts = ShortcutsHelpSheetController {}
                                                renderDialogShot(name: "macos-dialog-shortcuts.png", controller: shortcuts) {
                                                    self.state.activateCrossLinksShowcaseForScreenshots()
                                                    renderShot(
                                                        name: "macos-light-crosslinks.png",
                                                        appearance: .aqua,
                                                        showInspector: false,
                                                        selectedNodeId: nil,
                                                        selectedLinkId: "link_stack"
                                                    ) {
                                                        renderShot(
                                                            name: "macos-dark-crosslinks.png",
                                                            appearance: .darkAqua,
                                                            showInspector: false,
                                                            selectedNodeId: nil,
                                                            selectedLinkId: "link_stack"
                                                        ) {
                                                            finish()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Serial background worker on an 8 MB stack thread so deep Markdown/Freeplane trees never overflow 512 KB GCD stacks (F2-12).
private final class LargeStackWorker {
    private let condition = NSCondition()
    private var jobs: [() -> Void] = []
    private var started = false

    func async(_ work: @escaping () -> Void) {
        condition.lock()
        jobs.append(work)
        if !started {
            started = true
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "de.cvl.mindmap-mac.files"
            thread.stackSize = 8 * 1024 * 1024
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        condition.signal()
        condition.unlock()
    }

    private func run() {
        while true {
            condition.lock()
            while jobs.isEmpty { condition.wait() }
            let job = jobs.removeFirst()
            condition.unlock()
            autoreleasepool { job() }
        }
    }
}
