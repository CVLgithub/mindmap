import AppKit
import Darwin
import ImageIO
import MindmapCore
import ObjectiveC

/// Measures memory, CPU time and wakeups of the real app with its real window. One scenario per process, because
/// caches and what the allocator keeps would change the next one. `scripts/efficiency.py` starts the processes
/// and answers as a server. Does nothing in normal use:
/// `MindmapMac --efficiency-probe <scenario> --probe-server <address> --probe-output <file>`
final class EfficiencyProbe {
    /// The app asks the server every 60 s, up to 10 s later. A window of this length contains exactly one of these
    /// checks, because it begins shortly after the start.
    private static let idleSeconds: TimeInterval = 75

    private struct Sample: Encodable {
        let label: String
        let memory: ProcessMemory
        let usage: ProcessUsage
        let contents: Contents
        var notes: [String: Double]
    }

    private struct Contents: Encodable {
        let mapId: String
        let isMapOpen: Bool
        let nodes: Int
        let visibleNodes: Int
        let undoSteps: Int
        let nodesInUndoSteps: Int
        /// Whole maps in the RAM copy of `MapCache`, by number of nodes.
        let cachedMaps: [Int]
        let images: Int
        let imageBytes: Int
        let canvas: CanvasCaches.Contents
        let glassPictures: Int
        let glassBytes: Int
        let windows: Int
        let views: Int
        let layers: Int
        /// Pixels behind the layers. For those AppKit draws into, calculated from their size.
        let layerBytes: Int
        let viewCalls: [String: Int]
    }

    private struct Idle: Encodable {
        let seconds: Double
        let from: Double
        let to: Double
        let isActiveAtStart: Bool
        let isActiveAtEnd: Bool
        let usage: ProcessUsage
        let viewCalls: [String: Int]
    }

    private struct Report: Encodable {
        let schemaVersion: Int
        let scenario: String
        let environment: BenchmarkEnvironment
        let server: String
        var window: [String: Double] = [:]
        var samples: [Sample] = []
        var idle: Idle?
        /// Anything that did not go as planned. The values then do not show what they should.
        var problems: [String] = []
    }

    private let scenario: String
    private let output: URL
    private var report: Report
    private var controller: MainWindowController!
    private var bareWindow: NSWindow?
    private var state: AppState { controller.state }
    private var canvas: MindmapCanvasView { controller.benchmarkCanvasView }

    /// What the action of `measure` wants to add to its sample.
    private var notesOfStep: [String: Double] = [:]
    /// Added to the next sample.
    private var reliefNotes: [String: Double] = [:]

    /// Before the app reads its settings. They only apply to this process and are never stored.
    init(scenario: String, server: String?, outputPath: String?) {
        guard let server = server, let outputPath = outputPath else {
            fputs("ERROR: --probe-server and --probe-output are missing\n", stderr)
            exit(1)
        }
        self.scenario = scenario
        output = URL(fileURLWithPath: outputPath)
        report = Report(schemaVersion: 1, scenario: scenario, environment: BenchmarkEnvironment(), server: server)

        let defaults = UserDefaults.standard
        var settings = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        settings["de.cvl.mindmap-mac.serverURL"] = server
        settings["de.cvl.mindmap-mac.demoMode"] = false
        settings["de.cvl.mindmap-mac.appearanceMode"] = AppearanceMode.light.rawValue
        settings["de.cvl.mindmap-mac.sidebarVisible"] = true
        settings["de.cvl.mindmap-mac.displayMode"] = MainWindowController.DisplayMode.mindmap.rawValue
        settings["de.cvl.mindmap-mac.inspectorVisible"] = false
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        if !isBare { ViewCalls.install() }
    }

    /// Only an empty window, to compare with: what it costs while nothing happens is not the fault of the app.
    var isBare: Bool { scenario == "idle-bare" }

