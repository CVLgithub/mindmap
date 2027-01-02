import AppKit
import Darwin
import MindmapCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Reads settings and drafts, so it is only made once the app has started and really needs it.
    private lazy var state = AppState()
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // CI measurement of memory and idle CPU, see `scripts/efficiency.py`
        let probe = argumentValue(after: "--efficiency-probe").map {
            EfficiencyProbe(
                scenario: $0, server: argumentValue(after: "--probe-server"), outputPath: argumentValue(after: "--probe-output")
            )
        }
        if let probe = probe, probe.isBare { return probe.startBare() }

        buildMainMenu()

        // Internal watchdog probe for heavy benchmarks (e.g. unoptimized 5,000-node OutlineView)
        if let probeName = argumentValue(after: "--benchmark-probe"),
           let outputPath = argumentValue(after: "--probe-output") {
            let outputURL = URL(fileURLWithPath: outputPath)
            DispatchQueue.main.async {
                let success = PerformanceBenchmarkRunner.runProbe(named: probeName, to: outputURL)
                exit(success ? 0 : 1)
            }
            return
        }

        // Headless CI benchmark mode: `MindmapMac --run-benchmarks /path/to/output.json [--skip-outline-5000]`
        if let outputPath = argumentValue(after: "--run-benchmarks") {
            let outputURL = URL(fileURLWithPath: outputPath)
            let skipOutline5000 = CommandLine.arguments.contains("--skip-outline-5000")
            DispatchQueue.main.async {
                let success = PerformanceBenchmarkRunner.runAndWrite(to: outputURL, skipOutline5000: skipOutline5000)
                exit(success ? 0 : 1)
            }
            return
        }

        // The maps for the measurement
        if let mapsPath = argumentValue(after: "--write-efficiency-maps") {
            exit(EfficiencyMaps.write(to: URL(fileURLWithPath: mapsPath, isDirectory: true)) ? 0 : 1)
        }

        let isHeadless = probe != nil
            || argumentValue(after: "--render-demo-screenshots") != nil
            || argumentValue(after: "--self-check") != nil
            || CommandLine.arguments.contains("--smoke-test")
        if !isHeadless, let bundleId = Bundle.main.bundleIdentifier {
            let myPid = ProcessInfo.processInfo.processIdentifier
            // Ignore stale or already-exiting LaunchServices entries (e.g. right after a Sparkle update relaunch).
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .first(where: { $0.processIdentifier > 0 && $0.processIdentifier != myPid && !$0.isTerminated && kill($0.processIdentifier, 0) == 0 }) {
                running.activate(options: [.activateIgnoringOtherApps])
                NSApp.terminate(nil)
                return
            }
        }

        applyAppearance()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applyAppearance),
            name: AppState.appearanceDidChangeNotification,
            object: state
        )

        let controller = MainWindowController(state: state)
        mainWindowController = controller

        // Release package startup smoke test: `MindmapMac --smoke-test` (F6-13)
        if CommandLine.arguments.contains("--smoke-test") {
            controller.runSmokeTest { success in
                exit(success ? 0 : 1)
            }
            return
        }

        // Dedicated CI self-check suite: `MindmapMac --self-check /path/to/dir` (F6-13)
        if let dirPath = argumentValue(after: "--self-check") {
            let outputURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            controller.runSelfChecks(savingTo: outputURL) { success in
                exit(success ? 0 : 1)
            }
            return
        }

        // Headless CI screenshot mode: `MindmapMac --render-demo-screenshots /path/to/dir`
        if let dirPath = argumentValue(after: "--render-demo-screenshots") {
            let outputURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            controller.captureDemoScreenshots(to: outputURL) { success in
                exit(success ? 0 : 1)
            }
            return
        }

        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let probe = probe {
            probe.start(controller)
        } else {
            // Defer past the first window paint so startup stays snappy; headless/probe modes never start Sparkle.
            DispatchQueue.main.async {
                AppUpdater.shared.start()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return argumentValue(after: "--render-demo-screenshots") == nil
            && argumentValue(after: "--self-check") == nil
            && !CommandLine.arguments.contains("--smoke-test")
            && argumentValue(after: "--run-benchmarks") == nil
            && argumentValue(after: "--benchmark-probe") == nil
    }

    /// Text being typed is taken over and sent. Nobody gets asked unless something would really be lost.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = mainWindowController else { return .terminateNow }
        var answer: Bool?
        var isWaiting = false
        controller.prepareToQuit { mayQuit in
            answer = mayQuit
            if isWaiting { sender.reply(toApplicationShouldTerminate: mayQuit) }
        }
        if let answer = answer { return answer ? .terminateNow : .terminateCancel }
        isWaiting = true
        return .terminateLater
    }

    @objc private func applyAppearance() {
        switch state.appearanceMode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func argumentValue(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }

    // MARK: - German Main Menu (DESIGN.md §6.4 & §7.2)

    private func buildMainMenu() {
        let mainMenu = NSMenu()

        // 1. Mindmap (App menu)
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Mindmap")
        appMenu.addItem(withTitle: "Über Mindmap", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let updates = NSMenuItem(title: "Nach Updates suchen…", action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updates.target = self
        appMenu.addItem(updates)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: "Einstellungen…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Mindmap ausblenden", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Andere ausblenden", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Alle einblenden", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Mindmap beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2. Ablage
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Ablage")
        addItem(to: fileMenu, title: "Neue Mindmap", action: #selector(menuNewMap), key: "n")
        addItem(to: fileMenu, title: "Neue Schnellnotiz", action: #selector(menuQuickNote), key: "N", modifiers: [.command, .shift])
        addItem(to: fileMenu, title: "Jetzt sichern", action: #selector(menuSaveNow), key: "s")
        fileMenu.addItem(.separator())

        let importItem = NSMenuItem(title: "Importieren", action: nil, keyEquivalent: "")
        let importMenu = NSMenu(title: "Importieren")
        addItem(to: importMenu, title: "Markdown (.md)…", action: #selector(menuImportMarkdown), key: "")
        addItem(to: importMenu, title: "Freeplane (.mm)…", action: #selector(menuImportFreeplane), key: "")
        importItem.submenu = importMenu
        fileMenu.addItem(importItem)

        let exportItem = NSMenuItem(title: "Exportieren", action: nil, keyEquivalent: "")
        let exportMenu = NSMenu(title: "Exportieren")
        addItem(to: exportMenu, title: "Markdown (.md)…", action: #selector(menuExportMarkdown), key: "")
        addItem(to: exportMenu, title: "Freeplane (.mm)…", action: #selector(menuExportFreeplane), key: "")
        exportMenu.addItem(.separator())
        addItem(to: exportMenu, title: "Bild (PNG)…", action: #selector(menuExportPNG), key: "")
        addItem(to: exportMenu, title: "PDF-Dokument (.pdf)…", action: #selector(menuExportPDF), key: "")
        exportMenu.addItem(.separator())
        addItem(to: exportMenu, title: "Sicherung aller Mindmaps…", action: #selector(menuExportZip), key: "")
        exportItem.submenu = exportMenu
        fileMenu.addItem(exportItem)

        fileMenu.addItem(.separator())
        addItem(to: fileMenu, title: "Drucken…", action: #selector(menuPrint), key: "p")
        addItem(to: fileMenu, title: "Verlauf…", action: #selector(menuShowHistory), key: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Fenster schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // 3. Bearbeiten
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Bearbeiten")
        addItem(to: editMenu, title: "Rückgängig", action: #selector(menuUndo), key: "z")
        addItem(to: editMenu, title: "Wiederholen", action: #selector(menuRedo), key: "Z", modifiers: [.command, .shift])
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        addItem(to: editMenu, title: "Knoten duplizieren", action: #selector(menuDuplicateNode), key: "d")
        addItem(to: editMenu, title: "Bild aus Zwischenablage anhängen", action: #selector(menuPasteImage), key: "V", modifiers: [.command, .shift])
        editMenu.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        addItem(to: editMenu, title: "In dieser Mindmap suchen…", action: #selector(menuFindInMap), key: "f")
        addItem(to: editMenu, title: "Weitersuchen", action: #selector(menuFindNext), key: "g")
        addItem(to: editMenu, title: "Vorheriges Ergebnis", action: #selector(menuFindPrevious), key: "G", modifiers: [.command, .shift])
        addItem(to: editMenu, title: "In allen Mindmaps suchen…", action: #selector(menuGlobalSearch), key: "k")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 4. Knoten (unmodified single keys like Tab, Return, Backspace are handled by MindmapCanvasView.keyDown
        // so they never hijack typing in text fields)
        let nodeItem = NSMenuItem()
        let nodeMenu = NSMenu(title: "Knoten")
        addItem(to: nodeMenu, title: "Kind anlegen (Tab)", action: #selector(menuAddChild), key: "")
        addItem(to: nodeMenu, title: "Daneben anlegen (↵)", action: #selector(menuAddSibling), key: "")
        addItem(to: nodeMenu, title: "Knoten bearbeiten (Leertaste)", action: #selector(menuEditNode), key: "")
        nodeMenu.addItem(.separator())
        addItem(to: nodeMenu, title: "Als erledigt markieren", action: #selector(menuToggleDone), key: "\r", modifiers: [.command])
        addItem(to: nodeMenu, title: "Einklappen / Ausklappen", action: #selector(menuToggleCollapse), key: "")
        addItem(to: nodeMenu, title: "Querverbindung anlegen", action: #selector(menuStartCrossLink), key: "l")
        addItem(to: nodeMenu, title: "Position zurücksetzen", action: #selector(menuResetNodePosition), key: "")
        nodeMenu.addItem(.separator())
        addItem(to: nodeMenu, title: "Bild hinzufügen…", action: #selector(menuAttachImage), key: "")
        addItem(to: nodeMenu, title: "Skizze zeichnen…", action: #selector(menuDrawSketch), key: "")
        addItem(to: nodeMenu, title: "Paperless-Dokument verknüpfen…", action: #selector(menuLinkPaperless), key: "")
        nodeMenu.addItem(.separator())
        addItem(to: nodeMenu, title: "Knoten löschen (⌫)", action: #selector(menuDeleteNode), key: "")
        nodeItem.submenu = nodeMenu
        mainMenu.addItem(nodeItem)

        // 5. Ansicht
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "Ansicht")
        addItem(to: viewMenu, title: "Mindmap / Gliederung umschalten", action: #selector(menuToggleDisplayMode), key: "o", modifiers: [.command, .option])
        addItem(to: viewMenu, title: "Seitenleiste ein-/ausblenden", action: #selector(menuToggleSidebar), key: "s", modifiers: [.command, .option])
        addItem(to: viewMenu, title: "Details ein-/ausblenden", action: #selector(menuToggleInspector), key: "i", modifiers: [.command, .option])
        addItem(to: viewMenu, title: "Glas-Effekt ein-/ausschalten", action: #selector(menuToggleGlass), key: "g", modifiers: [.command, .option])
        viewMenu.addItem(.separator())
        addItem(to: viewMenu, title: "Vergrößern", action: #selector(menuZoomIn), key: "+")
        addItem(to: viewMenu, title: "Verkleinern", action: #selector(menuZoomOut), key: "-")
        addItem(to: viewMenu, title: "Originalgröße (100 %)", action: #selector(menuZoomReset), key: "0")
        addItem(to: viewMenu, title: "Einpassen (⇧1)", action: #selector(menuFit), key: "0", modifiers: [.command, .option])
        addItem(to: viewMenu, title: "Automatisch anordnen", action: #selector(menuResetLayout), key: "L", modifiers: [.command, .shift])
        viewMenu.addItem(.separator())
        let fullScreenItem = NSMenuItem(title: "Vollbild ein-/ausschalten", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreenItem.keyEquivalentModifierMask = [.command, .control]
        viewMenu.addItem(fullScreenItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // 6. Fenster
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Fenster")
        windowMenu.addItem(withTitle: "Im Dock ablegen", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoomen", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        // 7. Hilfe
        let helpItem = NSMenuItem()
        let helpMenu = NSMenu(title: "Hilfe")
        addItem(to: helpMenu, title: "Tastenkürzel anzeigen (?)", action: #selector(menuShowShortcuts), key: "/", modifiers: [.command, .shift])
        helpItem.submenu = helpMenu
        mainMenu.addItem(helpItem)
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    private func addItem(
        to menu: NSMenu,
        title: String,
        action: Selector,
        key: String,
        modifiers: NSEvent.ModifierFlags = [.command]
    ) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        menu.addItem(item)
    }

    // MARK: - Menu Validation & Dispatch (S5-11)

    /// Actions that mutate the open map and must be disabled behind any modal sheet.
    private static let mutatingMapActions: Set<Selector> = [
        #selector(AppDelegate.menuNewMap), #selector(AppDelegate.menuQuickNote),
        #selector(AppDelegate.menuImportMarkdown), #selector(AppDelegate.menuImportFreeplane),
        #selector(AppDelegate.menuPasteImage), #selector(AppDelegate.menuDuplicateNode),
        #selector(AppDelegate.menuAddChild), #selector(AppDelegate.menuAddSibling),
        #selector(AppDelegate.menuEditNode), #selector(AppDelegate.menuToggleDone),
        #selector(AppDelegate.menuToggleCollapse), #selector(AppDelegate.menuStartCrossLink),
        #selector(AppDelegate.menuAttachImage), #selector(AppDelegate.menuDrawSketch),
        #selector(AppDelegate.menuLinkPaperless), #selector(AppDelegate.menuDeleteNode),
        #selector(AppDelegate.menuResetNodePosition), #selector(AppDelegate.menuResetLayout)
    ]

    private static let requiresMapActions: Set<Selector> = [
        #selector(AppDelegate.menuSaveNow), #selector(AppDelegate.menuPrint),
        #selector(AppDelegate.menuExportMarkdown), #selector(AppDelegate.menuExportFreeplane),
        #selector(AppDelegate.menuExportPNG), #selector(AppDelegate.menuExportPDF),
        #selector(AppDelegate.menuShowHistory), #selector(AppDelegate.menuPasteImage),
        #selector(AppDelegate.menuFindInMap), #selector(AppDelegate.menuFindNext), #selector(AppDelegate.menuFindPrevious),
        #selector(AppDelegate.menuDuplicateNode),
        #selector(AppDelegate.menuAddChild), #selector(AppDelegate.menuAddSibling), #selector(AppDelegate.menuEditNode),
        #selector(AppDelegate.menuToggleDone), #selector(AppDelegate.menuToggleCollapse), #selector(AppDelegate.menuStartCrossLink),
        #selector(AppDelegate.menuAttachImage), #selector(AppDelegate.menuDrawSketch), #selector(AppDelegate.menuLinkPaperless),
        #selector(AppDelegate.menuDeleteNode), #selector(AppDelegate.menuToggleDisplayMode), #selector(AppDelegate.menuToggleInspector),
        #selector(AppDelegate.menuZoomIn), #selector(AppDelegate.menuZoomOut), #selector(AppDelegate.menuZoomReset), #selector(AppDelegate.menuFit),
        #selector(AppDelegate.menuResetNodePosition), #selector(AppDelegate.menuResetLayout)
    ]

    private static let requiresSelectionActions: Set<Selector> = [
        #selector(AppDelegate.menuAddChild), #selector(AppDelegate.menuAddSibling), #selector(AppDelegate.menuEditNode),
        #selector(AppDelegate.menuToggleDone), #selector(AppDelegate.menuToggleCollapse), #selector(AppDelegate.menuStartCrossLink),
        #selector(AppDelegate.menuAttachImage), #selector(AppDelegate.menuDrawSketch), #selector(AppDelegate.menuLinkPaperless),
        #selector(AppDelegate.menuDeleteNode), #selector(AppDelegate.menuDuplicateNode),
        #selector(AppDelegate.menuResetNodePosition)
    ]

    private static let forbiddenOnRootActions: Set<Selector> = [
        #selector(AppDelegate.menuAddSibling), #selector(AppDelegate.menuDeleteNode),
        #selector(AppDelegate.menuDuplicateNode)
    ]

    /// Only for the canvas, the outline has neither zoom nor positions (DESIGN.md §6.4).
    private static let canvasActions: Set<Selector> = [
        #selector(AppDelegate.menuZoomIn), #selector(AppDelegate.menuZoomOut), #selector(AppDelegate.menuZoomReset),
        #selector(AppDelegate.menuFit), #selector(AppDelegate.menuResetLayout)
    ]

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        let sheetOpen = mainWindowController?.hasOpenSheet ?? false

        // Toggle checkmarks with fixed titles so menus never jump (S5-11).
        if action == #selector(AppDelegate.menuToggleSidebar) {
            menuItem.state = state.isSidebarVisible ? .on : .off
            return !sheetOpen
        }
        if action == #selector(AppDelegate.menuToggleInspector) {
            menuItem.state = (mainWindowController?.isInspectorShown ?? false) ? .on : .off
            return state.isMapOpen && !sheetOpen
        }
        if action == #selector(AppDelegate.menuToggleGlass) {
            menuItem.state = GlassEnvironment.shared.isWanted ? .on : .off
            return true
        }

        // Dynamic undo/redo action names (S5-11).
        if action == #selector(AppDelegate.menuUndo) {
            if let name = mainWindowController?.activeUndoActionName {
                menuItem.title = "Rückgängig: \(name)"
            } else {
                menuItem.title = "Rückgängig"
            }
            return mainWindowController?.canUndoActiveContext ?? false
        }
        if action == #selector(AppDelegate.menuRedo) {
            if let name = mainWindowController?.activeRedoActionName {
                menuItem.title = "Wiederholen: \(name)"
            } else {
                menuItem.title = "Wiederholen"
            }
            return mainWindowController?.canRedoActiveContext ?? false
        }

        if sheetOpen { return false }
        if action == #selector(AppDelegate.menuCheckForUpdates) { return AppUpdater.shared.isAvailable }
        if Self.requiresMapActions.contains(action) && !state.isMapOpen { return false }
        if Self.canvasActions.contains(action) && mainWindowController?.isCanvasShown != true { return false }

        if Self.requiresSelectionActions.contains(action) {
            if state.selectedNodeId == nil, state.selectedLinkId != nil,
               (action == #selector(AppDelegate.menuDeleteNode) || action == #selector(AppDelegate.menuEditNode)) {
                return true
            }
            guard let selId = state.selectedNodeId, let selNode = state.currentDocument.nodes[selId] else {
                return false
            }
            let isRoot = (selId == state.currentDocument.rootId)
            if isRoot && Self.forbiddenOnRootActions.contains(action) { return false }
            if action == #selector(AppDelegate.menuToggleCollapse) && selNode.childIds.isEmpty { return false }
            if action == #selector(AppDelegate.menuResetNodePosition) && selNode.manualPosition != true { return false }
        }
        if action == #selector(AppDelegate.menuResetLayout) { return state.hasManualPositions }
        return true
    }

    @objc private func menuDuplicateNode() { mainWindowController?.duplicateSelectedNode() }

    @objc private func menuCheckForUpdates() { AppUpdater.shared.check() }
    @objc private func menuOpenSettings() { mainWindowController?.openServerSettings() }
    @objc private func menuNewMap() { mainWindowController?.createNewMap() }
    @objc private func menuQuickNote() { mainWindowController?.createQuickNote() }
    @objc private func menuSaveNow() { mainWindowController?.saveNow() }
    @objc private func menuPrint() { mainWindowController?.printCurrentMap() }
    @objc private func menuImportMarkdown() { mainWindowController?.importMarkdownFile() }
    @objc private func menuImportFreeplane() { mainWindowController?.importFreeplaneFile() }
    @objc private func menuExportMarkdown() { mainWindowController?.exportMarkdownFile() }
    @objc private func menuExportFreeplane() { mainWindowController?.exportFreeplaneFile() }
    @objc private func menuExportPNG() { mainWindowController?.exportPNGFile() }
    @objc private func menuExportPDF() { mainWindowController?.exportPDFFile() }
    @objc private func menuExportZip() { mainWindowController?.exportAllMapsZip() }
    @objc private func menuShowHistory() { mainWindowController?.openHistorySheet() }
    @objc private func menuUndo() { mainWindowController?.performUndo() }
    @objc private func menuRedo() { mainWindowController?.performRedo() }
    @objc private func menuPasteImage() { mainWindowController?.pasteImageFromClipboard() }
    @objc private func menuFindInMap() { mainWindowController?.openInMapSearch() }
    @objc private func menuFindNext() { mainWindowController?.findNextInMap() }
    @objc private func menuFindPrevious() { mainWindowController?.findPreviousInMap() }
    @objc private func menuGlobalSearch() { mainWindowController?.openGlobalSearch() }
    @objc private func menuAddChild() { mainWindowController?.addChildToSelected() }
    @objc private func menuAddSibling() { mainWindowController?.addSiblingToSelected() }
    @objc private func menuEditNode() { mainWindowController?.editSelectedNode() }
    @objc private func menuToggleDone() { mainWindowController?.toggleSelectedTaskChecked() }
    @objc private func menuToggleCollapse() { mainWindowController?.toggleSelectedCollapse() }
    @objc private func menuStartCrossLink() { mainWindowController?.startCrossLinkFromSelected() }
    @objc private func menuResetNodePosition() { mainWindowController?.resetSelectedNodePosition() }
    @objc private func menuAttachImage() { mainWindowController?.attachImageToSelected() }
    @objc private func menuDrawSketch() { mainWindowController?.drawSketchForSelected() }
    @objc private func menuLinkPaperless() { mainWindowController?.openPaperlessSearchForSelected() }
    @objc private func menuDeleteNode() { mainWindowController?.deleteSelectedNode() }
    @objc private func menuToggleDisplayMode() { mainWindowController?.toggleDisplayMode() }
    @objc private func menuToggleSidebar() { mainWindowController?.toggleSidebar() }
    @objc private func menuToggleInspector() { mainWindowController?.toggleInspector() }
    @objc private func menuToggleGlass() { mainWindowController?.toggleGlassEffect() }
    @objc private func menuZoomIn() { mainWindowController?.zoomInCanvas() }
    @objc private func menuZoomOut() { mainWindowController?.zoomOutCanvas() }
    @objc private func menuZoomReset() { mainWindowController?.resetZoomCanvas() }
    @objc private func menuFit() { mainWindowController?.fitCanvasToVisibleArea() }
    @objc private func menuResetLayout() { mainWindowController?.resetLayoutToAuto() }
    @objc private func menuShowShortcuts() { mainWindowController?.showShortcutsHelp() }
}
