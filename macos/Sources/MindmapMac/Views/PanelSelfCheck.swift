#if DEBUG
import AppKit
import MindmapCore
import QuartzCore

/// Sidebar, inspector and previews keep what has not changed. In the CI screenshot run, one view goes through
/// many invented changes and has to look like a new view after each of them. Only part of debug builds.
final class PanelSelfCheck {
    private let directory: URL
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false
    )
    private var checks = 0
    private var failures = 0

    static func run(savingTo directory: URL) -> Bool {
        let check = PanelSelfCheck(directory: directory)
        check.checkSidebar()
        check.checkInspector()
        check.checkPreview()
        check.checkSketch()
        check.checkLightbox()
        check.window.close()
        fputs("[panel-check] \(check.checks) checks, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    /// The real menu with its window. Comes last, because it changes the map on the screen.
    static func runMenu(of controller: MainWindowController) -> Bool {
        let check = PanelSelfCheck(directory: FileManager.default.temporaryDirectory)
        check.checkMenu(of: controller)
        fputs("[menu-check] \(check.checks) checks, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    /// Checks toggle alignment, collapse/expand, fullscreen chrome, animation, interruption,
    /// reduce motion and narrow window layout on the real main window.
    static func runSidebarWindowCheck(of controller: MainWindowController) -> Bool {
        let check = PanelSelfCheck(directory: FileManager.default.temporaryDirectory)
        check.checkSidebarWindow(of: controller)
        fputs("[sidebar-window-check] \(check.checks) checks, \(check.failures) failures\n", stderr)
        return check.failures == 0
    }

    private init(directory: URL) {
        self.directory = directory
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
    }

    private func expect(_ isTrue: Bool, _ message: String) {
        checks += 1
        guard !isTrue else { return }
        failures += 1
        fputs("ERROR: [panel-check] \(message)\n", stderr)
    }

    private func show(_ view: NSView, _ size: NSSize) {
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
    }

    private func picture(of view: NSView) -> NSBitmapImageRep? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private func compare(_ name: String, _ actual: NSBitmapImageRep?, _ expected: NSBitmapImageRep?) {
        guard let actual = actual, let expected = expected, let a = actual.bitmapData, let b = expected.bitmapData,
              actual.bytesPerRow == expected.bytesPerRow, actual.pixelsHigh == expected.pixelsHigh else {
            return expect(false, "\(name): no picture")
        }
        var different = 0
        for index in 0..<(actual.bytesPerRow * actual.pixelsHigh) where abs(Int(a[index]) - Int(b[index])) > 8 { different += 1 }
        expect(different <= 40, "\(name): the picture differs in \(different) values")
        guard different > 40 else { return }
        for (rep, kind) in [(actual, "actual"), (expected, "expected")] {
            let file = "check-panel-\(name.filter { $0.isLetter || $0.isNumber })-\(kind).png"
            try? rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(file))
        }
    }

    // MARK: - Sidebar

    private func checkSidebar() {
        var maps = (0..<14).map { index in
            MapSummary(
                id: "m\(index)", title: "Mindmap \(index)", createdAt: "2026-12-01T10:00:00.000Z",
                updatedAt: "2026-12-\(index + 10)T10:00:00.000Z", revision: 1, nodeCount: index * 7, pinned: index < 2,
                branchColors: [NodeColorId.allCases[index % NodeColorId.allCases.count]]
            )
        }
        var opened = ["m3", "m5"], unavailable: Set<String> = [], selected = "m3"
        let trash = [TrashItem(id: "t", originalId: "x", title: "Alt", deletedAt: "2026-12-20T10:00:00.000Z", revision: 1, nodeCount: 3)]
        let wideSize = NSSize(width: DesignMetrics.sidebarWidth, height: 860)
        let narrowSize = NSSize(width: DesignMetrics.sidebarCollapsedWidth, height: 860)
        func fill(_ sidebar: SidebarView) {
            sidebar.update(
                maps: maps, openedMapIds: opened, mapsState: .loaded, unavailableIds: unavailable, trash: trash, trashState: .loaded,
                selectedMapId: selected, modeLabel: "Demo-Modus"
            )
        }
        let sidebar = SidebarView(frame: .zero)
        show(sidebar, wideSize)
        fill(sidebar)
        func step(_ name: String, isTrash: Bool = false, collapsed: Bool = false) {
            let targetSize = collapsed ? narrowSize : wideSize
            if sidebar.frame.size != targetSize {
                sidebar.frame.size = targetSize
                sidebar.layoutSubtreeIfNeeded()
            }
            fill(sidebar)
            let new = SidebarView(frame: .zero)
            show(new, targetSize)
            new.setCollapsed(collapsed, animated: false)
            fill(new)
            if isTrash { new.showTrash() }
            // New rows are not looked at by any mouse, the old ones neither
            compare("sidebar \(name)", picture(of: sidebar), picture(of: new))
            expect(sidebar.checkLabels == new.checkLabels, "sidebar \(name): VoiceOver gets other rows")
            new.removeFromSuperview()
        }

        step("start")
        let rows = sidebar.checkRows
        selected = "m7"
        step("selected")
        expect(sidebar.checkRows.elementsEqual(rows, by: ===), "a selection has built new rows")
        opened = ["m7", "m3", "m5"]
        step("opened")
        maps[4].pinned = true
        step("pinned")
        unavailable = ["m9"]
        step("offline")
        maps.swapAt(0, 12)
        maps.remove(at: 6)
        step("moved and removed")
        sidebar.setCollapsed(true, animated: false)
        step("collapsed light", collapsed: true)
        window.appearance = NSAppearance(named: .darkAqua)
        step("collapsed dark", collapsed: true)
        sidebar.setCollapsed(false, animated: false)
        step("dark")
        window.appearance = NSAppearance(named: .aqua)
        step("light")
        // Long title and empty list render cleanly without crashing or mismatching fresh views
        maps[0] = MapSummary(
            id: maps[0].id,
            title: "Sehr langer Mindmap-Titel mit vielen Wörtern für das Kürzen in der schmalen und breiten Seitenleiste",
            createdAt: maps[0].createdAt,
            updatedAt: maps[0].updatedAt,
            revision: maps[0].revision,
            nodeCount: 999,
            pinned: maps[0].pinned,
            branchColors: maps[0].branchColors
        )
        step("long title")
        let savedMaps = maps
        maps = []
        step("empty")
        maps = savedMaps
        sidebar.showTrash()
        step("trash", isTrash: true)
        sidebar.removeFromSuperview()
    }

    // MARK: - Inspector

    private func checkInspector() {
        let now = "2026-12-01T10:00:00.000Z"
        var doc = MindmapOperations.createMindmap(id: "m", title: "Prüfung", now: now)
        for (id, text) in [("a", "Kraft $F = m \\cdot a$"), ("b", "Energie"), ("c", "Impuls")] {
            doc = MindmapOperations.addChild(in: doc, parentId: doc.rootId, text: text, now: now, idGenerator: { id })?.document ?? doc
        }
        var selected: String? = "a"
        var isUploading = false
        let size = NSSize(width: 300, height: 880)
        let inspector = InspectorView(frame: .zero)
        show(inspector, size)
        func step(_ name: String) {
            inspector.update(document: doc, selectedNodeId: selected, isUploadingImage: isUploading)
            let new = InspectorView(frame: .zero)
            show(new, size)
            new.update(document: doc, selectedNodeId: selected, isUploadingImage: isUploading)
            compare("inspector \(name)", picture(of: inspector), picture(of: new))
            new.removeFromSuperview()
        }

        step("start")
        doc.nodes["a"]?.note = String(repeating: "Eine längere Notiz. ", count: 60)
        step("note")
        doc.nodes["a"]?.attachments = [
            NodeAttachment(id: "1", type: .sketch, filename: "skizze.svg", mimeType: "image/svg+xml", createdAt: now)
        ]
        isUploading = true
        step("attachment")
        isUploading = false
        doc.nodes["a"]?.paperlessLinks = [PaperlessLink(documentId: 4, title: "Skript", correspondent: "Uni")]
        step("document")
        doc.crossLinks = [CrossLink(id: "l", fromId: "a", toId: "b", label: "folgt aus")]
        step("connection")
        let rows = inspector.checkLinkRows
        doc.nodes["a"]?.note = "Kurz"
        doc.nodes["a"]?.updatedAt = "2026-12-02T10:00:00.000Z"
        step("other note")
        expect(!rows.isEmpty && inspector.checkLinkRows.elementsEqual(rows, by: ===), "a note has built new connection rows")
        doc.nodes["b"]?.text = "Energieerhaltung"
        step("text at the other end")
        window.appearance = NSAppearance(named: .darkAqua)
        step("dark")
        selected = "c"
        step("other node")
        window.appearance = NSAppearance(named: .aqua)
        step("light")
        doc.nodes["c"]?.text = "Fehler $\\frac{1$"
        step("wrong formula")
        selected = nil
        step("nothing")
        selected = "a"
        step("back")
        inspector.removeFromSuperview()
    }

    // MARK: - Preview of a version

    private func checkPreview() {
        let now = "2026-12-01T10:00:00.000Z"
        let old = SyntheticMindmapGenerator.generate(nodeCount: 20).document
        var today = old
        let gone = old.nodes[old.rootId]?.childIds.first ?? ""
        today = MindmapOperations.deleteNode(in: today, nodeId: gone, now: now).document
        if let last = today.nodes[today.rootId]?.childIds.last { today.nodes[last]?.text = "Anders" }
        func preview() -> TreePreviewView {
            let view = TreePreviewView(document: old, comparingWith: today, mode: .history, onBringBack: { _ in })
            show(view, NSSize(width: 400, height: 640))
            return view
        }
        let view = preview()
        expect(view.missingCount > 0, "nothing is missing in the preview")
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            window.appearance = NSAppearance(named: appearance)
            let new = preview()
            compare("preview \(name)", picture(of: view), picture(of: new))
            new.removeFromSuperview()
        }
        view.removeFromSuperview()
    }

    // MARK: - Sketch

    private func checkSketch() {
        let line = SketchStroke(id: "s", colorHex: "#ff0000", width: 40, points: [CGPoint(x: 120, y: 78), CGPoint(x: 680, y: 442)])
        let sheet = SketchSheetController(initialSVG: SketchSVGCodec.encodeSVG(strokes: [line]), onSave: { _, _ in }, onClose: {})
        let canvas = sheet.checkCanvas
        canvas.window?.contentView?.layoutSubtreeIfNeeded()

        func isRed(_ x: CGFloat, _ y: CGFloat) -> Bool? {
            guard let rep = picture(of: canvas) else { return nil }
            let column = Int(x / SketchSVGCodec.canvasWidth * CGFloat(rep.pixelsWide))
            let row = Int(y / SketchSVGCodec.canvasHeight * CGFloat(rep.pixelsHigh))
            return rep.colorAt(x: column, y: row).map { $0.redComponent > 0.5 && $0.greenComponent < 0.5 }
        }
        expect(isRed(200, 130) == true && isRed(600, 390) == true, "the sketch does not show its line")
        expect(isRed(600, 130) == false && isRed(200, 390) == false, "the sketch is upside down")

        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
            let point = NSPoint(
                x: x * canvas.bounds.width / SketchSVGCodec.canvasWidth, y: y * canvas.bounds.height / SketchSVGCodec.canvasHeight
            )
            guard let event = NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        let empty = picture(of: canvas)
        mouse(.leftMouseDown, 100, 400)
        for step in 1...20 { mouse(.leftMouseDragged, 100 + CGFloat(step) * 9, 400 + CGFloat(step % 5) * 8) }
        let whileDrawing = picture(of: canvas)
        mouse(.leftMouseUp, 280, 400)
        expect(sheet.checkStrokes.count == 2, "the new line is missing")
        compare("sketch finished line", whileDrawing, picture(of: canvas))

        sheet.checkUseEraser()
        mouse(.leftMouseDown, 500, 60)
        mouse(.leftMouseUp, 500, 60)
        expect(sheet.checkStrokes.count == 2, "the eraser has hit a line far away")
        mouse(.leftMouseDown, 100, 415)
        mouse(.leftMouseUp, 100, 415)
        expect(sheet.checkStrokes == [line], "the eraser has missed the line")
        compare("sketch erased line", picture(of: canvas), empty)

        // A screen with a gray profile
        let gray = SketchSheetController(initialSVG: SketchSVGCodec.encodeSVG(strokes: [line]), onSave: { _, _ in }, onClose: {})
        gray.window?.colorSpace = .genericGray
        if gray.window?.colorSpace?.cgColorSpace?.model == .monochrome {
            gray.checkCanvas.window?.contentView?.layoutSubtreeIfNeeded()
            _ = picture(of: gray.checkCanvas)
            expect(gray.checkHasPicture, "no paper and no lines on a gray screen")
        } else {
            fputs("[panel-check] this Mac has no gray windows, skipped\n", stderr)
        }
        // The window lives on for a while, and AppKit cannot draw the icons of the buttons in gray: the next time
        // anything in the app is drawn, that would end in an exception.
        gray.window?.contentView = NSView()
        gray.window?.colorSpace = nil
    }

    // MARK: - Lightbox

    private func checkLightbox() {
        let attachments = ["a", "b"].map {
            NodeAttachment(id: $0, type: .image, filename: "\($0).png", mimeType: "image/png", createdAt: "2026-12-01T10:00:00.000Z")
        }
        let first = NSImage(size: NSSize(width: 40, height: 20)), second = NSImage(size: NSSize(width: 20, height: 40))
        var images: [String: NSImage] = [:]
        let lightbox = AttachmentLightboxSheetController(
            attachments: attachments, initialIndex: 0, hostSize: NSSize(width: 1000, height: 700),
            imageProvider: { images[$0.id] }, browserURLProvider: { _ in nil }, onAction: { _ in }
        )
        func change() { NotificationCenter.default.post(name: AppState.didChangeNotification, object: nil) }

        expect(lightbox.checkImage == nil && lightbox.checkIsLoadingShown, "the lightbox does not say that it is loading")
        images["a"] = first
        change()
        expect(lightbox.checkImage === first && !lightbox.checkIsLoadingShown, "the image has not appeared")
        images["a"] = nil
        change()
        expect(lightbox.checkImage === first && !lightbox.checkIsLoadingShown, "the image has gone although there is no other")
        images["a"] = second
        change()
        expect(lightbox.checkImage === second, "the new image has not replaced the old one")
        func photo(_ side: Int) -> NSImage? {
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )?.makeImage().map { NSImage(pixels: $0, size: NSSize(width: 40, height: 40)) }
        }
        let small = photo(10), sharp = photo(20)
        images["a"] = small
        change()
        expect(lightbox.checkImage === small, "the small image is not shown first")
        images["a"] = sharp
        change()
        expect(lightbox.checkImage === sharp, "the sharp image has not replaced the small one")
        images["a"] = small
        change()
        expect(lightbox.checkImage === sharp, "the small image has replaced the sharp one")
        images["a"] = nil
        lightbox.checkStep(by: 1)
        expect(lightbox.checkImage == nil && lightbox.checkIsLoadingShown, "the next image shows the one before")
        images["b"] = first
        change()
        expect(lightbox.checkImage === first, "the next image has not appeared")
    }

    // MARK: - Menu

    /// Zoom and positions belong to the canvas (DESIGN.md §6.4).
    private func checkMenu(of controller: MainWindowController) {
        let state = controller.state
        let items = (NSApp.mainMenu?.items ?? []).compactMap { $0.submenu }.flatMap { $0.items }
        guard let app = NSApp.delegate as? AppDelegate, let node = state.currentDocument.nodes[state.currentDocument.rootId]?.childIds.first,
              let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                windowNumber: controller.window?.windowNumber ?? 0, context: nil, characters: "L", charactersIgnoringModifiers: "L",
                isARepeat: false, keyCode: 37
              ) else { return expect(false, "no menu to check") }
        func log(_ step: String) { fputs("[menu-check] \(step)\n", stderr) }
        log("move a node")
        state.setNodePosition(node, position: CanvasPoint(x: 900, y: 700))
        expect(state.hasManualPositions, "the node has not moved")
        for mode in [MainWindowController.DisplayMode.outline, .mindmap] {
            log("show the \(mode)")
            controller.setDisplayMode(mode)
            let isCanvas = mode == .mindmap
            log("menu items")
            for title in ["Vergrößern", "Verkleinern", "Originalgröße (100 %)", "Einpassen (⇧1)", "Automatisch anordnen"] {
                let item = items.first { $0.title == title }
                expect(item.map(app.validateMenuItem) == isCanvas, "\(title) is \(isCanvas ? "not " : "")available in the \(mode)")
            }
            expect(items.first { $0.title.hasPrefix("Mindmap / Gliederung") }.map(app.validateMenuItem) == true, "no way out of the \(mode)")
            let before = state.currentDocument.nodes
            log("⇧⌘L in the menu")
            _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            expect(state.hasManualPositions != isCanvas, "⇧⌘L \(isCanvas ? "does nothing" : "works") in the \(mode)")
            guard !isCanvas else { continue }
            log("⇧⌘L in the outline")
            controller.benchmarkOutlineView.keyDown(with: event)
            expect(state.currentDocument.nodes == before, "⇧⌘L has changed the map in the outline")
        }
    }

    // MARK: - Sidebar Window Integration (Position, Collapse/Expand, Interruption, Fullscreen, Narrow Window)

    private func checkSidebarWindow(of controller: MainWindowController) {
        guard let win = controller.window, let content = win.contentView else {
            return expect(false, "missing main window for sidebar check")
        }
        let sidebar = controller.checkSidebarView
        let toggle = sidebar.checkToggleButton
        let traffic = sidebar.checkWindowButtons
        let leading = controller.checkLeadingCapsule
        let trailing = controller.checkTrailingCapsule
        let toolbar = controller.checkBottomToolbar
        let canvas = controller.benchmarkCanvasView

        let previousForced = Motion.forcedReduced
        defer {
            Motion.forcedReduced = previousForced
            controller.checkSetFullScreenChrome(false)
            win.setContentSize(NSSize(width: 1280, height: 800))
            if !controller.state.isSidebarVisible {
                Motion.forcedReduced = true
                controller.toggleSidebar()
                Motion.forcedReduced = previousForced
            }
            content.layoutSubtreeIfNeeded()
        }

        // Start from a clean expanded state in a 1280x800 window
        Motion.forcedReduced = true
        win.setContentSize(NSSize(width: 1280, height: 800))
        if !controller.state.isSidebarVisible { controller.toggleSidebar() }
        controller.checkSetFullScreenChrome(false)
        content.layoutSubtreeIfNeeded()

        let wideToggle = toggle.convert(toggle.bounds, to: nil)
        let wideTraffic = traffic.convert(traffic.bounds, to: nil)
        let wideSymbols = sidebar.checkSymbolFramesInWindow
        let canvasFrameBefore = canvas.frame

        // 1. Toggle & window button alignment, size, clearance, tooltip and hit-testing
        expect(!traffic.isHidden, "window buttons should be visible outside fullscreen")
        expect(wideToggle.width >= 40 && wideToggle.height >= 34, "toggle button too small: \(wideToggle)")
        expect(abs(wideToggle.midX - wideTraffic.midX) <= 1.0, "toggle midX (\(wideToggle.midX)) != window buttons midX (\(wideTraffic.midX))")
        expect(!wideToggle.intersects(wideTraffic), "toggle overlaps window buttons")
        let verticalGap = wideTraffic.minY - wideToggle.maxY
        expect(verticalGap >= 12.0, "gap between window buttons and toggle too small: \(verticalGap)")
        expect(toggle.toolTip?.contains("⌥⌘S") == true, "toggle tooltip missing shortcut: \(toggle.toolTip ?? "nil")")

        func toggleIsHittable(at rect: NSRect) -> Bool {
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let local = content.convert(center, from: nil)
            let hit = content.hitTest(local)
            return hit === toggle || (hit?.isDescendant(of: toggle) == true)
        }
        expect(toggleIsHittable(at: wideToggle), "toggle button is not hit-testable when wide")

        // 2. Collapse & expand repeatedly: toggle and traffic lights NEVER jump, canvas never resizes
        for step in 1...4 {
            controller.toggleSidebar()
            content.layoutSubtreeIfNeeded()
            let isOpen = controller.state.isSidebarVisible
            let expectedWidth = isOpen ? DesignMetrics.sidebarWidth : DesignMetrics.sidebarCollapsedWidth
            expect(sidebar.isCollapsed == !isOpen, "step \(step): sidebar.isCollapsed mismatch")
            expect(abs(sidebar.frame.width - expectedWidth) <= 0.5, "step \(step): sidebar width \(sidebar.frame.width) != \(expectedWidth)")
            let expectedLeadingX = DesignMetrics.shellGap + expectedWidth + DesignMetrics.shellGap
            expect(abs(leading.frame.minX - expectedLeadingX) <= 0.5, "step \(step): leadingCapsule minX \(leading.frame.minX) != \(expectedLeadingX)")
            let curToggle = toggle.convert(toggle.bounds, to: nil)
            let curTraffic = traffic.convert(traffic.bounds, to: nil)
            expect(curToggle == wideToggle, "step \(step): toggle jumped from \(wideToggle) to \(curToggle)")
            expect(curTraffic == wideTraffic, "step \(step): window buttons jumped from \(wideTraffic) to \(curTraffic)")
            expect(toggleIsHittable(at: wideToggle), "step \(step): toggle not hit-testable at fixed spot")
            expect(canvas.frame == canvasFrameBefore, "step \(step): canvas resized unexpectedly")

            if !isOpen && step == 1 {
                let narrowSymbols = sidebar.checkSymbolFramesInWindow
                expect(!narrowSymbols.isEmpty, "collapsed sidebar has no map symbols")
                for (id, narrowFrame) in narrowSymbols {
                    guard let wideFrame = wideSymbols[id] else { continue }
                    expect(
                        abs(narrowFrame.midX - wideFrame.midX) <= 1.5 && abs(narrowFrame.midY - wideFrame.midY) <= 1.5,
                        "symbol \(id) shifted from \(wideFrame) to \(narrowFrame)"
                    )
                }
            }
        }

        // 3. Reduce Motion: no running motion.* animations
        expect(!Motion.isAnyMoving(in: sidebar.layer), "reduce motion should not animate sidebar")
        expect(!Motion.isMoving(leading.layer), "reduce motion should not animate leadingCapsule")

        // 4. Live animation + rapid interruption
        Motion.forcedReduced = false
        controller.toggleSidebar() // collapse with animation
        CATransaction.flush()
        expect(!controller.state.isSidebarVisible, "animated collapse did not update state immediately")
        expect(Motion.isAnyMoving(in: sidebar.layer), "animated collapse did not start sidebar spring")
        expect(Motion.isMoving(leading.layer), "animated collapse did not start leadingCapsule glide")
        if let leadingPres = leading.layer?.presentation(),
           let fillPres = leading.layer?.sublayers?.first?.presentation() {
            let visibleRight = leading.frame.minX + leadingPres.transform.m41 + fillPres.bounds.width
            expect(
                visibleRight <= trailing.frame.minX,
                "leadingCapsule overlaps trailingCapsule mid-animation: \(visibleRight) > \(trailing.frame.minX)"
            )
        }

        // Immediately interrupt mid-flight 3 times to return to wide
        for _ in 0..<3 {
            controller.toggleSidebar()
        }
        content.layoutSubtreeIfNeeded()
        expect(controller.state.isSidebarVisible, "rapid interruption ended in wrong state")
        expect(abs(sidebar.frame.width - DesignMetrics.sidebarWidth) <= 0.5, "rapid interruption left wrong sidebar width: \(sidebar.frame.width)")
        expect(toggle.convert(toggle.bounds, to: nil) == wideToggle, "rapid interruption moved toggle button")
        expect(canvas.frame == canvasFrameBefore, "rapid interruption moved canvas")

        // 5. Fullscreen chrome: traffic lights hide, toggle stays on exact X axis and moves cleanly upward
        Motion.forcedReduced = true
        controller.checkSetFullScreenChrome(true)
        content.layoutSubtreeIfNeeded()
        let fsToggle = toggle.convert(toggle.bounds, to: nil)
        let sidebarInWin = sidebar.convert(sidebar.bounds, to: nil)
        expect(traffic.isHidden, "window buttons should hide in fullscreen")
        expect(abs(fsToggle.midX - wideToggle.midX) <= 1.0, "fullscreen toggle drifted horizontally: \(fsToggle) vs \(wideToggle)")
        expect(fsToggle.minY > wideToggle.minY, "fullscreen toggle should sit higher than non-fullscreen")
        expect(sidebarInWin.contains(fsToggle), "fullscreen toggle clipped outside sidebar: \(fsToggle) in \(sidebarInWin)")
        expect(toggleIsHittable(at: fsToggle), "fullscreen toggle not hit-testable")

        controller.checkSetFullScreenChrome(false)
        content.layoutSubtreeIfNeeded()
        expect(!traffic.isHidden, "window buttons did not return after fullscreen")
        expect(toggle.convert(toggle.bounds, to: nil) == wideToggle, "toggle did not return after fullscreen")

        // 6. Narrow window (900x600): no overlap between sidebar, topbar capsules, or bottom toolbar
        win.setContentSize(NSSize(width: 900, height: 600))
        content.layoutSubtreeIfNeeded()
        expect(leading.frame.maxX <= trailing.frame.minX, "leadingCapsule overlaps trailingCapsule at 900pt")
        expect(toolbar.frame.minX >= sidebar.frame.maxX, "toolbar overlaps wide sidebar at 900pt: \(toolbar.frame) vs \(sidebar.frame)")
        let wideToolbarMidX = toolbar.frame.midX
        controller.toggleSidebar() // collapse at 900pt
        content.layoutSubtreeIfNeeded()
        expect(toolbar.frame.midX < wideToolbarMidX, "toolbar did not recenter when sidebar collapsed at 900pt")
        expect(abs(toolbar.frame.midX - 450.0) <= 1.5, "toolbar not centered in 900pt window when collapsed: \(toolbar.frame.midX)")

        // 7. Interplay: cross-link action bar & inline editor vs sidebar (wide, collapsed, animated) + glass budget
        win.setContentSize(NSSize(width: 1280, height: 800))
        if !controller.state.isSidebarVisible { controller.toggleSidebar() }
        content.layoutSubtreeIfNeeded()
        if let firstLink = controller.state.currentDocument.crossLinks.first {
            controller.state.selectCrossLink(firstLink.id)
            content.layoutSubtreeIfNeeded()
            // Behind the wide sidebar, but to the right of the narrow one
            let linkX = canvas.checkMoveLink(firstLink.id, toViewX: 110)
            expect(linkX.map { abs($0 - 110) <= 1 } == true, "cross-link is at \(linkX.map { "\($0)" } ?? "nil") instead of 110")
            let wideSidebarWin = sidebar.convert(sidebar.bounds, to: nil)
            let leadingWin = leading.convert(leading.bounds, to: nil)
            if let barWide = canvas.checkLinkActionBarFrameInWindow {
                expect(barWide.minX >= wideSidebarWin.maxX, "cross-link bar overlaps wide sidebar: \(barWide) vs \(wideSidebarWin)")
                expect(barWide.maxY <= leadingWin.minY, "cross-link bar overlaps topbar: \(barWide) vs \(leadingWin)")
            } else {
                expect(false, "cross-link action bar not visible when cross-link selected")
            }

            // Collapse sidebar: bar relaxes leftwards while remaining clear of collapsed rail
            controller.toggleSidebar()
            content.layoutSubtreeIfNeeded()
            let collapsedSidebarWin = sidebar.convert(sidebar.bounds, to: nil)
            if let barCollapsed = canvas.checkLinkActionBarFrameInWindow {
                expect(barCollapsed.minX >= collapsedSidebarWin.maxX, "cross-link bar overlaps collapsed sidebar: \(barCollapsed) vs \(collapsedSidebarWin)")
                expect(barCollapsed.minX < wideSidebarWin.maxX, "cross-link bar did not relax leftwards when sidebar collapsed: \(barCollapsed) vs \(wideSidebarWin)")
                expect(barCollapsed.maxY <= leadingWin.minY, "cross-link bar overlaps topbar when collapsed: \(barCollapsed) vs \(leadingWin)")
            } else {
                expect(false, "cross-link action bar vanished when sidebar collapsed")
            }

            // Animated expand pushes the bar smoothly with the sidebar spring
            Motion.forcedReduced = false
            controller.toggleSidebar()
            CATransaction.flush()
            expect(canvas.checkLinkActionBarIsMoving, "cross-link action bar did not glide when pushed by expanding sidebar")
            Motion.forcedReduced = true

            // Inline link editor stays clear of both wide and collapsed sidebar and commits cleanly
            canvas.beginInlineLinkEditing(linkId: firstLink.id)
            if let editorWide = canvas.checkLinkEditorFrameInWindow {
                expect(editorWide.minX >= wideSidebarWin.maxX, "cross-link editor overlaps wide sidebar: \(editorWide) vs \(wideSidebarWin)")
                expect(editorWide.maxY <= leadingWin.minY, "cross-link editor overlaps topbar: \(editorWide) vs \(leadingWin)")
            } else {
                expect(false, "cross-link inline editor not visible")
            }
            controller.toggleSidebar() // collapse while editing
            content.layoutSubtreeIfNeeded()
            if let editorCollapsed = canvas.checkLinkEditorFrameInWindow {
                expect(editorCollapsed.minX >= collapsedSidebarWin.maxX, "cross-link editor overlaps collapsed sidebar: \(editorCollapsed) vs \(collapsedSidebarWin)")
                expect(editorCollapsed.minX < wideSidebarWin.maxX, "cross-link editor did not relax leftwards when collapsed: \(editorCollapsed)")
            } else {
                expect(false, "cross-link inline editor vanished when sidebar collapsed")
            }
            canvas.finishInlineLinkEditing(commit: true)
            expect(canvas.checkLinkEditorFrameInWindow == nil, "cross-link editor did not close on commit")

            // Glass budget remains <= 5 even with cross-link action bar visible
            func countEffectViews(_ view: NSView) -> Int {
                (view is NSVisualEffectView ? 1 : 0) + view.subviews.reduce(0) { $0 + countEffectViews($1) }
            }
            expect(countEffectViews(content) <= 5, "glass budget exceeded with cross-link bar: \(countEffectViews(content))")

            controller.state.selectCrossLink(nil)
            controller.fitCanvasToVisibleArea()
        }
    }
}
#endif