    func startBare() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        bareWindow = window
        Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { _ in self.rest { self.finish() } }
    }

    func start(_ controller: MainWindowController) {
        self.controller = controller
        // The app does this by itself after a second. Here it waits, so that its effect can be seen.
        MemoryRelief.shared.isManual = true
        // Not from a block of the main queue: the steps wait for other blocks of it.
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in self.run() }
    }

    private func run() {
        if state.serverURLString != report.server || state.isDemoMode { problem("the settings of the measurement do not apply") }
        switch scenario {
        case "empty": expectNoMap(); sample("start")
        case "map-100": openFirstMap("bench-map-100"); sample("open")
        case "map-1000": openFirstMap("bench-map-1000"); sample("open")
        case "map-5000": measureLargeMap()
        case "photos", "photos-again": measurePhotos()
        case "switch": measureSwitching()
        case "leave": measureLeaving()
        case "edits": measureEdits()
        case "outline": measureOutline()
        case "dialogs": measureDialogs()
        case "export-1000": measureExport()
        case "export-parts": measureExportParts()
        case "edit-and-switch": measureEditingAndSwitching()
        case "photo-times", "photo-times-again": measurePhotoTimes()
        case "drag": measureDrag()
        case "backup": measureBackup()
        case "uploads": measureUploads()
        case "note-1000": measureNote("bench-map-1000")
        case "note-5000": measureNote("bench-map-5000")
        case "save-1000": measureSaving("bench-map-1000")
        case "save-5000": measureSaving("bench-map-5000")
        case "offline-5000": measureOffline()
        case "idle-empty": expectNoMap(); return idle()
        case "idle-map": openFirstMap("bench-map-1000"); return idle()
        case "idle-background": openFirstMap("bench-map-1000"); goToBackground(); return idle()
        case "idle-outline": openFirstMap("bench-map-1000"); controller.setDisplayMode(.outline); return idle()
        case "idle-editor": openFirstMap("bench-map-1000"); startEditing(); return idle()
        default: problem("unknown scenario")
        }
        finish()
    }

    // MARK: - Memory

    private func measureLargeMap() {
        openFirstMap("bench-map-5000")
        sample("open")
        var steps = 0
        act { steps = canvas.tour(zoom: 1) { self.showFrame() } }
        sample("scrolledThrough", ["frames": Double(steps)])
        if canvas.cacheContents.texts < canvas.visibleNodeCount { problem("not every node was drawn") }
        for zoom in [0.25, 0.5, 0.75, 1, 1.5, 2, 3, 2, 1, 0.5] as [CGFloat] {
            act { canvas.setZoom(zoom) }
            showFrame()
        }
        sample("zoomed")
    }

    private func measurePhotos() {
        openFirstMap(EfficiencyMaps.photoMapId)
        let photos = EfficiencyMaps.photoCount
        act { controller.fitCanvasToVisibleArea() }
        sample("open")
        if canvas.cacheContents.thumbnails < photos { problem("only \(canvas.cacheContents.thumbnails) photos are on the map") }
        act { _ = canvas.tour(zoom: 3) { self.showFrame() } }
        sample("zoomedIn")

        func openPhoto(_ index: Int) { act {
            let nodeId = EfficiencyMaps.photoNodeId(index)
            guard let photo = state.currentDocument.nodes[nodeId]?.attachments.first else { return problem("photo \(index) is missing") }
            controller.canvasDidClickAttachment(nodeId: nodeId, attachment: photo)
            wait(20, checkingEvery: 0.004) { self.isPhotoShown(in: self.controller.window?.attachedSheet?.contentView) }
            wait(0.4)
            if !isPhotoShown(in: controller.window?.attachedSheet?.contentView) { problem("photo \(index) is not shown") }
        } }
        openPhoto(0)
        sample("lightbox")
        closeSheet()
        for index in 1..<photos {
            openPhoto(index)
            if index == photos - 1 { sample("lightboxOfEach") }
            closeSheet()
        }
        sample("lightboxClosed")
    }

    private func isPhotoShown(in view: NSView?) -> Bool {
        guard let view = view, !view.isHidden else { return false }
        if let image = (view as? NSImageView)?.image, image.representations.contains(where: { $0.pixelsWide >= 3200 }) { return true }
        return view.subviews.contains { isPhotoShown(in: $0) }
    }

    private func measureSwitching() {
        openFirstMap("bench-map-5000")
        sample("map5000")
        open("bench-map-100")
        sample("map100")
        for round in 1...6 {
            for index in 0..<EfficiencyMaps.smallMapCount { open(EfficiencyMaps.smallMapId(index)) }
            sample("round\(round)")
        }
    }

    /// There is no "close map" in the app, and closing its window quits it. What is left: the window goes to the
    /// dock, the app is hidden, and the map disappears because another device deleted it.
    private func measureLeaving() {
        openFirstMap("bench-map-5000")
        sample("open")
        act { controller.window?.miniaturize(nil) }
        wait(2)
        sample("inDock", ["isInDock": controller.window?.isMiniaturized == true ? 1 : 0])
        act { controller.window?.deminiaturize(nil) }
        wait(2)
        act { NSApp.hide(nil) }
        wait(2)
        sample("hidden", ["isHidden": NSApp.isHidden ? 1 : 0])
        act { NSApp.unhide(nil) }
        wait(1)
        // The sign for the server of `efficiency.py`
        FileManager.default.createFile(atPath: output.path + ".deleted", contents: Data())
        act { state.checkServer() }
        wait(15) { !self.state.isMapOpen }
        if state.isMapOpen { problem("the deleted map is still open") }
        sample("deletedElsewhere")
    }

    private func measureEdits() {
        openFirstMap("bench-map-5000")
        sample("open")
        let ids = MindmapOperations.visibleNodeIds(in: state.currentDocument).subtracting([state.currentDocument.rootId]).sorted()
        for step in 0..<200 {
            let id = ids[step * 7 % ids.count]
            act {
                switch step % 5 {
                case 0, 1, 2: state.renameNode(id, text: "Bearbeiteter Knoten \(step)")
                case 3: state.setNodeColor(id, color: NodeColorId.allCases[step / 5 % NodeColorId.allCases.count])
                default: _ = state.addChild(to: id, text: "Neuer Knoten \(step)", markFresh: false)
                }
            }
            showFrame()
        }
        let steps = state.history.undoCount
        // Some nodes may already have the color
        if steps < 190 { problem("only \(steps) undo steps") }
        sample("after200Edits")
        while state.history.canUndo {
            act { state.undo() }
            showFrame()
        }
        sample("allUndone")
        open("bench-map-100")
        sample("otherMap")
    }

    private func measureOutline() {
        openFirstMap("bench-map-5000")
        sample("canvas")
        act { controller.setDisplayMode(.outline) }
        sample("outline")
        let ids = MindmapOperations.visibleNodeIds(in: state.currentDocument).sorted()
        for index in stride(from: 0, to: ids.count, by: 20) {
            act {
                state.selectNode(ids[index])
                controller.benchmarkOutlineView.scrollToSelectedRow()
            }
            showFrame()
        }
        sample("scrolledThrough")
        for _ in 0..<10 {
            act { controller.setDisplayMode(.mindmap) }
            showFrame()
            act { controller.setDisplayMode(.outline) }
            showFrame()
        }
        sample("switched10Times")
    }

    private func measureDialogs() {
        openFirstMap("bench-map-5000")
        act {
            controller.setDisplayMode(.outline)
            state.selectNode(state.currentDocument.rootId)
        }
        sample("before")
        let sheets = NSHashTable<NSWindow>.weakObjects()
        let dialogs: [(String, () -> Void)] = [
            ("settings", controller.openServerSettings), ("search", controller.openGlobalSearch),
            ("history", controller.openHistorySheet), ("shortcuts", controller.showShortcutsHelp),
            ("sketch", controller.drawSketchForSelected)
        ]
        for round in 1...10 {
            for (name, open) in dialogs {
                autoreleasepool { open() }
                wait(5) { self.controller.window?.attachedSheet != nil }
                autoreleasepool {
                    if let sheet = controller.window?.attachedSheet { sheets.add(sheet) } else { problem("\(name) does not open") }
                }
                wait(0.25)
                closeSheet()
            }
            for _ in 0..<2 {
                act { controller.toggleInspector() }
                showFrame()
                wait(0.1)
            }
            guard [1, 5, 10].contains(round) else { continue }
            settle()
            var alive = 0
            autoreleasepool { alive = sheets.allObjects.count }
            sample("round\(round)", ["dialogsOpened": Double(round * dialogs.count), "dialogsStillInMemory": Double(alive)])
            // To see which objects there are more of
            if usesTools, round != 5 { runTool("heap", ["-s"], "round\(round)") }
        }
    }

    // MARK: - Memory for a Moment

    /// Not for 5000 nodes: their picture needs more memory than the computer of the CI has, after 5 minutes there
    /// was still none.
    private func measureExport() {
        openFirstMap("bench-map-1000")
        sample("open")
        let file = temporaryFile("png")
        measure("exported", ["exportedBytes": file]) {
            act { controller.exportPNG(of: state.currentDocument, to: file) }
            waitForFile(file, seconds: 180)
        }
    }

    /// Where the memory of an export goes: drawing the picture, and different ways to write it.
    private func measureExportParts() {
        openFirstMap("bench-map-1000")
        sample("open")
        let file = temporaryFile("png")
        for (name, scale) in [("full", 2), ("small", 0.86)] as [(String, CGFloat)] {
            var bitmap: NSBitmapImageRep?
            measure("\(name)Drawn") {
                act { bitmap = canvas.renderExportBitmap(of: state.currentDocument, scale: scale, images: [:]) }
                notesOfStep = [
                    "pixelsWide": Double(bitmap?.pixelsWide ?? 0), "pixelsHigh": Double(bitmap?.pixelsHigh ?? 0),
                    "bitmapBytes": Double((bitmap?.bytesPerRow ?? 0) * (bitmap?.pixelsHigh ?? 0))
                ]
            }
            guard let drawn = bitmap, let bytes = drawn.bitmapData else { return problem("there is no picture") }
            func write(_ image: CGImage?) {
                guard let image = image,
                      let target = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) else {
                    return problem("the picture cannot be written")
                }
                CGImageDestinationAddImage(target, image, nil)
                if !CGImageDestinationFinalize(target) { problem("the picture was not written") }
            }
            func withoutCopy(_ info: CGImageAlphaInfo) -> CGImage? {
                guard let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(
                    dataInfo: nil, data: bytes, size: drawn.bytesPerRow * drawn.pixelsHigh, releaseData: { _, _, _ in }
                ) else { return nil }
                return CGImage(
                    width: drawn.pixelsWide, height: drawn.pixelsHigh, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: drawn.bytesPerRow, space: space, bitmapInfo: CGBitmapInfo(rawValue: info.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
                )
            }
            measure("\(name)Representation", ["exportedBytes": file]) {
                act { try? drawn.representation(using: .png, properties: [:])?.write(to: file) }
            }
            measure("\(name)ImageOfBitmap", ["exportedBytes": file]) { act { write(drawn.cgImage) } }
            measure("\(name)WithoutCopy", ["exportedBytes": file]) { act { write(withoutCopy(.premultipliedLast)) } }
            measure("\(name)WithoutAlpha", ["exportedBytes": file]) { act { write(withoutCopy(.noneSkipLast)) } }
            withExtendedLifetime(drawn) {}
        }
        sample("released")
    }

    /// Every map is changed once and saved before the next one opens. The first round is without changes.
    private func measureEditingAndSwitching() {
        openFirstMap("bench-map-1000")
        for round in 0...2 {
            measure(round == 0 ? "withoutEdits" : "withEdits\(round)") {
                for index in 0..<EfficiencyMaps.mediumMapCount {
                    open(EfficiencyMaps.mediumMapId(index))
                    guard round > 0, let id = state.currentDocument.nodes[state.currentDocument.rootId]?.childIds.first else { continue }
                    let before = state.currentDocument.revision
                    act { state.renameNode(id, text: "Bearbeitet in Runde \(round)") }
                    wait(10) { self.state.isQuiet && self.state.currentDocument.revision > before }
                    if state.currentDocument.revision == before { problem("the change of map \(index) was not saved") }
                }
            }
        }
    }

    private func measurePhotoTimes() {
        openFirstMap("bench-map-100")
        let photos = EfficiencyMaps.photoCount
        measure("allPhotosOnMap") {
            act { state.openMap(id: EfficiencyMaps.photoMapId) }
            wait(20, checkingEvery: 0.004) { self.state.isMapOpen && self.state.currentDocument.id == EfficiencyMaps.photoMapId }
            act { controller.fitCanvasToVisibleArea() }
            wait(30, checkingEvery: 0.004) { self.canvas.cacheContents.thumbnails >= photos }
        }
        if canvas.cacheContents.thumbnails < photos { problem("photos are missing on the map") }

        var times: [Double] = []
        for index in 0..<photos {
            let nodeId = EfficiencyMaps.photoNodeId(index)
            guard let photo = state.currentDocument.nodes[nodeId]?.attachments.first else { return problem("photo \(index) is missing") }
            let start = CACurrentMediaTime()
            act { controller.canvasDidClickAttachment(nodeId: nodeId, attachment: photo) }
            wait(20, checkingEvery: 0.004) { self.isPhotoShown(in: self.controller.window?.attachedSheet?.contentView) }
            times.append((CACurrentMediaTime() - start) * 1000)
            act {
                if !isPhotoShown(in: controller.window?.attachedSheet?.contentView) { problem("photo \(index) is not sharp") }
            }
            wait(0.3)
            closeSheet()
        }
        times.sort()
        sample("lightboxSharp", ["ms": (times[(photos - 1) / 2] + times[photos / 2]) / 2, "slowestMs": times[photos - 1]])
        // The app remembers the map, and the second start of this scenario begins with the small one.
        open("bench-map-100")
    }

    /// Moves a branch of about 200 nodes. First as large as its picture may just be, then in the size it has at 100 %.
    private func measureDrag() {
        openFirstMap("bench-map-5000")
        let doc = state.currentDocument
        let visible = MindmapOperations.visibleNodeIds(in: doc)
        let branches = visible.compactMap { id -> (id: String, nodes: Set<String>)? in
            guard let node = doc.nodes[id], id != doc.rootId, node.task == nil else { return nil }
            return (id, MindmapOperations.descendantIds(in: doc, of: id).union([id]).intersection(visible))
        }
        guard let branch = branches.min(by: { (abs($0.nodes.count - 200), $0.id) < (abs($1.nodes.count - 200), $1.id) }) else {
            return problem("no branch to drag")
        }
        let area = branch.nodes.compactMap { doc.nodes[$0] }.map { CGRect(LayoutEngine.nodeRect(for: $0)) }
            .reduce(CGRect.null) { $0.union($1) }
        sample("open", ["branchNodes": Double(branch.nodes.count)])
        let largest = min(
            1, canvas.bounds.width * 2 / (area.width + 200) * 0.98, canvas.bounds.height * 2 / (area.height + 60) * 0.98
        )
        for (name, zoom) in [("largestPicture", largest), ("at100Percent", 1)] as [(String, CGFloat)] {
            act {
                canvas.setZoom(zoom, allowFitMin: true)
                canvas.reveal(
                    nodeId: branch.id, insets: NSEdgeInsets(top: 100, left: 300, bottom: 100, right: 200), animated: false
                )
            }
            showFrame()
            settle()
            guard let node = state.currentDocument.nodes[branch.id] else { return problem("the branch is gone") }
            let box = canvas.worldRectToViewRect(CGRect(LayoutEngine.nodeRect(for: node)))
            let start = CGPoint(x: box.midX, y: box.midY)
            let viewsBefore = canvas.subviews.count
            var times: [Double] = []
            var views = 0
            measure("\(name)Dropped") {
                act { canvas.mouseDown(with: mouse(.leftMouseDown, at: start)) }
                for step in 1...60 {
                    let angle = CGFloat(step) / 60 * 2 * .pi
                    let point = CGPoint(x: start.x + sin(angle) * 120, y: start.y + (1 - cos(angle)) * 60)
                    let from = CACurrentMediaTime()
                    autoreleasepool {
                        canvas.mouseDragged(with: mouse(.leftMouseDragged, at: point))
                        controller.window?.displayIfNeeded()
                        CATransaction.flush()
                    }
                    times.append((CACurrentMediaTime() - from) * 1000)
                    if step == 30 { views = canvas.subviews.count - viewsBefore }
                    wait(0.004)
                }
                act { canvas.mouseUp(with: mouse(.leftMouseUp, at: start)) }
                times.sort()
                notesOfStep = [
                    "zoom": Double(canvas.zoomScale), "msPerMove": times[times.count / 2], "slowestMoveMs": times[times.count - 1],
                    "viewsWhileDragging": Double(views)
                ]
            }
            if views == 0 { problem("nothing was dragged") }
        }
    }

    private func mouse(_ type: NSEvent.EventType, at point: CGPoint) -> NSEvent {
        guard let window = controller.window, let event = NSEvent.mouseEvent(
            with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { fatalError("no mouse event") }
        return event
    }

    private func measureBackup() {
        openFirstMap("bench-map-100")
        sample("open")
        let file = temporaryFile("zip")
        measure("saved", ["savedBytes": file]) {
            act { controller.exportZip(to: file) }
            waitForFile(file, seconds: 60)
        }
    }

    private func measureUploads() {
        openFirstMap("bench-map-100")
        sample("open")
        guard let position = CommandLine.arguments.firstIndex(of: "--probe-files"), position + 1 < CommandLine.arguments.count else {
            return problem("--probe-files is missing")
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[position + 1], isDirectory: true)
        let files = (0..<20).map { folder.appendingPathComponent(EfficiencyMaps.photoName($0 % EfficiencyMaps.photoCount)) }
        let root = state.currentDocument.rootId
        measure("uploaded") {
            act { controller.attachImages(files, to: root) }
            wait(60) {
                self.state.uploadingNodeCounts.isEmpty && self.state.currentDocument.nodes[root]?.attachments.count == files.count
            }
        }
        let count = state.currentDocument.nodes[root]?.attachments.count ?? 0
        if count != files.count { problem("only \(count) photos have arrived") }
    }

    // MARK: - CPU Time

    /// 50 letters into the note of the inspector, five per second. Contains the saves that happen meanwhile.
    private func measureNote(_ id: String) {
        openFirstMap(id)
        let doc = state.currentDocument
        // Some of the invented nodes already have a note
        guard let nodeId = doc.nodes[doc.rootId]?.childIds.first(where: { doc.nodes[$0]?.note == nil }) else {
            return problem("no node for the note")
        }
        act {
            state.selectNode(nodeId)
            controller.toggleInspector()
        }
        showFrame()
        let editor = controller.benchmarkInspectorView.noteEditor
        controller.window?.makeFirstResponder(editor)
        if controller.window?.firstResponder !== editor { problem("the note does not get the keyboard") }
        sample("open")
        let letters = Array("Eine erfundene Notiz mit genau fünfzig Buchstaben.")
        // The same without letters, to know what the cursor and the waiting cost
        measureCPU("waited") {
            for _ in letters { pause(0.2) }
        }
        let revision = state.currentDocument.revision
        measureCPU("typed") {
            for letter in letters {
                autoreleasepool { editor.insertText(String(letter), replacementRange: editor.selectedRange()) }
                pause(0.2)
            }
            waitUntilSaved(after: revision)
        }
        if state.currentDocument.nodes[nodeId]?.note != String(letters) { problem("the note is not in the map") }
    }

    /// One change until it is on the server and everything about it is written, five times.
    private func measureSaving(_ id: String) {
        openFirstMap(id)
        guard let nodeId = state.currentDocument.nodes[state.currentDocument.rootId]?.childIds.first else {
            return problem("no node to change")
        }
        sample("open")
        measureCPU("waited") { pause(3) }
        for step in 1...5 {
            let revision = state.currentDocument.revision
            measureCPU("saved\(step)") {
                let start = CACurrentMediaTime()
                act { state.renameNode(nodeId, text: "Gespeichert \(step)") }
                waitUntilSaved(after: revision)
                notesOfStep["msUntilSaved"] = (CACurrentMediaTime() - start) * 1000
                // The copy in the cache is written after the answer.
                pause(2)
            }
        }
    }

    private func waitUntilSaved(after revision: Int) {
        wait(20) { self.state.isQuiet && self.state.currentDocument.revision > revision }
        if !state.isQuiet || state.currentDocument.revision <= revision { problem("the change was not saved") }
    }

    /// Five minutes with a change that cannot be sent. The app tries again after 2, 5, 15 and then every 60 s, so
    /// this contains five attempts.
    private func measureOffline() {
        openFirstMap("bench-map-5000")
        guard let nodeId = state.currentDocument.nodes[state.currentDocument.rootId]?.childIds.first else {
            return problem("no node to change")
        }
        sample("open")
        // The sign for the server of `efficiency.py`
        FileManager.default.createFile(atPath: output.path + ".offline", contents: Data())
        pause(2)
        act { state.renameNode(nodeId, text: "Wartet auf den Server") }
        pause(40)
        if state.isQuiet { problem("the change is not waiting") }
        measureCPU("waitedFor5Minutes", settling: false) {
            var perSecond: [Double] = []
            var before = ProcessUsage()
            let end = Date(timeIntervalSinceNow: 300)
            while end.timeIntervalSinceNow > 0 {
                pause(1)
                let now = ProcessUsage()
                let spent = now.since(before)
                perSecond.append(spent.userMs + spent.systemMs)
                before = now
            }
            // An attempt is short, so it stands out from the quiet seconds.
            let busy = perSecond.filter { $0 > 50 }
            notesOfStep = ["busySeconds": Double(busy.count), "cpuMsInBusySeconds": busy.reduce(0, +)]
        }
        if state.isQuiet { problem("the change is no longer waiting") }
    }

    /// Lets the event loop go on without looking at anything meanwhile.
    private func pause(_ seconds: TimeInterval) {
        wait(seconds, checkingEvery: seconds)
    }

    /// CPU time of the whole process and of the main thread during `action`. Without `PeakWatch`, which needs some itself.
    private func measureCPU(_ label: String, settling: Bool = true, _ action: () -> Void) {
        notesOfStep = [:]
        let draws = ViewCalls.counts["MindmapMac.MindmapCanvasView draw", default: 0]
        let start = CACurrentMediaTime()
        let mainThread = threadCpuMs()
        let before = ProcessUsage()
        action()
        let usage = ProcessUsage().since(before)
        var notes = notesOfStep
        notes["mainThreadCpuMs"] = threadCpuMs() - mainThread
        notes["ms"] = (CACurrentMediaTime() - start) * 1000
        notes["cpuMs"] = usage.userMs + usage.systemMs
        notes["cpuMsPerMinute"] = (usage.userMs + usage.systemMs) * 60_000 / max(1, notes["ms"] ?? 1)
        notes["bytesWritten"] = Double(usage.bytesWritten)
        notes["wakeups"] = Double(usage.wakeups)
        notes["canvasDraws"] = Double(ViewCalls.counts["MindmapMac.MindmapCanvasView draw", default: 0] - draws)
        sample(label, notes, settling: settling)
    }

    /// CPU time of the calling thread. Not from `clock_gettime`, which counts in another unit under Rosetta.
    private func threadCpuMs() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(pthread_mach_thread_np(pthread_self()), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            problem("the time of the main thread is unknown")
            return 0
        }
        let seconds = Double(info.user_time.seconds) + Double(info.system_time.seconds)
        let microseconds = Double(info.user_time.microseconds) + Double(info.system_time.microseconds)
        return seconds * 1000 + microseconds / 1000
    }

    private func temporaryFile(_ type: String) -> URL {
        URL(fileURLWithPath: output.path + "." + type)
    }

    private func waitForFile(_ file: URL, seconds: TimeInterval) {
        // Written under another name first, so it is complete as soon as it is there.
        wait(seconds) { FileManager.default.fileExists(atPath: file.path) && !self.controller.benchmarkHasFileJobs }
        if !FileManager.default.fileExists(atPath: file.path) { problem("\(file.lastPathComponent) was not written") }
    }

    /// Time and highest footprint during `action`, and everything else once the app is calm again. `files` are
    /// measured and deleted.
    private func measure(_ label: String, _ files: [String: URL] = [:], _ action: () -> Void) {
        notesOfStep = [:]
        let watch = PeakWatch()
        let start = CACurrentMediaTime()
        action()
        var notes = notesOfStep
        notes["ms"] = (CACurrentMediaTime() - start) * 1000
        // The work goes on in the background, for example thumbnails of what has just been uploaded.
        settle()
        notes["footprintBefore"] = Double(watch.first)
        notes["footprintPeakMeanwhile"] = Double(watch.stop())
        for (name, file) in files {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber
            notes[name] = size?.doubleValue ?? 0
            try? FileManager.default.removeItem(at: file)
        }
        sample(label, notes)
    }

    // MARK: - Steps

    /// One thing the user does. All steps run within a single call of a timer, whose autorelease pool is only emptied
    /// at the very end. In the app it is emptied after every event, so without this closed dialogs would seem to stay.
    private func act(_ step: () -> Void) {
        autoreleasepool(invoking: step)
    }

    private func problem(_ text: String) {
        report.problems.append(text)
        fputs("[efficiency] \(scenario): \(text)\n", stderr)
    }

    /// Like the event loop of the app, so that everything goes on as usual in the meantime.
    private func wait(_ seconds: TimeInterval, checkingEvery pause: TimeInterval = 0.05, until isDone: () -> Bool = { false }) {
        let end = Date(timeIntervalSinceNow: seconds)
        while end.timeIntervalSinceNow > 0, !autoreleasepool(invoking: isDone) {
            autoreleasepool {
                let next = min(end, Date(timeIntervalSinceNow: pause))
                if let event = NSApp.nextEvent(matching: .any, until: next, inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
            }
        }
    }

    private func showFrame() {
        autoreleasepool {
            controller.window?.displayIfNeeded()
            CATransaction.flush()
        }
        wait(0.004)
    }

    /// Until everything is loaded and saved and the memory no longer changes.
    private func settle() {
        wait(30) { self.state.isQuiet && !self.canvas.isWaitingForImages }
        if !state.isQuiet { problem("the app does not come to rest") }
        if canvas.isWaitingForImages, !canvas.isHidden { problem("images are missing") }
        waitForSteadyMemory()
        guard MemoryRelief.shared.isPending else { return }
        let before = ProcessMemory().footprint
        let usage = ProcessUsage()
        let start = CACurrentMediaTime()
        MemoryRelief.shared.runNow()
        wait(10, checkingEvery: 0.004) { !MemoryRelief.shared.isPending }
        if MemoryRelief.shared.isPending { problem("the free pages do not come back") }
        let spent = ProcessUsage().since(usage)
        reliefNotes = [
            "footprintBeforeRelief": Double(before), "reliefMs": (CACurrentMediaTime() - start) * 1000,
            "reliefCpuMs": spent.userMs + spent.systemMs
        ]
        waitForSteadyMemory()
    }

    private func waitForSteadyMemory() {
        var last = ProcessMemory().footprint
        var calm = 0
        let end = Date(timeIntervalSinceNow: 12)
        while calm < 3, end.timeIntervalSinceNow > 0 {
            wait(0.4)
            let now = ProcessMemory().footprint
            calm = abs(now - last) < 256 * 1024 ? calm + 1 : 0
            last = now
        }
    }

    private func sample(_ label: String, _ notes: [String: Double] = [:], settling: Bool = true) {
        showFrame()
        if settling { settle() }
        let allNotes = notes.merging(reliefNotes) { $1 }
        reliefNotes = [:]
        act {
            report.samples.append(
                Sample(label: label, memory: ProcessMemory(), usage: ProcessUsage(), contents: contents(), notes: allNotes)
            )
        }
        if usesTools { runTool("vmmap", ["--summary"], label) }
    }

    /// For extra runs. The tools stop this process while they look at it.
    private var usesTools: Bool { CommandLine.arguments.contains("--probe-tools") }

    private func runTool(_ name: String, _ arguments: [String], _ label: String) {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/\(name)")
        tool.arguments = arguments + ["\(ProcessInfo.processInfo.processIdentifier)"]
        let path = "\(output.path).\(label).\(name).txt"
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let file = FileHandle(forWritingAtPath: path) else { return }
        tool.standardOutput = file
        tool.standardError = file
        do { try tool.run() } catch { return problem("\(name) does not start") }
        wait(90) { !tool.isRunning }
        if tool.isRunning {
            tool.terminate()
            problem("\(name) takes too long")
        }
    }

    private func expectNoMap() {
        wait(5) { self.state.listProblem != nil }
        if state.isMapOpen || state.listProblem == nil { problem("a map is open") }
    }

    /// The app opens the first map of the list by itself.
    private func openFirstMap(_ id: String) {
        wait(20) { self.state.isMapOpen }
        guard state.isMapOpen, state.currentDocument.id == id else {
            return problem("\(state.currentDocument.id.isEmpty ? "no map" : state.currentDocument.id) is open instead of \(id)")
        }
        act { controller.window?.displayIfNeeded() }
        settle()
        if ViewCalls.counts["MindmapMac.MindmapCanvasView draw", default: 0] == 0 { problem("the map was not drawn") }
        if canvas.cacheContents.texts == 0 { problem("no node was drawn") }
    }

    private func open(_ id: String) {
        act { state.openMap(id: id) }
        wait(20) { self.state.isMapOpen && self.state.currentDocument.id == id && self.state.isQuiet }
        if state.currentDocument.id != id { problem("\(id) does not open") }
        showFrame()
        if canvas.cacheContents.texts == 0 { problem("\(id) was not drawn") }
    }

    private func closeSheet() {
        autoreleasepool { (controller.window?.attachedSheet as? CustomDialogPanel)?.onCancel?() }
        wait(5) { self.controller.window?.attachedSheet == nil }
        act { if controller.window?.attachedSheet != nil { problem("a dialog does not close") } }
    }

    private func goToBackground() {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: [])
        wait(3) { !NSApp.isActive }
        if NSApp.isActive { NSApp.deactivate() }
        wait(3) { !NSApp.isActive }
        if NSApp.isActive { problem("the app is still in front") }
    }

    private func startEditing() {
        state.selectNode(state.currentDocument.rootId)
        controller.editSelectedNode()
        wait(1)
        if canvas.editingNodeId == nil { problem("no text is being edited") }
    }

    // MARK: - Rest

    /// Outside of the steps, so that the app waits in its own event loop and the measurement only adds one timer.
    private func idle() {
        settle()
        wait(2)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in
            self.report.samples.append(
                Sample(label: "beforeRest", memory: ProcessMemory(), usage: ProcessUsage(), contents: self.contents(), notes: [:])
            )
            self.rest {
                if self.scenario == "idle-editor", self.canvas.editingNodeId == nil { self.problem("the editor has closed") }
                self.report.samples.append(
                    Sample(label: "afterRest", memory: ProcessMemory(), usage: ProcessUsage(), contents: self.contents(), notes: [:])
                )
                self.finish()
            }
        }
    }

    /// Lets the time of `idleSeconds` pass and notes what it cost.
    private func rest(then done: @escaping () -> Void) {
        let isActive = NSApp.isActive
        let calls = ViewCalls.counts
        let from = Date().timeIntervalSince1970
        let before = ProcessUsage()
        Timer.scheduledTimer(withTimeInterval: Self.idleSeconds, repeats: false) { _ in
            let usage = ProcessUsage().since(before)
            let to = Date().timeIntervalSince1970
            self.report.idle = Idle(
                seconds: to - from, from: from, to: to, isActiveAtStart: isActive, isActiveAtEnd: NSApp.isActive, usage: usage,
                viewCalls: ViewCalls.counts.merging(calls) { $0 - $1 }.filter { $0.value > 0 }
            )
            done()
        }
    }

    // MARK: - Report

    private func contents() -> Contents {
        let doc = state.currentDocument
        let images = state.images.cached(of: doc)
        let glass = GlassEdge.cachedPictures
        var views = 0, layers = 0, layerBytes = 0
        var seen: Set<ObjectIdentifier> = []
        func look(at layer: CALayer, scale: CGFloat) {
            layers += 1
            if let contents = layer.contents, seen.insert(ObjectIdentifier(contents as AnyObject)).inserted {
                if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                    let image = contents as! CGImage
                    layerBytes += image.bytesPerRow * image.height
                } else {
                    layerBytes += Int(layer.bounds.width * scale) * Int(layer.bounds.height * scale) * 4
                }
            }
            layer.sublayers?.forEach { look(at: $0, scale: scale) }
        }
        func count(_ view: NSView) {
            views += 1
            view.subviews.forEach(count)
        }
        for window in NSApp.windows {
            guard let root = window.contentView?.superview ?? window.contentView else { continue }
            count(root)
            root.layer.map { look(at: $0, scale: window.backingScaleFactor) }
        }
        return Contents(
            mapId: doc.id,
            isMapOpen: state.isMapOpen,
            nodes: doc.nodes.count,
            visibleNodes: canvas.visibleNodeCount,
            undoSteps: state.history.undoCount + state.history.redoCount,
            nodesInUndoSteps: state.history.storedNodeCount,
            cachedMaps: state.cachedMapNodeCounts,
            images: images.count,
            imageBytes: images.bytes,
            canvas: canvas.cacheContents,
            glassPictures: glass.count,
            glassBytes: glass.bytes,
            windows: NSApp.windows.count,
            views: views,
            layers: layers,
            layerBytes: layerBytes,
            viewCalls: ViewCalls.counts
        )
    }

    private func finish() {
        if usesTools {
            runTool("footprint", [], "end")
            runTool("heap", ["-s"], "end")
            runTool("leaks", [], "end")
        }
        if let window = controller?.window ?? bareWindow {
            report.window = [
                "width": Double(window.frame.width), "height": Double(window.frame.height),
                "scale": Double(window.backingScaleFactor),
                "isOnScreen": window.occlusionState.contains(.visible) ? 1 : 0,
                "isKey": window.isKeyWindow ? 1 : 0
            ]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(report).write(to: output, options: .atomic)
        } catch {
            fputs("ERROR: [efficiency] \(error)\n", stderr)
            exit(1)
        }
        exit(0)
    }
}

// MARK: - Process

/// Bytes.
private struct ProcessMemory: Encodable {
    /// What the activity monitor shows.
    var footprint = 0
    var footprintPeak = 0
    var resident = 0
    /// Memory of the app itself, without files and libraries.
    var anonymous = 0
    var compressed = 0
    /// What is allocated right now, and what the allocator holds for it.
    var heapInUse = 0
    var heapReserved = 0

    init() {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let size = Int(count)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: size) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            footprint = Int(info.phys_footprint)
            footprintPeak = Int(info.ledger_phys_footprint_peak)
            resident = Int(info.resident_size)
            anonymous = Int(info.internal)
            compressed = Int(info.compressed)
        }
        var heap = malloc_statistics_t()
        malloc_zone_statistics(nil, &heap)
        heapInUse = heap.size_in_use
        heapReserved = heap.size_allocated
    }
}

/// Reads the footprint every millisecond on a thread of its own. The system only knows the peak since the start.
private final class PeakWatch {
    let first = ProcessMemory().footprint
    private let lock = NSLock()
    private var peak = 0
    private var isStopped = false

    init() {
        peak = first
        Thread.detachNewThread {
            while self.look() { usleep(1000) }
        }
    }

    private func look() -> Bool {
        let now = ProcessMemory().footprint
        lock.lock()
        defer { lock.unlock() }
        peak = max(peak, now)
        return !isStopped
    }

    func stop() -> Int {
        lock.lock()
        defer { lock.unlock() }
        isStopped = true
        return peak
    }
}

/// Since the start of the process.
private struct ProcessUsage: Encodable {
    var userMs = 0.0
    var systemMs = 0.0
    /// Times a processor left its rest because of this app, and those of them that also woke the whole package.
    var wakeups = 0
    var packageWakeups = 0
    /// 0 if the system does not count them.
    var instructions = 0
    var cycles = 0
    var contextSwitches = 0
    var bytesWritten = 0

    init() {
        var times = rusage()
        if getrusage(RUSAGE_SELF, &times) == 0 {
            userMs = Double(times.ru_utime.tv_sec) * 1000 + Double(times.ru_utime.tv_usec) / 1000
            systemMs = Double(times.ru_stime.tv_sec) * 1000 + Double(times.ru_stime.tv_usec) / 1000
            contextSwitches = times.ru_nvcsw + times.ru_nivcsw
        }
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        if result == 0 {
            wakeups = Int(info.ri_interrupt_wkups)
            packageWakeups = Int(info.ri_pkg_idle_wkups)
            instructions = Int(info.ri_instructions)
            cycles = Int(info.ri_cycles)
            bytesWritten = Int(info.ri_diskio_byteswritten)
        }
    }

    func since(_ before: ProcessUsage) -> ProcessUsage {
        var result = self
        result.userMs -= before.userMs
        result.systemMs -= before.systemMs
        result.wakeups -= before.wakeups
        result.packageWakeups -= before.packageWakeups
        result.instructions -= before.instructions
        result.cycles -= before.cycles
        result.contextSwitches -= before.contextSwitches
        result.bytesWritten -= before.bytesWritten
        return result
    }
}

/// Counts how often the views of this app draw and lay themselves out. The methods are only replaced in a
/// measurement, so counting costs nothing in normal use. What AppKit draws itself, such as labels, is not counted.
private enum ViewCalls {
    private(set) static var counts: [String: Int] = [:]

    static func install() {
        var classCount: UInt32 = 0
        guard let image = class_getImageName(MindmapCanvasView.self),
              let names = objc_copyClassNamesForImage(image, &classCount) else { return }
        defer { free(names) }
        for index in 0..<Int(classCount) {
            guard let view = objc_getClass(names[index]) as? NSView.Type else { continue }
            var methodCount: UInt32 = 0
            guard let methods = class_copyMethodList(view, &methodCount) else { continue }
            defer { free(methods) }
            let name = NSStringFromClass(view)
            for method in UnsafeBufferPointer(start: methods, count: Int(methodCount)) {
                let selector = method_getName(method)
                let original = method_getImplementation(method)
                if selector == #selector(NSView.draw(_:)) {
                    let draw = unsafeBitCast(original, to: (@convention(c) (NSView, Selector, NSRect) -> Void).self)
                    let counted: @convention(block) (NSView, NSRect) -> Void = { view, rect in
                        counts["\(name) draw", default: 0] += 1
                        draw(view, selector, rect)
                    }
                    method_setImplementation(method, imp_implementationWithBlock(counted))
                } else if selector == #selector(NSView.layout) {
                    let layout = unsafeBitCast(original, to: (@convention(c) (NSView, Selector) -> Void).self)
                    let counted: @convention(block) (NSView) -> Void = { view in
                        counts["\(name) layout", default: 0] += 1
                        layout(view, selector)
                    }
                    method_setImplementation(method, imp_implementationWithBlock(counted))
                }
            }
        }
    }
}

// MARK: - Invented Maps and Photos

/// Written once before the measurements, in a process of its own.
enum EfficiencyMaps {
    static let photoMapId = "bench-photos"
    static let photoCount = 12
    static let smallMapCount = 10
    static let mediumMapCount = 10

    static func photoNodeId(_ index: Int) -> String { "photo-node-\(index)" }
    static func smallMapId(_ index: Int) -> String { "bench-small-\(index)" }
    static func mediumMapId(_ index: Int) -> String { "bench-medium-\(index)" }
    static func photoName(_ index: Int) -> String { "foto-\(index).jpg" }

    static func write(to directory: URL) -> Bool {
        var maps = [100, 1000, 5000].map { SyntheticMindmapGenerator.generate(nodeCount: $0).document }
        func add(_ count: Int, nodes: Int, title: String, id: (Int) -> String) {
            for index in 0..<count {
                var map = SyntheticMindmapGenerator.generate(nodeCount: nodes, seed: UInt64(index + 1)).document
                map.id = id(index)
                map.title = "\(title) \(index + 1)"
                maps.append(map)
            }
        }
        add(smallMapCount, nodes: 300, title: "Kleine Mindmap", id: smallMapId)
        add(mediumMapCount, nodes: 1000, title: "Mittlere Mindmap", id: mediumMapId)
        maps.append(photoMap())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            for map in maps { try encoder.encode(map).write(to: directory.appendingPathComponent("\(map.id).json")) }
            try encoder.encode(maps.map { MapSummary($0) }).write(to: directory.appendingPathComponent("list.json"))
            for index in 0..<photoCount {
                guard let photo = photo(index) else { return false }
                try photo.write(to: directory.appendingPathComponent(photoName(index)))
            }
            return true
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            return false
        }
    }

    private static func photoMap() -> MindmapDocument {
        let now = "2026-12-28T12:00:00.000Z"
        var map = MindmapOperations.createMindmap(id: photoMapId, title: "Fotos", now: now)
        for index in 0..<photoCount {
            let id = photoNodeId(index)
            map = MindmapOperations.addChild(in: map, parentId: map.rootId, text: "Foto \(index + 1)", now: now, idGenerator: { id })?
                .document ?? map
            map.nodes[id]?.attachments = [NodeAttachment(
                id: "photo-\(index)", type: .image, filename: photoName(index), mimeType: "image/jpeg", width: 4032, height: 3024,
                alt: "Foto \(index + 1)", createdAt: now
            )]
        }
        for (id, node) in map.nodes where !node.attachments.isEmpty {
            map.nodes[id]?.size = LayoutEngine.estimateNodeSize(
                text: node.text, depth: 1, hasTask: false, hasProgressPill: false, attachmentCount: 1, paperlessLinkCount: 0
            )
        }
        return LayoutEngine.computeLayout(map)
    }

    /// A color gradient with coarse and fine noise, as large as the picture of a phone camera.
    private static func photo(_ index: Int) -> Data? {
        let width = 4032, height = 3024
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt32.self, capacity: width * height)
        var random = UInt32(index + 1) &* 2_654_435_761
        let baseBlue = UInt32((index * 13) % 160)
        for y in 0..<height {
            let rowPattern: Int = (y / 96) * 17 + index * 7
            let rowGreen = UInt32(y * 160 / height)
            for x in 0..<width {
                random = random &* 1_664_525 &+ 1_013_904_223
                // Written in small typed steps, the compiler gives up on the long expressions.
                let column: Int = (x / 96) * 31
                let coarse: Int = (column + rowPattern) & 63
                let noise: UInt32 = UInt32(coarse) + (random >> 28)
                let red: UInt32 = UInt32(x * 160 / width) + noise
                let green: UInt32 = rowGreen + noise
                let blue: UInt32 = baseBlue + noise
                let upper: UInt32 = (red << 16) | (green << 8)
                pixels[y * width + x] = upper | blue
            }
        }
        let result = NSMutableData()
        guard let image = context.makeImage(),
              let target = CGImageDestinationCreateWithData(result, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? result as Data : nil
    }
}
